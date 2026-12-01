import AppKit

// Command-line helpers (used by scripts/build.sh install):
//   Glance --set-default [--pdf]   make Glance the default photo/video (and PDF) viewer
//   Glance --restore-default       give photos/PDF back to Preview, videos to QuickTime
//   Glance --check-default         print the current default per type
let args = CommandLine.arguments
if args.contains("--set-default") { DefaultApps.claim(includePDF: args.contains("--pdf")) }
if args.contains("--restore-default") { DefaultApps.restore() }
if args.contains(where: { ["--set-default", "--restore-default", "--check-default"].contains($0) }) {
    print(DefaultApps.report())
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
