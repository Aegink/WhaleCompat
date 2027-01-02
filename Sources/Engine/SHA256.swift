import Foundation

/// 纯 Swift SHA-256 实现。
///
/// 不依赖 CryptoKit / CommonCrypto，保证 Linux Swift 6.0.3 与 Xcode Swift 5/6 均可编译。
public enum PureSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
        0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
        0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
        0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
        0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    private static let initialH: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    ]

    public static func digest(data: Data) -> Data {
        let stream = SHA256Stream()
        stream.update(data)
        return stream.finalize()
    }

    public static func hex(data: Data) -> String {
        let alphabet: [UInt8] = Array("0123456789abcdef".utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count * 2)
        for byte in data {
            bytes.append(alphabet[Int(byte >> 4)])
            bytes.append(alphabet[Int(byte & 0x0f)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func hex(string: String) -> String {
        hex(data: digest(data: Data(string.utf8)))
    }

    public static func hexOfFile(at path: String, chunkSize: Int = 1_048_576) throws -> String {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }

        let hasher = SHA256Stream()
        let step = max(64, chunkSize)
        while true {
            let chunk = try handle.read(upToCount: step) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(chunk)
        }
        return hex(data: hasher.finalize())
    }

    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }

    /// 压缩一个 64 字节块。通过 `start` 偏移读取 `block` 原始字节，
    /// 不依赖 Data 切片的起始下标（Darwin 上 `Data` 子切片 `startIndex`
    /// 在分块消费后可非 0，直接用 `block[0]` 会在第 2 个块触发越界 EXC_BREAKPOINT）。
    private static func compress(h: inout [UInt32], block: UnsafeRawBufferPointer, start: Int, w: inout [UInt32]) {
        for i in 0..<16 {
            let base = start + i * 4
            w[i] = (UInt32(block[base]) << 24) |
                   (UInt32(block[base + 1]) << 16) |
                   (UInt32(block[base + 2]) << 8) |
                   UInt32(block[base + 3])
        }
        for i in 16..<64 {
            let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }

        var a = h[0], b = h[1], c = h[2], d = h[3]
        var e = h[4], f = h[5], g = h[6], hh = h[7]

        for i in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ ((~e) & g)
            let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = s0 &+ maj

            hh = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = b
            b = a
            a = t1 &+ t2
        }

        h[0] = h[0] &+ a
        h[1] = h[1] &+ b
        h[2] = h[2] &+ c
        h[3] = h[3] &+ d
        h[4] = h[4] &+ e
        h[5] = h[5] &+ f
        h[6] = h[6] &+ g
        h[7] = h[7] &+ hh
    }

    private static func encodeDigest(_ h: [UInt32]) -> Data {
        var result = Data(capacity: 32)
        for value in h {
            var be = value.bigEndian
            withUnsafeBytes(of: &be) { result.append(contentsOf: $0) }
        }
        return result
    }

    /// 分块流式 SHA-256。内部维护字节数组缓冲，每次 update 最多整体压缩一次，
    /// 总复杂度 O(n)，避免逐块 removeFirst(64) 的 O(n²) 拷贝与 Darwin 切片下标越界。
    public final class SHA256Stream {
        private var h: [UInt32] = PureSHA256.initialH
        private var pending: [UInt8] = []
        private var totalLength: UInt64 = 0

        public init() {
            pending.reserveCapacity(128)
        }

        public func update(_ data: Data) {
            guard !data.isEmpty else { return }
            totalLength &+= UInt64(data.count)
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                pending.append(contentsOf: raw.bindMemory(to: UInt8.self))
            }
            var processed = 0
            pending.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var w = [UInt32](repeating: 0, count: 64)
                while processed + 64 <= raw.count {
                    PureSHA256.compress(h: &h, block: raw, start: processed, w: &w)
                    processed += 64
                }
            }
            if processed > 0 {
                pending.removeFirst(processed)
            }
        }

        public func finalize() -> Data {
            let bitLength = totalLength &* 8
            var tail = pending
            tail.append(0x80)
            while tail.count % 64 != 56 { tail.append(0) }
            var lengthBE = bitLength.bigEndian
            withUnsafeBytes(of: &lengthBE) { tail.append(contentsOf: $0) }

            var localH = h
            tail.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var w = [UInt32](repeating: 0, count: 64)
                var offset = 0
                while offset + 64 <= raw.count {
                    PureSHA256.compress(h: &localH, block: raw, start: offset, w: &w)
                    offset += 64
                }
            }
            return PureSHA256.encodeDigest(localH)
        }
    }
}
