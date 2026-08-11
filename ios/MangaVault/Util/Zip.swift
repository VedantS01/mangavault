import Compression
import Foundation

/// Minimal streaming ZIP reader (STORED + DEFLATE) over a FileHandle, so a
/// multi-GB pack is never loaded whole into memory. Matches the packs made by
/// `mangavault pack` (ZIP_STORED images + small deflated JSON).
struct ZipArchive {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    let url: URL
    private let handle: FileHandle
    let entries: [Entry]

    init(url: URL) throws {
        self.url = url
        self.handle = try FileHandle(forReadingFrom: url)
        self.entries = try ZipArchive.readCentralDirectory(handle)
    }

    func data(for entry: Entry) throws -> Data {
        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let header = try handle.read(upToCount: 30), header.count == 30 else {
            throw ZipError.truncated
        }
        let nameLen = header.u16(26)
        let extraLen = header.u16(28)
        let dataStart = entry.localHeaderOffset + 30 + UInt64(nameLen) + UInt64(extraLen)
        try handle.seek(toOffset: dataStart)
        guard let raw = try handle.read(upToCount: Int(entry.compressedSize)) else {
            throw ZipError.truncated
        }
        switch entry.method {
        case 0: return raw
        case 8: return try ZipArchive.inflate(raw, expected: Int(entry.uncompressedSize))
        default: throw ZipError.unsupportedMethod(entry.method)
        }
    }

    // MARK: parsing

    private static func readCentralDirectory(_ handle: FileHandle) throws -> [Entry] {
        let size = try handle.seekToEnd()
        let tailLen = Int(min(size, 65_557))
        try handle.seek(toOffset: size - UInt64(tailLen))
        guard let tail = try handle.read(upToCount: tailLen) else { throw ZipError.truncated }
        // find End Of Central Directory (0x06054b50)
        var eocd = -1
        var i = tail.count - 22
        while i >= 0 {
            if tail.u32(i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let count = Int(tail.u16(eocd + 10))
        let cdSize = Int(tail.u32(eocd + 12))
        let cdOffset = UInt64(tail.u32(eocd + 16))
        if cdOffset == 0xFFFF_FFFF { throw ZipError.zip64Unsupported }

        try handle.seek(toOffset: cdOffset)
        guard let cd = try handle.read(upToCount: cdSize) else { throw ZipError.truncated }
        var entries: [Entry] = []
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= cd.count, cd.u32(p) == 0x0201_4b50 else { break }
            let method = cd.u16(p + 10)
            let compSize = UInt64(cd.u32(p + 20))
            let uncompSize = UInt64(cd.u32(p + 24))
            let nameLen = Int(cd.u16(p + 28))
            let extraLen = Int(cd.u16(p + 30))
            let commentLen = Int(cd.u16(p + 32))
            let lho = UInt64(cd.u32(p + 42))
            let name = String(decoding: cd.slice(p + 46, nameLen), as: UTF8.self)
            if !name.hasSuffix("/") {
                entries.append(Entry(name: name, method: method, compressedSize: compSize,
                                     uncompressedSize: uncompSize, localHeaderOffset: lho))
            }
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    private static func inflate(_ data: Data, expected: Int) throws -> Data {
        let cap = max(expected, data.count * 4 + 1024)
        var out = Data(count: cap)
        let written = out.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src in
                compression_decode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!, cap,
                    src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw ZipError.inflateFailed }
        out.removeSubrange(written..<out.count)
        return out
    }
}

enum ZipError: LocalizedError {
    case notAZip, truncated, zip64Unsupported, inflateFailed
    case unsupportedMethod(UInt16)

    var errorDescription: String? {
        switch self {
        case .notAZip: return "not a zip file"
        case .truncated: return "zip is truncated"
        case .zip64Unsupported: return "zip64 packs aren't supported — split with --chapters"
        case .inflateFailed: return "failed to decompress an entry"
        case .unsupportedMethod(let m): return "unsupported zip method \(m)"
        }
    }
}

private extension Data {
    func u16(_ o: Int) -> UInt16 {
        UInt16(self[startIndex + o]) | (UInt16(self[startIndex + o + 1]) << 8)
    }
    func u32(_ o: Int) -> UInt32 {
        UInt32(self[startIndex + o]) | (UInt32(self[startIndex + o + 1]) << 8)
            | (UInt32(self[startIndex + o + 2]) << 16) | (UInt32(self[startIndex + o + 3]) << 24)
    }
    func slice(_ o: Int, _ len: Int) -> Data {
        subdata(in: (startIndex + o)..<(startIndex + o + len))
    }
}
