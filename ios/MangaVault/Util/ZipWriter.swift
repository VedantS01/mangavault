import Foundation

/// Minimal STORED (no-compression) ZIP writer — manga pages are already
/// compressed images, so storing is both fastest and smallest. Produces a
/// standard .cbz that the app's ZipArchive reader (and any zip tool) reads.
enum ZipWriter {
    /// Build a zip from ordered (name, data) entries.
    static func build(_ entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        var offset: UInt32 = 0

        for (name, data) in entries {
            let nameBytes = Array(name.utf8)
            let crc = crc32(data)
            let size = UInt32(data.count)

            // local file header
            var local = Data()
            local.append(le32(0x0403_4b50))
            local.append(le16(20))            // version needed
            local.append(le16(0))             // flags
            local.append(le16(0))             // method = stored
            local.append(le16(0))             // mod time
            local.append(le16(0))             // mod date
            local.append(le32(crc))
            local.append(le32(size))          // compressed
            local.append(le32(size))          // uncompressed
            local.append(le16(UInt16(nameBytes.count)))
            local.append(le16(0))             // extra len
            local.append(contentsOf: nameBytes)
            let localHeaderLen = UInt32(local.count)
            out.append(local)
            out.append(data)

            // central directory record
            central.append(le32(0x0201_4b50))
            central.append(le16(20))          // version made by
            central.append(le16(20))          // version needed
            central.append(le16(0))           // flags
            central.append(le16(0))           // method
            central.append(le16(0))           // mod time
            central.append(le16(0))           // mod date
            central.append(le32(crc))
            central.append(le32(size))
            central.append(le32(size))
            central.append(le16(UInt16(nameBytes.count)))
            central.append(le16(0))           // extra
            central.append(le16(0))           // comment
            central.append(le16(0))           // disk number
            central.append(le16(0))           // internal attrs
            central.append(le32(0))           // external attrs
            central.append(le32(offset))      // local header offset
            central.append(contentsOf: nameBytes)

            offset += localHeaderLen + size
        }

        let centralOffset = offset
        let centralSize = UInt32(central.count)
        out.append(central)

        // end of central directory
        out.append(le32(0x0605_4b50))
        out.append(le16(0))                   // disk
        out.append(le16(0))                   // disk with CD
        out.append(le16(UInt16(entries.count)))
        out.append(le16(UInt16(entries.count)))
        out.append(le32(centralSize))
        out.append(le32(centralOffset))
        out.append(le16(0))                   // comment len
        return out
    }

    // MARK: byte helpers

    private static func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xff), UInt8(v >> 8)]) }
    private static func le32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8(v >> 24)])
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = crcTable[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
