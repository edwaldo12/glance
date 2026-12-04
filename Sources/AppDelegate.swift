import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var viewer: ViewerController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = makeMenu()
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        show(urls)
    }

    // Launched (or Dock-clicked) with nothing to show: ask for a file or folder.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        openDocument(nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.image, .movie, .pdf, .folder]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            show([url])
        } else if viewer == nil {
            NSApp.terminate(nil)
        }
    }

    private func show(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if viewer == nil {
            let v = ViewerController()
            v.onClose = { [weak self] in self?.viewer = nil }
            viewer = v
        }
        viewer?.open(urls)
        viewer?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Default viewer

    @objc func makeDefault(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Open photos and videos with Glance?"
        alert.informativeText = "Double-clicking a photo or video in Finder will open it in Glance. "
            + "macOS may ask you to confirm: choose Glance."
        alert.addButton(withTitle: "Photos & Videos")
        alert.addButton(withTitle: "Photos, Videos & PDFs")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: DefaultApps.claim(includePDF: false)
        case .alertSecondButtonReturn: DefaultApps.claim(includePDF: true)
        default: return
        }
    }

    @objc func restoreDefault(_ sender: Any?) {
        DefaultApps.restore()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { true }

    // MARK: Menu

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector?, _ key: String,
                  _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        typealias V = ViewerController

        submenu("Glance", [
            item("About Glance", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Make Glance the Default Viewer…", #selector(makeDefault(_:)), ""),
            item("Give Defaults Back to Preview & QuickTime", #selector(restoreDefault(_:)), ""),
            .separator(),
            item("Hide Glance", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item("Quit Glance", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("File", [
            item("Open…", #selector(openDocument(_:)), "o"),
            item("Open in Preview / QuickTime", #selector(V.openInSystemApp(_:)), "o", [.command, .shift]),
            item("Show in Finder", #selector(V.revealInFinder(_:)), "r", [.command, .shift]),
            .separator(),
            item("Move to Trash", #selector(V.moveToTrash(_:)), "\u{8}"),
            .separator(),
            item("Print…", #selector(V.printDocument(_:)), "p"),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        submenu("Edit", [
            item("Copy", #selector(V.copy(_:)), "c"),
        ])
        submenu("View", [
            item("Zoom In", #selector(V.zoomIn(_:)), "="),
            item("Zoom Out", #selector(V.zoomOut(_:)), "-"),
            item("Fit to Window", #selector(V.zoomToFit(_:)), "0"),
            .separator(),
            item("Rotate Left", #selector(V.rotateLeft(_:)), "l"),
            item("Rotate Right", #selector(V.rotateRight(_:)), "r"),
            .separator(),
            item("Hide RAW Copies (DNG next to JPG)", #selector(V.toggleHideRaw(_:)), "d", [.command, .shift]),
            item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
        ])
        return main
    }
}
