import AppKit
import ImageIO
import ReferenceCore
import XCTest
@testable import Valora

@MainActor
final class ArtworkResourceLifetimeTests: XCTestCase {
    private final class Backing: Sendable {}

    func testPreparedCoverReleasesEncodedDataAndPreservesTranslucentPixels() throws {
        let size = 16
        let context = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: 4 * size, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.5, blue: 0.8, alpha: 0.7)
        context.fill(CGRect(x: 1, y: 2, width: 12, height: 10))
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        let source = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(source as CFData, nil))
        let original = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        weak var backing: Backing?
        let prepared = try autoreleasepool {
            let lifetime = Backing()
            backing = lifetime
            let storage = UnsafeMutablePointer<UInt8>.allocate(capacity: source.count)
            source.copyBytes(to: storage, count: source.count)
            let input = Data(bytesNoCopy: storage, count: source.count, deallocator: .custom { [lifetime] ptr, _ in
                withExtendedLifetime(lifetime) { ptr.deallocate() }
            })
            return try XCTUnwrap(PreparedArtwork.prepare(input))
        }
        XCTAssertNil(backing)
        let result = prepared.materialize()
        let expected = ArtworkPalette.samples(original)
        XCTAssertEqual(result.identity, expected.identity)
        XCTAssertEqual(result.colors, expected.colors)
        let bitmap = try XCTUnwrap(result.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(bitmap.alphaInfo, original.alphaInfo)
        XCTAssertEqual(bitmap.colorSpace, original.colorSpace)
        XCTAssertEqual(ArtworkPalette.samples(bitmap).identity, expected.identity)
    }

    private func cover() -> NSImage { NSImage(size: NSSize(width: 20, height: 20)) }

    func testOnlyDisplayedImageSurvivesUntilSwapAndSleepDoesNotRetainOwner() async throws {
        var transition: ArtworkTransitionController? = ArtworkTransitionController()
        weak let owner = transition
        weak var outgoing: NSImage?
        weak var duplicate: NSImage?
        autoreleasepool {
            let first = cover()
            let shadow = cover()
            transition?.update(image: first, identity: "A", animated: true)
            transition?.update(image: shadow, identity: "A", animated: true)
            outgoing = first
            duplicate = shadow
        }
        XCTAssertNil(duplicate)
        let next = cover()
        transition?.update(image: next, identity: "B", animated: true)
        XCTAssertNotNil(outgoing)
        XCTAssertTrue(transition?.image === outgoing)
        let deadline = ContinuousClock.now + .seconds(2)
        while transition?.state.phase == .outgoing, .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(transition?.state.phase, .incoming)
        XCTAssertNil(outgoing)
        XCTAssertTrue(transition?.image === next)
        transition = nil
        XCTAssertNil(owner)
    }

    func testSupersededQueueAndClearedTargetReleaseFrames() {
        let transition = ArtworkTransitionController()
        transition.update(image: cover(), identity: "A", animated: true)
        let target = cover()
        transition.update(image: target, identity: "B", animated: true)
        weak var queued: NSImage?
        weak var replacement: NSImage?
        autoreleasepool {
            let third = cover()
            transition.update(image: third, identity: "C", animated: true)
            queued = third
        }
        XCTAssertNotNil(queued)
        autoreleasepool {
            let back = cover()
            transition.update(image: back, identity: "A", animated: true)
            replacement = back
        }
        XCTAssertNil(queued)
        XCTAssertNotNil(replacement)
        XCTAssertEqual(transition.state.queued, "A")
        transition.update(image: target, identity: "B", animated: true)
        XCTAssertNil(replacement)
        XCTAssertNil(transition.state.queued)
        transition.update(image: nil, identity: "", animated: true)
        XCTAssertNil(transition.image)
        XCTAssertEqual(transition.state.phase, .idle)
        transition.stop()
    }

    func testQueuedReplacementDisplaysItsOwnPixelsAfterBothSwaps() async throws {
        let transition = ArtworkTransitionController()
        defer { transition.stop() }
        let newest = cover()
        transition.update(image: cover(), identity: "A", animated: true)
        transition.update(image: cover(), identity: "B", animated: true)
        transition.update(image: cover(), identity: "C", animated: true)
        transition.update(image: newest, identity: "C", animated: true)
        let deadline = ContinuousClock.now + .seconds(3)
        while transition.state.current != "C", .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(transition.state.current, "C")
        XCTAssertTrue(transition.image === newest)
        XCTAssertNil(transition.state.queued)
    }

    func testPageOwnerCanRetireDuringIncomingSpring() async throws {
        var flip: ExpandedPageFlip? = ExpandedPageFlip()
        weak let owner = flip
        var swaps = 0
        flip?.start(animated: true) { swaps += 1 }
        let deadline = ContinuousClock.now + .seconds(2)
        while (swaps == 0 || flip?.scale != 1), .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(swaps, 1)
        XCTAssertTrue(flip?.isRunning == true)
        flip = nil
        XCTAssertNil(owner)
    }
}
