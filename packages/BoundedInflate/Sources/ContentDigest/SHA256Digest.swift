import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif

public struct SHA256Digest {
    public static let byteCount = 32

    private static let blockBytes = 64
    private static let initialState: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    private static let roundConstants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    #if canImport(CommonCrypto)
    private var context: CC_SHA256_CTX = { var context = CC_SHA256_CTX(); CC_SHA256_Init(&context); return context }()
    #endif
    private var state = SHA256Digest.initialState
    #if canImport(CommonCrypto)
    private var schedule = [UInt32](repeating: 0, count: 64)
    #endif
    private var pending: [UInt8] = []
    private var length: UInt64 = 0

    public init() {}

    public static func hash(_ bytes: [UInt8]) -> [UInt8] {
        var digest = SHA256Digest()
        digest.update(bytes)
        return digest.finalize()
    }

    public static func hash(_ data: Data) -> [UInt8] {
        var digest = SHA256Digest()
        digest.update(data)
        return digest.finalize()
    }

    public static func hexadecimal(_ digest: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: digest.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }

    public mutating func update(_ bytes: [UInt8]) {
        #if canImport(CommonCrypto)
        if bytes.count <= Int(UInt32.max) { _ = CC_SHA256_Update(&context, bytes, CC_LONG(bytes.count)); return }
        stride(from: 0, to: bytes.count, by: Int(UInt32.max)).forEach { start in
            let end = start > bytes.count - Int(UInt32.max) ? bytes.count : start + Int(UInt32.max), chunk = Array(bytes[start..<end])
            _ = CC_SHA256_Update(&context, chunk, CC_LONG(chunk.count))
        }
        #else
        length &+= UInt64(bytes.count)
        var offset = 0
        if !pending.isEmpty {
            offset = min(Self.blockBytes - pending.count, bytes.count)
            pending.append(contentsOf: bytes[..<offset])
            guard pending.count == Self.blockBytes else { return }
            compress(pending, from: 0, blocks: 1)
            pending.removeAll(keepingCapacity: true)
        }
        let blocks = (bytes.count - offset) / Self.blockBytes
        compress(bytes, from: offset, blocks: blocks)
        pending.append(contentsOf: bytes[(offset + blocks * Self.blockBytes)...])
        #endif
    }

    public mutating func update(_ data: Data) {
        let chunkBytes = 1 << 16
        var start = data.startIndex
        while start < data.endIndex {
            let end = data.index(start, offsetBy: chunkBytes, limitedBy: data.endIndex) ?? data.endIndex
            update([UInt8](data[start..<end]))
            start = end
        }
    }

    public func finalize() -> [UInt8] {
        var last = self
        return last.finish()
    }

    public mutating func finalizeAndWipe() -> [UInt8] {
        defer { wipe() }
        return finish()
    }

    public mutating func wipe() {
        #if canImport(CommonCrypto)
        _ = memset_s(&context, MemoryLayout<CC_SHA256_CTX>.size, 0, MemoryLayout<CC_SHA256_CTX>.size)
        #else
        Self.clear(&state)
        Self.clear(&pending)
        #endif
        self = SHA256Digest()
    }

    #if !canImport(CommonCrypto)
    @inline(never)
    private static func clear<Value: FixedWidthInteger>(_ values: inout [Value]) {
        for index in values.indices { values[index] = 0 }
    }
    #endif

