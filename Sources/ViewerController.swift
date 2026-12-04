import AppKit
import AVKit
import PDFKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// One window: thumbnail strip on the left, the selected photo, video or PDF on the right.
final class ViewerController: NSWindowController, NSWindowDelegate, NSMenuItemValidation,
    NSTableViewDataSource, NSTableViewDelegate {

    enum Kind { case image, video, pdf }
    struct Item { let url: URL; let kind: Kind; let type: UTType }

    var onClose: (() -> Void)?

    private var folder: URL?
    private var allItems: [Item] = []
    private var items: [Item] = []
    private var shown: Item?

    private let table = NSTableView()
    private let stage = StageView()
    private let zoomScroll = NSScrollView()
    private let imageView = NSImageView()
    private let playerView = AVPlayerView()
    private let player = AVPlayer()
    private let pdfView = PDFView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()

    // Photo state: a screen-sized bitmap, a sharper one only while zoomed in, and view rotation.
    private var bitmap: CGImage?
    private var zoomBitmap: CGImage?
    private var fullResolution = false
    private var quarterTurns = 0

    // The next photo in the direction of travel, decoded ahead so ↑/↓ shows it at once.
    // One slot only (~20–35 MB), dropped as soon as the user goes elsewhere.
    private var prefetched: (url: URL, image: CGImage)? {
        didSet { if oldValue != nil, prefetched == nil { releaseMemorySoon() } }
    }
    private var fitDecode: (url: URL, op: Operation)? // fit-size decode in flight (shown or ahead)
    private var step = 1

    private var hideRaw: Bool {
        get { UserDefaults.standard.bool(forKey: "hideRaw") }
        set { UserDefaults.standard.set(newValue, forKey: "hideRaw") }
    }

    // Small in-memory caches only; Quick Look keeps its own thumbnail cache on disk.
    private let thumbs: NSCache<NSURL, NSImage> = {
        let c = NSCache<NSURL, NSImage>()
        c.countLimit = 80
        return c
    }()
    private let decoder: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    private static let playableTypes: [UTType] =
        AVURLAsset.audiovisualTypes().compactMap { UTType($0.rawValue) }
    private var keyMonitor: Any?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.minSize = NSSize(width: 560, height: 380)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentViewController = makeSplit()
        window.center()
        window.setFrameAutosaveName("GlanceViewer")
        player.actionAtItemEnd = .pause
        installKeys()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func makeSplit() -> NSSplitViewController {
        // Sidebar
        table.addTableColumn(NSTableColumn(identifier: .init("c")))
        table.headerView = nil
        table.rowHeight = 112
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.style = .sourceList
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let sidebarVC = NSViewController()
        sidebarVC.view = scroll

        // Stage: zoomable photo, video player, PDF, or a message.
        stage.wantsLayer = true
        stage.layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter
        imageView.animates = true
        zoomScroll.documentView = imageView
        zoomScroll.drawsBackground = false
        zoomScroll.allowsMagnification = true
        zoomScroll.minMagnification = 1
        zoomScroll.maxMagnification = 8
        zoomScroll.hasHorizontalScroller = true
        zoomScroll.hasVerticalScroller = true
        zoomScroll.autohidesScrollers = true
        zoomScroll.scrollerStyle = .overlay
        let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked(_:)))
        doubleClick.numberOfClicksRequired = 2
        zoomScroll.addGestureRecognizer(doubleClick)
        NotificationCenter.default.addObserver(
            self, selector: #selector(magnified), name: NSScrollView.didEndLiveMagnifyNotification,
            object: zoomScroll)
        stage.onLayout = { [weak self] in self?.fitImageFrame() }

        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.showsFullScreenToggleButton = true
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.backgroundColor = NSColor(white: 0.08, alpha: 1)
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 14)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        for v in [zoomScroll, playerView, pdfView] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.isHidden = true
            stage.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
                v.topAnchor.constraint(equalTo: stage.topAnchor),
                v.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            ])
        }
        for v in [message, spinner] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            stage.addSubview(v)
            NSLayoutConstraint.activate([
                v.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
                v.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            ])
        }
        message.widthAnchor.constraint(lessThanOrEqualToConstant: 420).isActive = true
        let stageVC = NSViewController()
        stageVC.view = stage

        let split = NSSplitViewController()
        let side = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        side.minimumThickness = 150
        side.maximumThickness = 260
        split.addSplitViewItem(side)
        split.addSplitViewItem(NSSplitViewItem(viewController: stageVC))
        return split
    }

    /// At 1× the photo exactly fills the stage; zooming magnifies this frame.
    private func fitImageFrame() {
        let size = zoomScroll.contentSize
        if imageView.frame.size != size { imageView.frame = NSRect(origin: .zero, size: size) }
    }

    // MARK: Opening

    /// Open file(s) (shows their whole folder, like Windows Photos) or a folder.
    /// Several files = Finder "select all + open": start at the first one by name.
    func open(_ urls: [URL]) {
        let url = urls.min {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }!
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let dir = isDir ? url : url.deletingLastPathComponent()
        if dir.standardizedFileURL != folder?.standardizedFileURL || !allItems.contains(where: { $0.url == url }) {
            load(dir, opened: isDir ? [] : urls)
        }
        if isDir { select(0); return }
        // A hidden RAW copy was opened directly: show it anyway.
        if !items.contains(where: { $0.url == url }), hideRaw { hideRaw = false; applyFilter() }
        select(items.firstIndex { $0.url == url } ?? 0)
    }

    /// `opened` are files handed to us directly. They are always shown, even when the
    /// folder can't be listed: macOS blocks listing another app's container (WhatsApp,
    /// Mail and Messages attachments) but still lets us read the file we were given.
    private func load(_ dir: URL, opened: [URL] = []) {
        folder = dir
        var urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentTypeKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        let listed = Set(urls.map { $0.standardizedFileURL.path })
        urls += opened.filter { !listed.contains($0.standardizedFileURL.path) }
        allItems = urls.compactMap { u in
            guard let type = (try? u.resourceValues(forKeys: [.contentTypeKey]).contentType)
                    ?? UTType(filenameExtension: u.pathExtension) else { return nil }
            if type.conforms(to: .movie) { return Item(url: u, kind: .video, type: type) }
            if type.conforms(to: .pdf) { return Item(url: u, kind: .pdf, type: type) }
            if type.conforms(to: .image) { return Item(url: u, kind: .image, type: type) }
            return nil
        }.sorted {
            $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        thumbs.removeAllObjects()
        prefetched = nil
        applyFilter()
    }

    /// Optionally hide RAW files that have a JPG/HEIC twin with the same name.
    private func applyFilter() {
        prefetched = nil
        if hideRaw {
            let processed = Set(allItems.filter { $0.kind == .image && !$0.type.conforms(to: .rawImage) }
                .map { $0.url.deletingPathExtension().lastPathComponent })
            items = allItems.filter {
                !($0.type.conforms(to: .rawImage)
                  && processed.contains($0.url.deletingPathExtension().lastPathComponent))
            }
        } else {
            items = allItems
        }
        table.reloadData()
    }

    private func select(_ index: Int) {
        guard !items.isEmpty else { showNothing(); return }
        let i = max(0, min(index, items.count - 1))
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
        display(i) // also covers re-selecting the same row
    }

    // MARK: Showing one item

    private func display(_ i: Int) {
        let item = items[i]
        let bytes = (try? item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map {
            ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
        }
        window?.title = item.url.lastPathComponent
        window?.subtitle = "\(i + 1) of \(items.count)" + (bytes.map { " · \($0)" } ?? "")
        window?.representedURL = item.url
        guard item.url != shown?.url else { return }
        if let prev = shown, let p = items.firstIndex(where: { $0.url == prev.url }), p != i {
            step = i > p ? 1 : -1
        }
        shown = item

        // Keep a decode already running for this very file (it was being fetched ahead).
        let keep = fitDecode?.url == item.url ? fitDecode?.op : nil
        for op in decoder.operations where op !== keep { op.cancel() }
        if keep == nil { fitDecode = nil }
        spinner.stopAnimation(nil)
        message.isHidden = true
        if item.kind != .video { stopVideo() }
        if item.kind != .pdf { pdfView.document = nil; pdfView.isHidden = true }
        if item.kind != .image { clearPhoto() }

        switch item.kind {
        case .video:
            guard Self.playableTypes.contains(where: { item.type.conforms(to: $0) }) else {
                stopVideo()
                showMessage("macOS can't play .\(item.url.pathExtension) files natively.\n"
                    + "File ▸ Open in Preview / QuickTime, or use IINA/VLC for this one.")
                return
            }
            playerView.isHidden = false
            player.replaceCurrentItem(with: AVPlayerItem(url: item.url))
            player.play()
            window?.makeFirstResponder(table)
        case .pdf:
            pdfView.document = PDFDocument(url: item.url)
            pdfView.isHidden = false
            if pdfView.document == nil { showMessage("This PDF can't be opened.") }
            window?.makeFirstResponder(pdfView) // ↑ ↓ space scroll pages; ← → change file
        case .image:
            showPhoto(item)
            window?.makeFirstResponder(table)
        }
    }

    private func showPhoto(_ item: Item) {
        zoomScroll.isHidden = false
        zoomScroll.magnification = 1
        fitImageFrame()
        quarterTurns = 0
        bitmap = nil
        zoomBitmap = nil
        fullResolution = false
        releaseMemorySoon() // return the previous photo's buffers to macOS
        if let p = prefetched, p.url == item.url {
            prefetched = nil
            bitmap = p.image
            renderBitmap()
            prefetchNext()
            return
        }
        prefetched = nil // went the other way or jumped: don't hold it
        // Instant stand-in: the sidebar thumbnail blown up to the size the photo will have,
        // so only the sharpness changes when the real decode lands (not size, not position).
        imageView.image = placeholder(for: item)
        if imageView.image == nil { spinner.startAnimation(nil) }
        if fitDecode?.url != item.url { decodeFit(item) }
    }

    private func placeholder(for item: Item) -> NSImage? {
        guard let thumb = thumbs.object(forKey: item.url as NSURL) else { return nil }
        let box = zoomScroll.contentSize
        let w = thumb.size.width, h = thumb.size.height
        guard w > 0, h > 0, box.width > 0, box.height > 0 else { return thumb }
        let scale = window?.backingScaleFactor ?? 2
        var limit = box
        if item.type.conforms(to: .rawImage) { // Quick Look develops RAW at most 2560 px
            let side = CGFloat(min(decodeSize(full: false).maxPixels, 2560)) / scale
            limit = NSSize(width: min(box.width, side), height: min(box.height, side))
        }
        // Small photos are shown at their own size, not stretched: cap the stand-in the same way.
        // (Header read only; RAW files are always big and skipping them avoids the RAW pipeline.)
        if !item.type.conforms(to: .rawImage), let px = Self.pixelSize(item.url) {
            limit = NSSize(width: min(box.width, px.width / scale), height: min(box.height, px.height / scale))
        }
        let f = min(limit.width / w, limit.height / h)
        guard let copy = thumb.copy() as? NSImage else { return thumb }
        copy.size = NSSize(width: (w * f).rounded(), height: (h * f).rounded())
        return copy
    }

    private static func pixelSize(_ url: URL) -> NSSize? {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, noCache),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, noCache) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = p[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        let turned = ((p[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        return turned ? NSSize(width: h, height: w) : NSSize(width: w, height: h)
    }

    /// Fit-size decode of the shown photo, or of the next one ahead of time.
    private func decodeFit(_ item: Item, ahead: Bool = false) {
        let (maxPixels, scale) = decodeSize(full: false)
        let url = item.url
        let raw = item.type.conforms(to: .rawImage)
        let op = BlockOperation()
        op.queuePriority = ahead ? .low : .normal // a zoom-in decode goes first
        op.addExecutionBlock { [weak self, weak op] in
            guard let op, !op.isCancelled else { return }
            let result = Self.decode(url, maxPixels: maxPixels, viaQuickLook: raw, scale: scale)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.fitDecode?.op === op { self.fitDecode = nil }
                guard !op.isCancelled else { self.releaseMemorySoon(); return } // its bitmap is garbage now
                guard self.shown?.url == url else {
                    if case .still(let cg)? = result { self.prefetched = (url, cg) }
                    return
                }
                self.spinner.stopAnimation(nil)
                switch result {
                case .animated(let image):
                    self.imageView.image = image
                case .still(let cg):
                    self.bitmap = cg
                    self.renderBitmap()
                case nil:
                    if self.imageView.image == nil { self.showMessage("This image can't be opened.") }
                }
                self.prefetchNext()
            }
        }
        fitDecode = (url, op)
        decoder.addOperation(op)
    }

    private func prefetchNext() {
        guard fitDecode == nil, let shown,
              let i = items.firstIndex(where: { $0.url == shown.url }) else { return }
        let n = i + step
        guard items.indices.contains(n), items[n].kind == .image,
              prefetched?.url != items[n].url else { return }
        prefetched = nil
        decodeFit(items[n], ahead: true)
    }

    private func decodeSize(full: Bool) -> (maxPixels: Int, scale: CGFloat) {
        let screen = window?.screen ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        let screenPixels = Int(max(screen?.frame.width ?? 1600, screen?.frame.height ?? 1000) * scale)
        return (full ? max(4096, screenPixels) : screenPixels, scale)
    }

    /// Sharper decode for zooming in (fit size comes from `decodeFit`; never full size up
    /// front: a 24 MP DNG is ~100 MB decoded).
    private func decodeZoom(_ item: Item) {
        let (maxPixels, scale) = decodeSize(full: true)
        let url = item.url
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard let op, !op.isCancelled else { return }
            let result = Self.decode(url, maxPixels: maxPixels, viaQuickLook: false, scale: scale)
            DispatchQueue.main.async {
                guard let self, !op.isCancelled, self.shown?.url == url else { return }
                guard case .still(let cg)? = result else { return }
                guard self.zoomScroll.magnification > 1.01 else { self.fullResolution = false; return }
                self.zoomBitmap = cg
                self.renderBitmap()
            }
        }
        decoder.addOperation(op)
    }

    private enum Decoded { case still(CGImage), animated(NSImage) }

    /// RAW photos at fit size are developed by Quick Look in a system process: decoding RAW here
    /// would leave ~60 MB of RAW-pipeline caches in Glance. Everything else (and zoomed-in
    /// detail) is decoded here with ImageIO at the size actually needed.
    private static func decode(_ url: URL, maxPixels: Int, viaQuickLook: Bool, scale: CGFloat) -> Decoded? {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, noCache) else { return nil }
        if CGImageSourceGetCount(src) > 1, let type = CGImageSourceGetType(src) as String?,
           [UTType.gif.identifier, UTType.webP.identifier, UTType.png.identifier].contains(type),
           let image = NSImage(contentsOf: url) {
            return .animated(image)
        }
        if viaQuickLook {
            let side = min(CGFloat(maxPixels), 2560) / scale // Quick Look's largest size
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: side, height: side), scale: scale,
                representationTypes: .thumbnail)
            var image: CGImage?
            let done = DispatchSemaphore(value: 0)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
                image = rep?.cgImage
                done.signal()
            }
            done.wait()
            if let image, let copy = screenReady(image) { return .still(copy) }
        }
        // A RAW file's embedded full-size JPEG preview decodes without the RAW pipeline.
        let raw = (CGImageSourceGetType(src) as String?).flatMap(UTType.init)?.conforms(to: .rawImage) ?? false
        let opts: [CFString: Any] = [
            raw ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary).map { .still($0) }
    }

    /// Redraw into the BGRA layout Core Animation displays as-is, so the screen layer doesn't
    /// make its own copy and Quick Look's transfer buffer can be freed.
    private static func screenReady(_ image: CGImage) -> CGImage? {
        guard let ctx = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// Show `bitmap` with the current view rotation.
    private func renderBitmap() {
        guard let cg = zoomBitmap ?? bitmap else { return }
        let scale = window?.backingScaleFactor ?? 2
        let turns = ((quarterTurns % 4) + 4) % 4
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let size = turns % 2 == 0 ? NSSize(width: w / scale, height: h / scale)
                                  : NSSize(width: h / scale, height: w / scale)
        if turns == 0 {
            imageView.image = NSImage(cgImage: cg, size: size)
            return
        }
        imageView.image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: -CGFloat(turns) * .pi / 2)
            let drawn = turns % 2 == 0 ? rect.size : NSSize(width: rect.height, height: rect.width)
            ctx.draw(cg, in: CGRect(x: -drawn.width / 2, y: -drawn.height / 2,
                                    width: drawn.width, height: drawn.height))
            return true
        }
    }

    /// Freed bitmaps stay reserved by malloc until asked; ask once the screen has let go of them.
    private var reliefPending = false
    private func releaseMemorySoon() {
        guard !reliefPending else { return }
        reliefPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.reliefPending = false
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func clearPhoto() {
        prefetched = nil
        bitmap = nil
        zoomBitmap = nil
        fullResolution = false
        imageView.image = nil
        zoomScroll.isHidden = true
    }

    private func stopVideo() {
        player.pause()
        if player.currentItem != nil { releaseMemorySoon() }
        player.replaceCurrentItem(with: nil)
        playerView.isHidden = true
    }

    private func showMessage(_ text: String) {
        message.stringValue = text
        message.isHidden = false
    }

    private func showNothing() {
        shown = nil
        stopVideo()
        clearPhoto()
        pdfView.document = nil
        pdfView.isHidden = true
        window?.title = folder?.lastPathComponent ?? "Glance"
        window?.subtitle = ""
        showMessage("No photos, videos or PDFs here.")
    }

    // MARK: Zoom & rotate

    @objc private func doubleClicked(_ g: NSClickGestureRecognizer) {
        if zoomScroll.magnification > 1.01 {
            zoomScroll.animator().magnification = 1
            dropZoomBitmap()
        } else {
            zoomScroll.animator().setMagnification(2.5, centeredAt: g.location(in: imageView))
            loadFullResolutionIfNeeded()
        }
    }

    @objc private func magnified() {
        if zoomScroll.magnification > 1.2 { loadFullResolutionIfNeeded() }
        else if zoomScroll.magnification <= 1.01 { dropZoomBitmap() }
    }

    /// Back at fit size: the sharp zoom copy is no longer needed.
    private func dropZoomBitmap() {
        fullResolution = false
        guard zoomBitmap != nil else { return }
        zoomBitmap = nil
        renderBitmap()
        releaseMemorySoon()
    }

    private func loadFullResolutionIfNeeded() {
        guard let item = shown, item.kind == .image, !fullResolution, bitmap != nil else { return }
        fullResolution = true // don't queue twice
        decodeZoom(item)
    }

    private func zoom(by factor: CGFloat) {
        let center = NSPoint(x: zoomScroll.contentView.bounds.midX, y: zoomScroll.contentView.bounds.midY)
        let target = min(max(zoomScroll.magnification * factor, 1), 8)
        zoomScroll.animator().setMagnification(target, centeredAt: center)
        if target > 1.2 { loadFullResolutionIfNeeded() } else if target <= 1.01 { dropZoomBitmap() }
    }

    @objc func zoomIn(_ sender: Any?) {
        if shown?.kind == .pdf { pdfView.zoomIn(nil) } else { zoom(by: 1.5) }
    }

    @objc func zoomOut(_ sender: Any?) {
        if shown?.kind == .pdf { pdfView.zoomOut(nil) } else { zoom(by: 1 / 1.5) }
    }

    @objc func zoomToFit(_ sender: Any?) {
        if shown?.kind == .pdf { pdfView.autoScales = true } else {
            zoomScroll.animator().magnification = 1
            dropZoomBitmap()
        }
    }

    @objc func rotateLeft(_ sender: Any?) { rotate(by: -1) }
    @objc func rotateRight(_ sender: Any?) { rotate(by: 1) }

    private func rotate(by turns: Int) {
        switch shown?.kind {
        case .image:
            quarterTurns += turns
            zoomScroll.magnification = 1
            zoomBitmap = nil
            fullResolution = false
            renderBitmap()
        case .pdf:
            if let page = pdfView.currentPage { page.rotation = (page.rotation + turns * 90 + 360) % 360 }
        default: break
        }
    }

    // MARK: Keys

    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            else { return event }
            let row = self.table.selectedRow
            let pdf = self.shown?.kind == .pdf
            switch event.keyCode {
            case 123: self.select(row - 1); return nil // ←
            case 124: self.select(row + 1); return nil // →
            case 126: if pdf { return event }; self.select(row - 1); return nil // ↑ (scrolls a PDF)
            case 125: if pdf { return event }; self.select(row + 1); return nil // ↓
            case 115: self.select(0); return nil // Home
            case 119: self.select(self.items.count - 1); return nil // End
            case 49: // Space: play/pause video, page down in a PDF
                if pdf { return event }
                self.togglePlay()
                return nil
            case 53: // Esc
                if self.window?.styleMask.contains(.fullScreen) == true {
                    self.window?.toggleFullScreen(nil)
                    return nil
                }
                return event
            default: return event
            }
        }
    }

    private func togglePlay() {
        guard let item = player.currentItem else { return }
        if player.rate == 0 {
            if item.duration.isNumeric, item.currentTime() >= item.duration { player.seek(to: .zero) }
            player.play()
        } else {
            player.pause()
        }
    }

    // MARK: Menu actions

    @objc func revealInFinder(_ sender: Any?) {
        guard let url = shown?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func openInSystemApp(_ sender: Any?) {
        guard let item = shown else { return }
        let id = item.kind == .video ? "com.apple.QuickTimePlayerX" : "com.apple.Preview"
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        if item.kind == .video { player.pause() }
        NSWorkspace.shared.open([item.url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func copy(_ sender: Any?) {
        guard let url = shown?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
    }

    /// ⌘P: the standard print panel (printer, copies, pages, paper size, preview).
    /// A PDF prints every page scaled to the paper; a photo prints on one page, fitted and
    /// centred, turned the way it is shown.
    @objc func printDocument(_ sender: Any?) {
        guard let item = shown, let window else { return }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        let op: NSPrintOperation?
        switch item.kind {
        case .pdf: op = pdfView.document?.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true)
        case .image: op = photoPrintOperation(item.url, info)
        case .video: op = nil
        }
        guard let op else { NSSound.beep(); return }
        op.jobTitle = item.url.deletingPathExtension().lastPathComponent
        op.printPanel.options.formUnion([.showsCopies, .showsPageRange, .showsPaperSize,
                                         .showsOrientation, .showsScaling, .showsPreview])
        op.runModal(for: window, delegate: self,
                    didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
    }

    @objc private func printOperationDidRun(_ op: NSPrintOperation, success: Bool,
                                            contextInfo: UnsafeMutableRawPointer?) {
        releaseMemorySoon() // the print-size photo is gone with the operation
    }

    private func photoPrintOperation(_ url: URL, _ info: NSPrintInfo) -> NSPrintOperation? {
        // 3600 px on the long side is 300 dpi on A4/Letter, without decoding a 24 MP photo in full.
        let image: CGImage?
        switch Self.decode(url, maxPixels: 3600, viaQuickLook: false, scale: 1) {
        case .still(let cg): image = cg
        case .animated(let ns): image = ns.cgImage(forProposedRect: nil, context: nil, hints: nil)
        case nil: image = nil
        }
        guard let image else { return nil }
        let turns = ((quarterTurns % 4) + 4) % 4
        var size = NSSize(width: image.width, height: image.height)
        if turns % 2 == 1 { size = NSSize(width: size.height, height: size.width) }
        info.orientation = size.width > size.height ? .landscape : .portrait
        for m in [\NSPrintInfo.topMargin, \.bottomMargin, \.leftMargin, \.rightMargin] { info[keyPath: m] = 18 }
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        // Lay the photo out at the page's printable size; .fit rescales it if the paper changes.
        let page = info.imageablePageBounds.size
        let fit = min(page.width / size.width, page.height / size.height)
        let view = PrintPhotoView(image: image, turns: turns,
                                  size: NSSize(width: size.width * fit, height: size.height * fit))
        return NSPrintOperation(view: view, printInfo: info)
    }

    @objc func toggleHideRaw(_ sender: Any?) {
        let current = shown?.url
        hideRaw.toggle()
        applyFilter()
        // Stay on the same photo, or on its JPG twin when its RAW copy was just hidden.
        let base = current?.deletingPathExtension().lastPathComponent
        let index = items.firstIndex { $0.url == current }
            ?? items.firstIndex { $0.url.deletingPathExtension().lastPathComponent == base } ?? 0
        select(index)
    }

    @objc func moveToTrash(_ sender: Any?) {
        let row = table.selectedRow
        guard row >= 0, row < items.count else { return }
        let url = items[row].url
        if shown?.url == url { stopVideo(); pdfView.document = nil; shown = nil }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            NSSound.beep()
            return
        }
        allItems.removeAll { $0.url == url }
        items.remove(at: row)
        thumbs.removeObject(forKey: url as NSURL)
        table.removeRows(at: [row], withAnimation: .effectFade)
        select(row)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleHideRaw(_:)):
            item.state = hideRaw ? .on : .off
            return true
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(zoomToFit(_:)),
             #selector(rotateLeft(_:)), #selector(rotateRight(_:)):
            return shown?.kind == .image || shown?.kind == .pdf
        case #selector(printDocument(_:)):
            return shown?.kind == .image || shown?.kind == .pdf
        case #selector(revealInFinder(_:)), #selector(moveToTrash(_:)),
             #selector(openInSystemApp(_:)), #selector(copy(_:)):
            return shown != nil
        default:
            return true
        }
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        decoder.cancelAllOperations()
        prefetched = nil
        player.replaceCurrentItem(with: nil)
        pdfView.document = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        NotificationCenter.default.removeObserver(self)
        onClose?()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: ThumbCell.id, owner: nil) as? ThumbCell ?? ThumbCell()
        let item = items[row]
        let url = item.url
        cell.url = url
        cell.label.stringValue = url.lastPathComponent
        cell.badge.isHidden = item.kind != .video
        if let cached = thumbs.object(forKey: url as NSURL) {
            cell.thumb.image = cached
            return cell
        }
        cell.thumb.image = nil
        let scale = window?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 140, height: 84), scale: scale,
            representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self, weak cell] rep, _ in
            guard let image = rep?.nsImage else { return }
            DispatchQueue.main.async {
                self?.thumbs.setObject(image, forKey: url as NSURL)
                if cell?.url == url { cell?.thumb.image = image }
            }
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        if row >= 0, row < items.count { display(row) }
    }
}

