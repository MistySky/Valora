import AppKit

@MainActor
enum LauncherActionBarGlyphs {
    static let ink = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
        case .darkAqua: NSColor(srgbRed: 0.66, green: 0.66, blue: 0.68, alpha: 1)
        case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua: .labelColor
        default: NSColor(srgbRed: 190 / 255, green: 190 / 255, blue: 191 / 255, alpha: 1)
        }
    }

    static let caption = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
        case .darkAqua: NSColor(srgbRed: 0.81, green: 0.81, blue: 0.82, alpha: 1)
        case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua: .labelColor
        default: NSColor(srgbRed: 101 / 255, green: 101 / 255, blue: 101 / 255, alpha: 1)
        }
    }

    private static let templates = Dictionary(uniqueKeysWithValues: (LauncherBarItem.main + [.more]).map {
        ($0, draw($0, colored: false))
    })
    private static let openImage = draw(.action(.open), colored: true)

    static func image(for item: LauncherBarItem, enabled: Bool) -> NSImage? {
        item == .action(.open) && enabled ? openImage : templates[item]
    }

    // Draw once per image representation. The button's tint supplies hover-independent
    // light, dark and disabled colors, and the vector stays sharp on either display scale.
    private static func draw(_ item: LauncherBarItem, colored: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 28, height: 28), flipped: true) { _ in
            NSColor.black.set()
            switch item {
            case .action(.open):
                if colored { NSColor(srgbRed: 34 / 255, green: 112 / 255, blue: 245 / 255, alpha: 1).setFill() }
                for origin in [CGPoint(x: 4, y: 4), CGPoint(x: 4, y: 15), CGPoint(x: 15, y: 15)] {
                    NSBezierPath(roundedRect: NSRect(origin: origin, size: NSSize(width: 9, height: 9)),
                                 xRadius: 2, yRadius: 2).fill()
                }
                if colored { NSColor(srgbRed: 150 / 255, green: 195 / 255, blue: 1, alpha: 1).setFill() }
                NSBezierPath(ovalIn: NSRect(x: 15, y: 4, width: 9, height: 9)).fill()
            case .action(.revealInFinder):
                stroke(NSBezierPath(roundedRect: .init(x: 4.2, y: 4.2, width: 19.6, height: 19.6), xRadius: 1.9, yRadius: 1.9))
                line([.init(x: 9.3, y: 9.1), .init(x: 9.3, y: 11.1)])
                line([.init(x: 18.9, y: 9.1), .init(x: 18.9, y: 11.1)])
                let face = NSBezierPath()
                face.move(to: .init(x: 15.2, y: 4.5))
                face.curve(to: .init(x: 13.0, y: 14.6), controlPoint1: .init(x: 13.9, y: 7.3), controlPoint2: .init(x: 13, y: 11.4))
                face.line(to: .init(x: 15.6, y: 14.6))
                face.curve(to: .init(x: 16.5, y: 23.3), controlPoint1: .init(x: 15.2, y: 18), controlPoint2: .init(x: 16, y: 21.5))
                face.move(to: .init(x: 8.4, y: 17.2))
                face.curve(to: .init(x: 20.1, y: 17), controlPoint1: .init(x: 12, y: 19.7), controlPoint2: .init(x: 17.1, y: 19.7))
                stroke(face)
            case .action(.editAlias):
                line([.init(x: 5, y: 23), .init(x: 6.3, y: 17.8), .init(x: 18.2, y: 5.9),
                      .init(x: 22.2, y: 9.9), .init(x: 10.3, y: 21.8), .init(x: 5, y: 23)])
                line([.init(x: 15.8, y: 8.3), .init(x: 19.8, y: 12.3)])
            case .action(.quit), .action(.restart):
                let corners: [NSPoint] = [.init(x: 9.5, y: 4), .init(x: 18.5, y: 4), .init(x: 24, y: 9.5),
                                          .init(x: 24, y: 18.5), .init(x: 18.5, y: 24), .init(x: 9.5, y: 24),
                                          .init(x: 4, y: 18.5), .init(x: 4, y: 9.5)]
                let outline = NSBezierPath()
                outline.move(to: .init(x: 6.8, y: 6.7))
                for index in corners.indices { outline.appendArc(from: corners[index], to: corners[(index + 1) % 8], radius: 2) }
                outline.close()
                stroke(outline)
                if item == .action(.quit) {
                    line([.init(x: 10.1, y: 10.1), .init(x: 17.9, y: 17.9)])
                    line([.init(x: 17.9, y: 10.1), .init(x: 10.1, y: 17.9)])
                } else {
                    for ray in 0..<8 {
                        let angle = CGFloat(ray) * .pi / 4
                        line([.init(x: 14 + 3.2 * cos(angle), y: 14 + 3.2 * sin(angle)),
                              .init(x: 14 + 6.2 * cos(angle), y: 14 + 6.2 * sin(angle))])
                    }
                }
            case .action(.showInfo):
                line([.init(x: 6.2, y: 4.1), .init(x: 15.9, y: 4.1), .init(x: 22, y: 10.2),
                      .init(x: 22, y: 23.9), .init(x: 6.2, y: 23.9), .init(x: 6.2, y: 4.1)])
                line([.init(x: 15.9, y: 4.1), .init(x: 15.9, y: 10.2), .init(x: 22, y: 10.2)])
                for (y, end) in [(11.0, 12.3), (15.6, 18.4), (19.9, 18.4)] {
                    line([.init(x: 9.7, y: y), .init(x: end, y: y)])
                }
            case .more:
                for x in [7, 14, 21] { NSBezierPath(ovalIn: .init(x: CGFloat(x) - 1.5, y: 12.5, width: 3, height: 3)).fill() }
            }
            return true
        }
        image.isTemplate = !colored
        return image
    }

    private static func line(_ points: [NSPoint]) {
        let path = NSBezierPath()
        for (index, point) in points.enumerated() {
            if index == 0 { path.move(to: point) } else { path.line(to: point) }
        }
        stroke(path)
    }

    private static func stroke(_ path: NSBezierPath) {
        path.lineWidth = 1.4
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }
}
