import AppKit
import UniformTypeIdentifiers

@MainActor
enum LauncherApplicationIcon {
    private static let genericPaneImages: [Data] = {
        let types: Set<UTType> = [.bundle, .item, .applicationExtension,
                                  UTType(filenameExtension: "prefPane") ?? .bundle]
        return types.compactMap { sample(NSWorkspace.shared.icon(for: $0)) }
    }()

    private static let settingsIcon: NSImage = {
        let path = "/System/Applications/System Settings.app"
        return declaredIcon(in: Bundle(path: path)) ?? NSWorkspace.shared.icon(forFile: path)
    }()

    static func load(_ app: LauncherApplication) -> NSImage {
        let fileIcon = NSWorkspace.shared.icon(forFile: app.url.path)
        guard app.openURL != nil else { return fileIcon }
        // IconServices may give an extension its own settings tile, or the generic bundle icon.
        if let pixels = sample(fileIcon), !genericPaneImages.contains(pixels) { return fileIcon }
        return declaredIcon(in: Bundle(url: app.url)) ?? settingsIcon
    }

    private static func declaredIcon(in bundle: Bundle?) -> NSImage? {
        guard let bundle else { return nil }
        for key in ["NSPrefPaneIconFile", "NSPrefPaneIconName", "CFBundleIconName", "CFBundleIconFile"] {
            guard let name = bundle.object(forInfoDictionaryKey: key) as? String, !name.isEmpty else { continue }
            if let image = bundle.image(forResource: NSImage.Name(name)) { return image }
        }
        return nil
    }

    // Resolve only a small icon representation. Generating a TIFF of an NSWorkspace icon can
    // materialize every resolution up to 1024 points, although the comparison needs only 24.
    private static func sample(_ icon: NSImage) -> Data? {
        let side = 24
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let image = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return Data(bytes: pixels, count: side * side * 4)
    }
}
