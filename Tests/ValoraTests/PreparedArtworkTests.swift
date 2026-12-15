import AppKit
import ImageIO
import XCTest
@testable import Valora

@MainActor
final class PreparedArtworkTests: XCTestCase {
    private func artwork(width: Int, height: Int, orientation: Int? = nil,
                         space: CFString = CGColorSpace.sRGB,
                         draw: (CGContext) -> Void) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: try XCTUnwrap(CGColorSpace(name: space)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(context)
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data, (orientation == nil ? "public.png" : "public.tiff") as CFString, 1, nil))
        let options = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), options)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func compareWithImagePath(_ data: Data) async throws -> PreparedArtwork {
        let expectedImage = try XCTUnwrap(ArtworkImage.prepare(data))
        let expected = ArtworkPalette.extract(expectedImage)
        let result = await Task.detached { PreparedArtwork.prepare(data) }.value
        let prepared = try XCTUnwrap(result)
        let actual = prepared.materialize()
        XCTAssertEqual(actual.image.size, expectedImage.size)
        XCTAssertFalse(actual.identity.isEmpty)
        XCTAssertEqual(actual.identity, expected.identity)
        XCTAssertEqual(actual.colors, expected.colors)
        XCTAssertEqual(ArtworkPalette.extract(actual.image).identity, actual.identity)
        return prepared
    }

    func testSmallImageKeepsKnownPixelDigestAndFreshImageWrappers() async throws {
        let data = try artwork(width: 3, height: 2) { context in
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
        }
        let prepared = try await compareWithImagePath(data)
        let first = prepared.materialize()
        XCTAssertEqual(first.image.size, NSSize(width: 3, height: 2))
        XCTAssertEqual(first.identity,
                       "4d0c5be6b81ba40cc25baaae996e9bcae87c0eab0397f220fd5045d07ce76579")
        XCTAssertFalse(first.image === prepared.materialize().image)
    }

    func testPaletteFiltersLowAlphaAndNearbyColorsAndKeepsTieOrder() async throws {
        let data = try artwork(width: 32, height: 32) { context in
            let stripes: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (1, 0, 0, 1), (0, 1, 0, 1), (0, 0, 1, 1),
                (0.84, 0, 0, 1), (1, 1, 1, 0.25)
            ]
            var x = 0
            for (index, color) in stripes.enumerated() {
                let width = index < 3 ? 8 : 4
                context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
                context.fill(CGRect(x: x, y: 0, width: width, height: 32))
                x += width
            }
        }
        let prepared = try await compareWithImagePath(data)
        XCTAssertEqual(prepared.materialize().colors, [
            NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1),
            NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
            NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        ])
    }

    func testOrientedAndWideGamutArtworkUseTheSameRenderedPixels() async throws {
        for width in [120, 384] {
            let height = width / 2
            let data = try artwork(width: width, height: height, orientation: 6,
                                   space: CGColorSpace.displayP3) { context in
                context.setFillColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
                context.setFillColor(red: 0.1, green: 0.8, blue: 0.4, alpha: 0.8)
                context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
            }
            let prepared = try await compareWithImagePath(data)
            let longest = min(width, ArtworkImage.maxPixel)
            XCTAssertEqual(prepared.materialize().image.size,
                           NSSize(width: longest / 2, height: longest))
        }
    }

    func testTransparentAndInvalidInput() async throws {
        let data = try artwork(width: 4, height: 4) { context in
            context.clear(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let prepared = try await compareWithImagePath(data)
        XCTAssertTrue(prepared.materialize().colors.isEmpty)
        XCTAssertNil(PreparedArtwork.prepare(Data()))
        XCTAssertNil(PreparedArtwork.prepare(Data([0, 1, 2, 3])))
    }
}
