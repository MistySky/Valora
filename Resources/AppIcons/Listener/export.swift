// Native artwork for 小听 · 白橙. Supply an output .iconset directory.
import CoreGraphics
import Foundation
import ImageIO

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
  CGColor(
    colorSpace: srgb,
    components: [CGFloat(v >> 16) / 255, CGFloat((v >> 8) & 255) / 255, CGFloat(v & 255) / 255, a])!
}
func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x, y: y) }
extension CGMutablePath {
  func m(_ x: CGFloat, _ y: CGFloat) { move(to: p(x, y)) }
  func l(_ x: CGFloat, _ y: CGFloat) { addLine(to: p(x, y)) }
  func c(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
    addCurve(to: p(x, y), control1: p(x1, y1), control2: p(x2, y2))
  }
}
func gradient(
  _ g: CGContext, _ path: CGPath, _ from: CGPoint, _ to: CGPoint, _ colors: [CGColor],
  locations: [CGFloat]? = nil
) {
  g.saveGState()
  g.addPath(path)
  g.clip()
  let gradient = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: locations)!
  g.drawLinearGradient(
    gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  g.restoreGState()
}
func fill(
  _ g: CGContext, _ path: CGPath, _ color: CGColor, shadow: CGColor? = nil, offset: CGFloat = 0,
  blur: CGFloat = 0
) {
  g.saveGState()
  if let shadow { g.setShadow(offset: .init(width: 0, height: -offset), blur: blur, color: shadow) }
  g.setFillColor(color)
  g.addPath(path)
  g.fillPath()
  g.restoreGState()
}
func tilePath() -> CGPath {
  // Continuous corners, with a long tangent where the curve meets each edge.
  let d = CGMutablePath()
  d.m(394, 100)
  d.l(630, 100)
  d.c(725, 100, 772, 100, 822, 127)
  d.c(854, 144, 880, 170, 897, 202)
  d.c(924, 252, 924, 299, 924, 394)
  d.l(924, 630)
  d.c(924, 725, 924, 772, 897, 822)
  d.c(880, 854, 854, 880, 822, 897)
  d.c(772, 924, 725, 924, 630, 924)
  d.l(394, 924)
  d.c(299, 924, 252, 924, 202, 897)
  d.c(170, 880, 144, 854, 127, 822)
  d.c(100, 772, 100, 725, 100, 630)
  d.l(100, 394)
  d.c(100, 299, 100, 252, 127, 202)
  d.c(144, 170, 170, 144, 202, 127)
  d.c(252, 100, 299, 100, 394, 100)
  d.closeSubpath()
  return d
}
func createTile(_ g: CGContext, size: CGFloat) {
  let base = tilePath()
  let scale = size / 1024
  fill(
    g, base, rgb(0x222222, 0.36), shadow: rgb(0x0B1024, 0.28), offset: 13 * scale, blur: 22 * scale)
  let colors = [rgb(0xFFFFFF), rgb(0xFAFAFB), rgb(0xE9EAF0)]
  gradient(g, base, p(512, 100), p(512, 924), colors)
  guard size >= 40 else { return }
  g.saveGState()
  g.addPath(base)
  g.clip()
  g.setLineWidth(10)
  g.setStrokeColor(rgb(0xffffff, 0.7))
  g.addPath(base)
  g.strokePath()
  g.restoreGState()
}
// MARK: original vector marks
func roundRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath
{
  CGPath(
    roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius, cornerHeight: radius,
    transform: nil)
}
func edge(_ g: CGContext, _ path: CGPath, _ width: CGFloat, _ color: CGColor) {
  g.saveGState()
  g.addPath(path)
  g.clip()
  g.addPath(path)
  g.setLineWidth(width * 2)
  g.setStrokeColor(color)
  g.strokePath()
  g.restoreGState()
}
// A Mac-style notch with the pause symbol for eyes.
func listener(_ g: CGContext, size: CGFloat) {
  let s = size / 1024
  g.saveGState()
  g.translateBy(x: 512, y: 515)
  g.rotate(by: -6 * .pi / 180)
  g.translateBy(x: -512, y: -515)
  let arc = CGMutablePath()
  arc.m(245, 556)
  arc.l(245, 512)
  arc.c(245, 347, 361, 232, 512, 232)
  arc.c(663, 232, 779, 347, 779, 512)
  arc.l(779, 556)
  let band = arc.copy(
    strokingWithWidth: size <= 32 ? 78 : 63, lineCap: .round, lineJoin: .round, miterLimit: 1)
  fill(g, band, rgb(0x241920), shadow: rgb(0x44210A, 0.22), offset: 11 * s, blur: 18 * s)
  gradient(g, band, p(512, 200), p(512, 452), [rgb(0x464650), rgb(0x26262B), rgb(0x111116)])
  if size >= 128 { edge(g, band, 3, rgb(0xFFFFFF, 0.08)) }

  let face = CGMutablePath()
  face.m(256, 390)
  face.l(768, 390)
  face.c(791, 390, 798, 403, 784, 421)
  face.c(777, 430, 772, 440, 770, 450)
  face.c(763, 483, 767, 549, 763, 608)
  face.c(759, 715, 704, 772, 592, 776)
  face.c(549, 778, 475, 778, 432, 776)
  face.c(320, 772, 265, 715, 261, 608)
  face.c(257, 549, 261, 483, 254, 450)
  face.c(252, 440, 247, 430, 240, 421)
  face.c(226, 403, 233, 390, 256, 390)
  face.closeSubpath()
  fill(g, face, rgb(0x0C0B12), shadow: rgb(0x201C32, 0.26), offset: 20 * s, blur: 32 * s)
  gradient(g, face, p(512, 390), p(512, 775), [rgb(0x303039), rgb(0x17171D), rgb(0x0C0C12)])
  if size >= 128 {
    edge(g, face, 3, rgb(0x423D48, 0.45))
    let lip = CGMutablePath()
    lip.m(256, 393)
    lip.l(768, 393)
    g.addPath(lip)
    g.setStrokeColor(rgb(0x5D5C64))
    g.setLineWidth(4)
    g.strokePath()
  }
  for side in 0...1 {
    g.saveGState()
    if side == 1 {
      g.translateBy(x: 1024, y: 0)
      g.scaleBy(x: -1, y: 1)
    }
    let cup = CGMutablePath()
    cup.m(263, 445)
    cup.c(196, 450, 163, 501, 163, 580)
    cup.c(163, 657, 196, 709, 263, 715)
    cup.c(311, 718, 328, 696, 328, 648)
    cup.l(328, 512)
    cup.c(328, 464, 311, 442, 263, 445)
    cup.closeSubpath()
    fill(g, cup, rgb(0xC93406), shadow: rgb(0x491804, 0.35), offset: 12 * s, blur: 20 * s)
    gradient(g, cup, p(246, 446), p(246, 715), [rgb(0xFFBC2C), rgb(0xFF7505), rgb(0xF24805)])
    if size >= 64 {
      edge(g, cup, 3.5, rgb(0xffdd70, 0.32))
      let cushion = roundRect(235, 444, 96, 272, 46)
      fill(g, cushion, rgb(0xed4004), shadow: rgb(0x981800, 0.23), offset: 4 * s, blur: 11 * s)
      gradient(g, cushion, p(281, 444), p(281, 716), [rgb(0xFFA22C), rgb(0xFF5D07), rgb(0xE73707)])
      edge(g, cushion, 2.5, rgb(0xffdf7a, 0.28))
    }
    g.restoreGState()
  }
  let eyeWidth: CGFloat = size == 16 ? 94 : (size == 32 ? 80 : 65)
  let eyeHeight: CGFloat = size <= 32 ? 166 : 139
  let centers: [CGFloat] = size == 16 ? [446, 610] : [463, 604]
  for x in centers {
    let eye = roundRect(x - eyeWidth / 2, 569 - eyeHeight / 2, eyeWidth, eyeHeight, eyeWidth / 2)
    fill(g, eye, rgb(0xffffff))
  }
  g.restoreGState()
}
func raster(_ n: Int) -> CGImage {
  let size = CGFloat(n)
  let g = CGContext(
    data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: srgb,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  g.setAllowsAntialiasing(true)
  g.setShouldAntialias(true)
  g.translateBy(x: 0, y: size)
  g.scaleBy(x: size / 1024, y: -size / 1024)
  // Align the straight edges on the same pixel grid as the built-in
  // application icons. A fractional pixel is conspicuous at Finder sizes.
  if let margin = [16: 2, 32: 3, 64: 7, 128: 13][n] {
    let ratio = (size - 2 * CGFloat(margin)) * 1024 / (824 * size)
    g.translateBy(x: 512, y: 512)
    g.scaleBy(x: ratio, y: ratio)
    g.translateBy(x: -512, y: -512)
  }
  createTile(g, size: size)
  listener(g, size: size)
  return g.makeImage()!
}
func writePNG(_ image: CGImage, _ url: URL) {
  let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, image, nil)
  precondition(CGImageDestinationFinalize(dest))
}
let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] {
  for k in [1, 2] {
    let filename = "icon_\(n)x\(n)" + (k == 2 ? "@2x" : "") + ".png"
    writePNG(raster(n * k), dir.appendingPathComponent(filename))
  }
}
