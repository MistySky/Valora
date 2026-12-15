import CryptoKit
import Foundation
import XCTest
@testable import Valora

final class MediaPerformanceTests: XCTestCase {
    func testFixedWidthCoverIdentityMatchesTheOriginalFormatterForEveryByte() {
        var covered = Set<UInt8>()
        for seed in 0..<64 {
            let digest = SHA256.hash(data: Data(repeating: UInt8(seed), count: 256))
            covered.formUnion(digest)
            let expected = digest.map { String(format: "%02x", $0) }.joined()
            let identity = ArtworkPalette.hexadecimalIdentity(digest)
            XCTAssertEqual(identity, expected)
            XCTAssertEqual(identity.utf8.count, 64)
        }
        XCTAssertEqual(covered.count, 256)
    }
}
