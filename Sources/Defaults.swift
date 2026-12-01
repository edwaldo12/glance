import CoreServices
import Foundation

/// Which file types Glance claims as the default viewer, and how to give them back.
enum DefaultApps {
    static let video = ["public.mpeg-4", "com.apple.quicktime-movie", "com.apple.m4v-video", "public.3gpp"]
    static let photo = ["public.jpeg", "public.heic", "public.heif", "public.png", "com.adobe.raw-image",
                        "com.compuserve.gif", "org.webmproject.webp", "public.tiff", "com.microsoft.bmp"]
    static let pdf = ["com.adobe.pdf"]

    static var me: String { Bundle.main.bundleIdentifier ?? "com.edwaldo.glance" }

    /// Make Glance the default for photos and videos (and PDFs if `includePDF`).
    static func claim(includePDF: Bool = false) {
        for t in video + photo + (includePDF ? pdf : []) { set(t, me) }
    }

    /// Hand everything back to QuickTime Player / Preview.
    static func restore() {
        for t in video { set(t, "com.apple.QuickTimePlayerX") }
        for t in photo + pdf { set(t, "com.apple.Preview") }
    }

    static func report() -> String {
        (video + photo + pdf).map { t in
            let h = LSCopyDefaultRoleHandlerForContentType(t as CFString, .viewer)?
                .takeRetainedValue() as String? ?? "none"
            return "\(t) -> \(h)"
        }.joined(separator: "\n")
    }

    private static func set(_ type: String, _ bundleID: String) {
        let status = LSSetDefaultRoleHandlerForContentType(type as CFString, .all, bundleID as CFString)
        if status != noErr { FileHandle.standardError.write("\(type): failed (\(status))\n".data(using: .utf8)!) }
    }
}