    private mutating func finish() -> [UInt8] {
        #if canImport(CommonCrypto)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &context)
        return digest
        #else
        let bitLength = length &* 8
        var padding: [UInt8] = [0x80]
        let filled = (pending.count + 1 + 8) % Self.blockBytes
        padding.append(contentsOf: repeatElement(0, count: (Self.blockBytes - filled) % Self.blockBytes))
        for shift in stride(from: UInt64(56), through: 0, by: -8) {
            padding.append(UInt8(truncatingIfNeeded: bitLength >> shift))
        }
        update(padding)
        return state.flatMap { [UInt8(truncatingIfNeeded: $0 >> 24), UInt8(truncatingIfNeeded: $0 >> 16), UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)] }
        #endif
    }

    private static func rotateRight(_ value: UInt32, _ count: UInt32) -> UInt32 { value &>> count | value &<< (32 &- count) }

    #if !canImport(CommonCrypto)
    @inline(__always)
    private static func expand(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 {
        let first = rotateRight(b, 7) ^ rotateRight(b, 18) ^ b >> 3
        let second = rotateRight(d, 17) ^ rotateRight(d, 19) ^ d >> 10
        return a &+ first &+ c &+ second
    }

    @inline(__always)
    private static func round(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: inout UInt32,
                              _ e: UInt32, _ f: UInt32, _ g: UInt32, _ h: inout UInt32, _ word: UInt32, _ k: UInt32) {
        let mixedE = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25)
        let choice = (e & f) ^ (~e & g)
        let first = h &+ mixedE &+ choice &+ k &+ word
        let mixedA = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22)
        let majority = (a & b) ^ (a & c) ^ (b & c)
        d &+= first
        h = first &+ mixedA &+ majority
    }

    @inline(__always)
    private static func word(_ bytes: [UInt8], _ pos: Int) -> UInt32 {
        UInt32(bytes[pos]) << 24 | UInt32(bytes[pos + 1]) << 16 |
            UInt32(bytes[pos + 2]) << 8 | UInt32(bytes[pos + 3])
    }

    private mutating func compress(_ bytes: [UInt8], from start: Int, blocks: Int) {
        let constants = Self.roundConstants
        for block in 0..<blocks {
            let offset = start + block * Self.blockBytes
            var w0 = Self.word(bytes, offset + 0)
            var w1 = Self.word(bytes, offset + 4)
            var w2 = Self.word(bytes, offset + 8)
            var w3 = Self.word(bytes, offset + 12)
            var w4 = Self.word(bytes, offset + 16)
            var w5 = Self.word(bytes, offset + 20)
            var w6 = Self.word(bytes, offset + 24)
            var w7 = Self.word(bytes, offset + 28)
            var w8 = Self.word(bytes, offset + 32)
            var w9 = Self.word(bytes, offset + 36)
            var w10 = Self.word(bytes, offset + 40)
            var w11 = Self.word(bytes, offset + 44)
            var w12 = Self.word(bytes, offset + 48)
            var w13 = Self.word(bytes, offset + 52)
            var w14 = Self.word(bytes, offset + 56)
            var w15 = Self.word(bytes, offset + 60)
            var a = state[0], b = state[1], c = state[2], d = state[3]
            var e = state[4], f = state[5], g = state[6], h = state[7]
            Self.round(a, b, c, &d, e, f, g, &h, w0, constants[0])
            Self.round(h, a, b, &c, d, e, f, &g, w1, constants[1])
            Self.round(g, h, a, &b, c, d, e, &f, w2, constants[2])
            Self.round(f, g, h, &a, b, c, d, &e, w3, constants[3])
            Self.round(e, f, g, &h, a, b, c, &d, w4, constants[4])
            Self.round(d, e, f, &g, h, a, b, &c, w5, constants[5])
            Self.round(c, d, e, &f, g, h, a, &b, w6, constants[6])
            Self.round(b, c, d, &e, f, g, h, &a, w7, constants[7])
            Self.round(a, b, c, &d, e, f, g, &h, w8, constants[8])
            Self.round(h, a, b, &c, d, e, f, &g, w9, constants[9])
            Self.round(g, h, a, &b, c, d, e, &f, w10, constants[10])
            Self.round(f, g, h, &a, b, c, d, &e, w11, constants[11])
            Self.round(e, f, g, &h, a, b, c, &d, w12, constants[12])
            Self.round(d, e, f, &g, h, a, b, &c, w13, constants[13])
            Self.round(c, d, e, &f, g, h, a, &b, w14, constants[14])
            Self.round(b, c, d, &e, f, g, h, &a, w15, constants[15])
            for base in stride(from: 16, to: 64, by: 16) {
                w0 = Self.expand(w0, w1, w9, w14)
                Self.round(a, b, c, &d, e, f, g, &h, w0, constants[base])
                w1 = Self.expand(w1, w2, w10, w15)
                Self.round(h, a, b, &c, d, e, f, &g, w1, constants[base + 1])
                w2 = Self.expand(w2, w3, w11, w0)
                Self.round(g, h, a, &b, c, d, e, &f, w2, constants[base + 2])
                w3 = Self.expand(w3, w4, w12, w1)
                Self.round(f, g, h, &a, b, c, d, &e, w3, constants[base + 3])
                w4 = Self.expand(w4, w5, w13, w2)
                Self.round(e, f, g, &h, a, b, c, &d, w4, constants[base + 4])
                w5 = Self.expand(w5, w6, w14, w3)
                Self.round(d, e, f, &g, h, a, b, &c, w5, constants[base + 5])
                w6 = Self.expand(w6, w7, w15, w4)
                Self.round(c, d, e, &f, g, h, a, &b, w6, constants[base + 6])
                w7 = Self.expand(w7, w8, w0, w5)
                Self.round(b, c, d, &e, f, g, h, &a, w7, constants[base + 7])
                w8 = Self.expand(w8, w9, w1, w6)
                Self.round(a, b, c, &d, e, f, g, &h, w8, constants[base + 8])
                w9 = Self.expand(w9, w10, w2, w7)
                Self.round(h, a, b, &c, d, e, f, &g, w9, constants[base + 9])
                w10 = Self.expand(w10, w11, w3, w8)
                Self.round(g, h, a, &b, c, d, e, &f, w10, constants[base + 10])
                w11 = Self.expand(w11, w12, w4, w9)
                Self.round(f, g, h, &a, b, c, d, &e, w11, constants[base + 11])
                w12 = Self.expand(w12, w13, w5, w10)
                Self.round(e, f, g, &h, a, b, c, &d, w12, constants[base + 12])
                w13 = Self.expand(w13, w14, w6, w11)
                Self.round(d, e, f, &g, h, a, b, &c, w13, constants[base + 13])
                w14 = Self.expand(w14, w15, w7, w12)
                Self.round(c, d, e, &f, g, h, a, &b, w14, constants[base + 14])
                w15 = Self.expand(w15, w0, w8, w13)
                Self.round(b, c, d, &e, f, g, h, &a, w15, constants[base + 15])
            }
            state[0] &+= a
            state[1] &+= b
            state[2] &+= c
            state[3] &+= d
            state[4] &+= e
            state[5] &+= f
            state[6] &+= g
            state[7] &+= h
        }
    }
    #endif
}
