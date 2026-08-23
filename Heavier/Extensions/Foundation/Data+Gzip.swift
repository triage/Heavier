//
//  Data+Gzip.swift
//  Heavier
//
//  Created by Claude on 2026-08-22.
//

import Foundation

extension Data {

    private enum Gzip {
        /// Gzip magic number, then the compression method (8 = deflate).
        static let header: [UInt8] = [
            0x1f, 0x8b,             // magic
            0x08,                   // deflate
            0x00,                   // flags: no name, no comment, no extra
            0x00, 0x00, 0x00, 0x00, // mtime: unset, so the output is deterministic
            0x00,                   // extra flags
            0xff                    // OS: unknown
        ]
        /// The trailer's ISIZE field is the uncompressed length modulo 2^32.
        static let sizeModulus: UInt64 = 1 << 32
        /// Reversed CRC-32 polynomial, as gzip specifies.
        static let crcPolynomial: UInt32 = 0xedb88320
        /// Deflate stream for no input: one final, empty, fixed-Huffman block.
        /// `NSData.compressed` throws on empty input rather than producing this.
        static let emptyDeflateStream = Data([0x03, 0x00])
    }

    /// This data in a gzip container, or `nil` if it cannot be compressed.
    ///
    /// `NSData.compressed(using: .zlib)` produces a *raw* deflate stream despite
    /// the name — no zlib header, no gzip header, no checksum. Python's
    /// `gzip.decompress`, which is what the analysis endpoint calls, rejects it.
    /// So the deflate payload is wrapped by hand: gzip is that stream between a
    /// fixed 10-byte header and a CRC32 + length trailer.
    func gzipped() -> Data? {
        let deflated: Data
        if isEmpty {
            deflated = Gzip.emptyDeflateStream
        } else if let compressed = try? (self as NSData).compressed(using: .zlib) as Data {
            deflated = compressed
        } else {
            return nil
        }

        var gzipped = Data(Gzip.header)
        gzipped.append(deflated)
        gzipped.append(littleEndianBytes(crc32()))
        gzipped.append(littleEndianBytes(UInt32(UInt64(count) % Gzip.sizeModulus)))
        return gzipped
    }

    /// CRC-32 as gzip defines it: reflected input and output, initial and final
    /// inversion. Computed directly rather than pulled from zlib, which iOS
    /// exposes no public interface to.
    func crc32() -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in self {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (Gzip.crcPolynomial & (0 &- (crc & 1)))
            }
        }
        return crc ^ 0xffffffff
    }

    private func littleEndianBytes(_ value: UInt32) -> Data {
        // Qualified: inside a `Data` extension the bare name resolves to
        // `Data.withUnsafeBytes`, which reads this data rather than the value.
        Swift.withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
}
