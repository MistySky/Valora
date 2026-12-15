import CoreGraphics
import Foundation
import ImageIO

// swift Resources/MenuBarIcon-Listener/export.swift <output-directory>
// Listener's template uses independent, pixel-fitted artwork. The mask's
// negative space lets the system menu-bar tint define both eyes.
func mask(scale: Int) -> CGImage {
    let width = 22 * scale, height = 18 * scale
    let context = CGContext(data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    context.setFillColor(gray: 0, alpha: 1)
    context.setStrokeColor(gray: 0, alpha: 1)
    context.translateBy(x: 11, y: 9)
    context.rotate(by: -6 * .pi / 180)
    context.translateBy(x: -11, y: -9)
    // Let the headband and cushions meet, leaving a gap on both sides of the face.
    context.move(to: CGPoint(x: 3.3, y: 10.5))
    context.addCurve(to: CGPoint(x: 11, y: 2), control1: CGPoint(x: 3.3, y: 5.6),
                     control2: CGPoint(x: 6.4, y: 2))
    context.addCurve(to: CGPoint(x: 18.7, y: 10.5), control1: CGPoint(x: 15.6, y: 2),
                     control2: CGPoint(x: 18.7, y: 5.6))
    context.setLineWidth(scale == 1 ? 2 : 1.65)
    context.strokePath()
    for side in 0...1 {
        context.saveGState()
        if side == 1 {
            context.translateBy(x: 22, y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        context.move(to: CGPoint(x: 3.35, y: 7.6))
        context.addQuadCurve(to: CGPoint(x: 4, y: 8.4), control: CGPoint(x: 4, y: 7.6))
        context.addLine(to: CGPoint(x: 4, y: 14.25))
        context.addQuadCurve(to: CGPoint(x: 3.3, y: 15), control: CGPoint(x: 4, y: 15))
        context.addCurve(to: CGPoint(x: 1.25, y: 11.3), control1: CGPoint(x: 1.8, y: 15),
                         control2: CGPoint(x: 1.25, y: 13.55))
        context.addCurve(to: CGPoint(x: 3.35, y: 7.6), control1: CGPoint(x: 1.25, y: 9.25),
                         control2: CGPoint(x: 1.8, y: 7.6))
        context.fillPath()
        context.restoreGState()
    }
    let face = CGMutablePath()
    face.move(to: CGPoint(x: 6, y: 6))
    face.addLine(to: CGPoint(x: 16, y: 6))
    face.addQuadCurve(to: CGPoint(x: 17, y: 7), control: CGPoint(x: 17, y: 6))
    face.addLine(to: CGPoint(x: 17, y: 12.1))
    face.addCurve(to: CGPoint(x: 12.7, y: 16.5), control1: CGPoint(x: 17, y: 15),
                  control2: CGPoint(x: 15.55, y: 16.5))
    face.addLine(to: CGPoint(x: 9.3, y: 16.5))
    face.addCurve(to: CGPoint(x: 5, y: 12.1), control1: CGPoint(x: 6.45, y: 16.5),
                  control2: CGPoint(x: 5, y: 15))
    face.addLine(to: CGPoint(x: 5, y: 7))
    face.addQuadCurve(to: CGPoint(x: 6, y: 6), control: CGPoint(x: 5, y: 6))
    face.closeSubpath()
    context.addPath(face)
    context.fillPath()
    context.setBlendMode(.clear)
    for x: CGFloat in [8, 12] {
        context.addPath(CGPath(roundedRect: CGRect(x: x, y: 9, width: 2, height: 4.5),
                               cornerWidth: 1, cornerHeight: 1, transform: nil))
        context.fillPath()
    }
    return context.makeImage()!
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for scale in 1...3 {
    let suffix = scale == 1 ? "" : "@\(scale)x"
    let url = output.appendingPathComponent("MenuBarIcon\(suffix).png")
    let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(file, mask(scale: scale), nil)
    precondition(CGImageDestinationFinalize(file))
}
