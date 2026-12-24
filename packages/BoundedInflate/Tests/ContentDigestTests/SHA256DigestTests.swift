import ContentDigest
import Foundation
import XCTest

final class SHA256DigestTests: XCTestCase {
    private static let patternDigests: [(count: Int, digest: String)] = [
        (0, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        (1, "ca358758f6d27e6cf45272937977a748fd88391db679ceda7dc7bf1f005ee879"),
        (55, "8aa994584139d128848eeebc4e815639ba5ab6e6e39574195a63ac4f14f7c43b"),
        (56, "ad574708f75c044c9b85de64cb568ee7711ff4f36448c6242f053ba8f6cc2b63"),
        (57, "5b46e502092be01b1100193e089fdda95638c12e19a1d24f308eb2c3d3ae849d"),
        (63, "280ed3e8ff1df845b2e7dfe6ac6cee817bef20e783cc65abc41b818b4d2fe076"),
        (64, "c6ab9724ade5b6a7a1edfffb12f3aa9181351355af8fd08c919952ad211339dd"),
        (65, "788367c73c7ddf4c53f65e68cc0d943e6227ab55b0e78ba63ace822b1c6301c0"),
        (119, "3d610547d68216dedf7435a4fb6260353911f6b3fd3f18805ddb8be285d726fe"),
        (120, "1f80156a804cb7862ad113e8200e9d74499723e7c7854d5f48776d3148e09656"),
        (127, "192409cd280e14b743642ad1343fbd3e82d9305de72c078117745a679210cc3d"),
        (128, "cc548ca2dec1f6fe4f58b2e27aa9c7521607df1130d140b55a4dad0665302356"),
        (129, "81e89a7b2911aaa7795f9e3d4910cb47d6cd2b00d83b8399481527261a1a7519"),
        (1000, "5097e7d587352f5097062ae679f37bda5802d9f875aba14c8cb4d1a188ada179"),
        (65535, "91d0a03af0efeeb5568bbdcf2bd7fe1c9d932c4d22db3643c7586c1bd1afbeb1"),
        (65536, "ef4636928161808e87035fa51983821677527ccd9661991c5d0126a778b2268a"),
        (65537, "74f3260f4a9adaf7271c910ba2d111dbae7a176afb487e1b7f655897eadf1093"),
        (200000, "8f9d1bf454d63cd9fc6edbe8f3f2331cc1f9b195c7ec90533717bf243ae966c7"),
    ]

    private func pattern(_ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: $0 * 31 + 7) }
    }

    private func hex(_ text: String) -> String {
        SHA256Digest.hexadecimal(SHA256Digest.hash(Array(text.utf8)))
    }

    func testPublishedVectors() {
        XCTAssertEqual(hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(hex(String(repeating: "a", count: 1_000_000)),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testWipingFinalizeReturnsTheDigestAndStartsOver() {
        let bytes = pattern(100)
        var digest = SHA256Digest()
        digest.update(bytes)
        let copy = digest
        XCTAssertEqual(digest.finalizeAndWipe(), SHA256Digest.hash(bytes))
        XCTAssertEqual(copy.finalize(), SHA256Digest.hash(bytes))
        digest.update(bytes)
        digest.wipe()
        XCTAssertEqual(digest.finalize(), SHA256Digest.hash([]))
    }

    func testLengthsAroundBlockAndChunkBoundaries() {
        for (count, digest) in Self.patternDigests {
            let bytes = pattern(count)
            XCTAssertEqual(SHA256Digest.hexadecimal(SHA256Digest.hash(bytes)), digest, "\(count) bytes")
            XCTAssertEqual(SHA256Digest.hexadecimal(SHA256Digest.hash(Data(bytes))), digest, "\(count) bytes of data")
        }
    }

    func testDataSliceKeepsItsOwnIndices() {
        let bytes = pattern(1000)
        let slice = (Data([1, 2, 3]) + Data(bytes)).dropFirst(3)
        XCTAssertEqual(SHA256Digest.hash(slice), SHA256Digest.hash(bytes))
    }

    func testUpdatesInUnevenPiecesMatchOneUpdate() {
        let bytes = pattern(1000)
        for step in [1, 3, 63, 64, 65, 200] {
            var digest = SHA256Digest()
            for start in stride(from: 0, to: bytes.count, by: step) {
                digest.update(Array(bytes[start..<min(start + step, bytes.count)]))
            }
            XCTAssertEqual(digest.finalize(), SHA256Digest.hash(bytes), "step \(step)")
        }
    }

    func testFinalizeLeavesTheDigestReadyForMoreInput() {
        var digest = SHA256Digest()
        digest.update(Array("ab".utf8))
        let prefix = digest.finalize()
        XCTAssertEqual(prefix, digest.finalize())
        digest.update(Array("c".utf8))
        XCTAssertEqual(digest.finalize(), SHA256Digest.hash(Array("abc".utf8)))
    }
    func testRoundScheduleAcrossManyBlocksAndUpdates() {
        let vectors: [(Int, String)] = [
            (191, "2a30958d124d569d0a4832c608c772181557edbae684ff368be6592d3bf500c7"),
            (192, "6e3a9b4ecba7af3a46e4f5c90fe02c99b5715144444b38049a42ac8313b30346"),
            (193, "87746ac61c76c535aff44356de173c446cae1a259ea678f42af728c00b9aa287"),
            (255, "c9241bc45a34a7e4028b10346f6edc6336c11c4e2484dff4e4cff74a003b6da1"),
            (256, "c8c6e02d597fa6c407a5fec30c981c7bbad08972240eea89841b8f37e2fbf32c"),
            (257, "442d170f22f13ae4fc17edbd88c498df9072b962790944f588ffaeee2a9ec0eb"),
            (511, "e6c560d6b5faa8f8f15f1413de4a04cb59176d345f3038323f7f37e6a5ae7b69"),
            (512, "ac2d778f0a74ac00d4781913df18cfdd01a8a266e5db8c34322229f1968533f0"),
            (513, "bbe1bf6268cfc30523dc33cc53d8b0fdd691747edf95c2c0ca6f191fdded704a"),
            (1023, "088dffd828fc6ba469156f35fa7d1243acb23b944afb1dd8270e9264d7a6bc22"),
            (1024, "8d7e566766f6bd1bb4cac87cadfde681197f9243f4d2692a0fd12674092212a7"),
            (1025, "15b5bbecf752ad00e85ff42843b5dce9df388bc38ab97cf06e528727f5937413"),
            (4095, "e22f185103f5d75f22898e979206334d51aa47b9a01b6d835df0ec9000aac2e5"),
            (4096, "d41d438c379110c7f7b2c561b1f04f26c1b4549110791f8e022f48974280c13e"),
            (4097, "bb37fb3430fb3bc003f70512ee0189aec84b029b221885c8f16280d1b935483e"),
        ]
        for (count, expected) in vectors {
            let bytes = pattern(count)
            var digest = SHA256Digest()
            for start in stride(from: 0, to: count, by: 57) {
                let end = min(start + 57, count)
                if start % 2 == 0 {
                    digest.update(Array(bytes[start..<end]))
                } else {
                    digest.update((Data([0xa5]) + Data(bytes[start..<end])).dropFirst())
                }
                var copy = digest
                XCTAssertEqual(copy.finalizeAndWipe(), digest.finalize())
            }
            XCTAssertEqual(SHA256Digest.hexadecimal(digest.finalize()), expected)
            XCTAssertEqual(SHA256Digest.hexadecimal(digest.finalizeAndWipe()), expected)
            XCTAssertEqual(digest.finalize(), SHA256Digest.hash([]))
        }
    }

}
