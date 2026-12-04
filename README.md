# Glance

A tiny native macOS viewer for photos, videos and PDFs. Open one file and everything else in
its folder appears in a thumbnail strip on the left, like the Photos app on Windows. Use the
arrow keys to go through them.

- **Native:** AppKit, AVKit, PDFKit and Quick Look. No Electron, no SwiftUI, no third-party code.
- **Small:** about 340 KB on disk.
- **Measured on an M-series Mac (macOS 27):**
  - about 115 MB with a photo open (this includes the next photo, decoded ahead);
  - about 100 MB with a 24 MP DNG;
  - about 80–160 MB while a 4K video plays;
  - about 250 MB while zoomed into a 24 MP photo.
- **Light on RAM:**
  - Photos are decoded at screen size, never at full size.
  - RAW files (DNG, …) are developed by Quick Look in a separate system process, and zooming uses their embedded full-size preview, so the RAW pipeline never loads into Glance.
  - Full-detail decoding happens only while you are zoomed in, and is released when you zoom out.
  - Only one photo is decoded ahead: the next one in the direction you are going, so the arrow keys show it sharp at once. While a photo is still decoding, its thumbnail stands in at full size.
  - Thumbnails come from the system Quick Look cache, and Glance keeps only a small in-memory cache.
  - The app quits when you close its window.
- **One window:** opening another file reuses the same window. Selecting everything in Finder and pressing ⌘O shows it all in that window.

## What it opens

| Kind | Formats |
|---|---|
| Photos | JPG, HEIC, PNG, GIF (animated), WebP, TIFF, BMP, RAW (DNG and anything else macOS can decode) |
| Videos | MP4, MOV, M4V, 3GP (anything AVFoundation plays) |
| PDFs | PDF, with page scrolling, zoom and rotation |

MKV, AVI and WebM can't be played by macOS itself. Use IINA or VLC for those.

## Keys

| Key | Action |
|---|---|
| ← → | Previous / next file |
| ↑ ↓ | Previous / next file (scrolls pages in a PDF) |
| Home / End | First / last file |
| Space | Play / pause a video (page down in a PDF) |
| Double-click, pinch | Zoom a photo |
| ⌘= ⌘- ⌘0 | Zoom in / out / fit |
| ⌘L ⌘R | Rotate left / right (view only, the file is not changed) |
| ⇧⌘D | Hide RAW copies (a DNG next to a JPG with the same name) |
| ⌃⌘S | Show / hide the sidebar |
| ⌃⌘F, Esc | Full screen / leave full screen |
| ⌘P | Print the PDF or photo (the photo fills one page, turned as shown) |
| ⌘C | Copy the file |
| ⇧⌘O | Open in Preview / QuickTime |
| ⇧⌘R | Show in Finder |
| ⌘⌫ | Move to Trash |

## Install

You need macOS 14 or later on Apple silicon, plus the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/edwaldo12/glance.git
cd glance
scripts/build.sh install
```

`install` builds the app, copies it to `/Applications` and makes Glance the default app for
photos and videos. If macOS asks you to confirm the change, choose Glance.

**Making it the default:**
- **Photos and videos:** run `scripts/build.sh install`, or use **Glance ▸ Make Glance the Default Viewer…**, which also lets you include PDFs.
- **PDFs from the command line:** `/Applications/Glance.app/Contents/MacOS/Glance --set-default --pdf`.

**Undoing it:** use **Glance ▸ Give Defaults Back to Preview & QuickTime**, or run
`/Applications/Glance.app/Contents/MacOS/Glance --restore-default`.

The first time Glance opens a file in Documents, Desktop or Downloads, macOS asks whether
Glance may access that folder. It needs that permission to list the other files next to the
one you opened.

## Build only

```sh
scripts/build.sh        # → build/Glance.app
```

Optional signing with your own identity, so folder permissions survive rebuilds:
`GLANCE_SIGN_ID=<identity> [GLANCE_KEYCHAIN=<path> GLANCE_KEYCHAIN_PASSWORD=<pw>] scripts/build.sh`.

## License

MIT
