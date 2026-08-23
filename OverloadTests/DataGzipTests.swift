//
//  DataGzipTests.swift
//  HeavierTests
//
//  Created by Claude on 2026-08-22.
//

import Testing
@testable import Heavier
import Foundation

struct DataGzipTests {

    @Test func crc32MatchesTheStandardCheckValue() async throws {
        // The check value every CRC-32 implementation is measured against.
        let data = Data("123456789".utf8)

        #expect(data.crc32() == 0xcbf4_3926)
    }

    @Test func crc32OfNothingIsZero() async throws {
        #expect(Data().crc32() == 0)
    }

    @Test func gzippedOutputStartsWithTheGzipMagicNumber() async throws {
        let gzipped = try #require(Data("hello".utf8).gzipped())

        // Magic number, then 0x08 for deflate. Without these, Python's
        // `gzip.decompress` rejects the payload outright.
        #expect(Array(gzipped.prefix(3)) == [0x1f, 0x8b, 0x08])
    }

    @Test func gzippedOutputEndsWithTheChecksumAndLength() async throws {
        let original = Data("The quick brown fox jumps over the lazy dog".utf8)
        let gzipped = try #require(original.gzipped())

        let trailer = gzipped.suffix(8)
        let crc = trailer.prefix(4).reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let size = trailer.suffix(4).reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }

        #expect(crc == original.crc32())
        #expect(size == UInt32(original.count))
    }

    @Test func theBodyIsTheDeflateStreamOfTheInput() async throws {
        let original = Data(repeating: 0x41, count: 4_096)
        let gzipped = try #require(original.gzipped())

        // Strip the 10-byte header and the 8-byte trailer; what's left is the
        // raw deflate stream that `NSData.compressed(using: .zlib)` produced.
        let body = gzipped.dropFirst(10).dropLast(8)
        let inflated = try (Data(body) as NSData).decompressed(using: .zlib) as Data

        #expect(inflated == original)
    }

    @Test func compressionActuallyShrinksRepetitiveData() async throws {
        let original = Data(String(repeating: "squat 5x5 @ 225\n", count: 1_000).utf8)
        let gzipped = try #require(original.gzipped())

        #expect(gzipped.count < original.count / 10)
    }

    @Test func emptyDataStillProducesAValidContainer() async throws {
        let gzipped = try #require(Data().gzipped())

        #expect(Array(gzipped.prefix(3)) == [0x1f, 0x8b, 0x08])
        #expect(gzipped.suffix(4) == Data([0, 0, 0, 0]))
    }
}