/// The right-hand area; tells the controller when its size changes.
final class StageView: NSView {
    var onLayout: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Sidebar row: thumbnail, play badge for videos, file name.
final class ThumbCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("thumb")
    var url: URL?
    let thumb = NSImageView()
    let badge = NSImageView()
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        thumb.imageScaling = .scaleProportionallyDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 4
        thumb.layer?.masksToBounds = true
        badge.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "Video")?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .regular)
                .applying(.init(paletteColors: [.white, NSColor.black.withAlphaComponent(0.45)])))
        label.font = .systemFont(ofSize: 11)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.textColor = .secondaryLabelColor
        for v in [thumb, badge, label] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            thumb.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            thumb.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            thumb.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            thumb.bottomAnchor.constraint(equalTo: label.topAnchor, constant: -3),
            badge.centerXAnchor.constraint(equalTo: thumb.centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: thumb.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        thumb.setContentCompressionResistancePriority(.init(1), for: .vertical)
        thumb.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// One photo for printing, turned like the screen and filling its frame (which has its shape).
private final class PrintPhotoView: NSView {
    private let image: CGImage
    private let turns: Int

    init(image: CGImage, turns: Int, size: NSSize) {
        self.image = image
        self.turns = turns
        super.init(frame: NSRect(origin: .zero, size: size))
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.rotate(by: -CGFloat(turns) * .pi / 2)
        let drawn = turns % 2 == 0 ? bounds.size : NSSize(width: bounds.height, height: bounds.width)
        ctx.draw(image, in: CGRect(x: -drawn.width / 2, y: -drawn.height / 2,
                                   width: drawn.width, height: drawn.height))
    }
}
