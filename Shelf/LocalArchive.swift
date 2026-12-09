import Foundation
import ShelfCore
import zlib

enum LocalArchive {
    /// Unpacks a downloaded CBZ/ZIP chapter into image files, sorted for reading.
    static func extractImagePages(from archiveURL: URL, into directory: URL) throws -> [URL] {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let data = try Data(contentsOf: archiveURL)
        let entries = try ZipReader.entries(in: data)
        let imageEntries = entries.filter { entry in
            let name = entry.name.lowercased()
            guard !name.contains("__macosx"), !name.hasPrefix(".") else { return false }
            return name.hasSuffix(".jpg") || name.hasSuffix(".jpeg") || name.hasSuffix(".png")
                || name.hasSuffix(".webp") || name.hasSuffix(".gif")
        }.sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        guard !imageEntries.isEmpty else {
            throw KavitaError.transport("This download has no images Shelf can open offline.")
        }

        var urls: [URL] = []
        for (index, entry) in imageEntries.enumerated() {
            let ext = (entry.name as NSString).pathExtension
            let fileURL = directory.appendingPathComponent(String(format: "%05d.%@", index, ext.isEmpty ? "jpg" : ext))
            try entry.data.write(to: fileURL, options: .atomic)
            urls.append(fileURL)
        }
        return urls
    }
}

/// Minimal ZIP reader using the central directory (handles data descriptors).
enum ZipReader {
    struct Entry {
        var name: String
        var data: Data
    }

    static func entries(in data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        guard let eocd = findEOCD(in: bytes) else {
            throw KavitaError.transport("Shelf couldn’t read this zip download.")
        }
        var offset = Int(u32(bytes, eocd + 16))
        let count = Int(u16(bytes, eocd + 10))
        var entries: [Entry] = []
        for _ in 0..<count {
            guard offset + 46 <= bytes.count,
                  bytes[offset] == 0x50, bytes[offset + 1] == 0x4b,
                  bytes[offset + 2] == 0x01, bytes[offset + 3] == 0x02
            else { break }
            let method = u16(bytes, offset + 10)
            let compSize = Int(u32(bytes, offset + 20))
            let nameLen = Int(u16(bytes, offset + 28))
            let extraLen = Int(u16(bytes, offset + 30))
            let commentLen = Int(u16(bytes, offset + 32))
            let localHeader = Int(u32(bytes, offset + 42))
            let nameStart = offset + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= bytes.count else { break }
            let nameData = Data(bytes[nameStart..<nameEnd])
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? "entry"
            if !name.hasSuffix("/"),
               localHeader + 30 <= bytes.count,
               bytes[localHeader] == 0x50, bytes[localHeader + 1] == 0x4b,
               bytes[localHeader + 2] == 0x03, bytes[localHeader + 3] == 0x04 {
                let localNameLen = Int(u16(bytes, localHeader + 26))
                let localExtraLen = Int(u16(bytes, localHeader + 28))
                let dataStart = localHeader + 30 + localNameLen + localExtraLen
                let dataEnd = dataStart + compSize
                if dataEnd <= bytes.count {
                    let payload = Data(bytes[dataStart..<dataEnd])
                    let fileData: Data
                    if method == 0 {
                        fileData = payload
                    } else if method == 8 {
                        fileData = try inflateRaw(payload)
                    } else {
                        offset = nameEnd + extraLen + commentLen
                        continue
                    }
                    entries.append(Entry(name: name, data: fileData))
                }
            }
            offset = nameEnd + extraLen + commentLen
        }
        if entries.isEmpty {
            throw KavitaError.transport("Shelf couldn’t read this zip download.")
        }
        return entries
    }

    private static func findEOCD(in bytes: [UInt8]) -> Int? {
        // EOCD is at least 22 bytes; comment may extend it. Search backward.
        guard bytes.count >= 22 else { return nil }
        let start = max(0, bytes.count - 22 - 0xFFFF)
        var index = bytes.count - 22
        while index >= start {
            if bytes[index] == 0x50, bytes[index + 1] == 0x4b,
               bytes[index + 2] == 0x05, bytes[index + 3] == 0x06 {
                return index
            }
            index -= 1
        }
        return nil
    }

    private static func u16(_ bytes: [UInt8], _ index: Int) -> UInt16 {
        UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
    }

    private static func u32(_ bytes: [UInt8], _ index: Int) -> UInt32 {
        UInt32(bytes[index])
            | (UInt32(bytes[index + 1]) << 8)
            | (UInt32(bytes[index + 2]) << 16)
            | (UInt32(bytes[index + 3]) << 24)
    }

    private static func inflateRaw(_ data: Data) throws -> Data {
        if data.isEmpty { return Data() }
        var stream = z_stream()
        var status = data.withUnsafeBytes { buffer -> Int32 in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: buffer.bindMemory(to: Bytef.self).baseAddress!)
            stream.avail_in = uInt(buffer.count)
            return inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        }
        guard status == Z_OK else {
            throw KavitaError.transport("Shelf couldn’t decompress this download.")
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        var destination = [UInt8](repeating: 0, count: 64 * 1024)
        repeat {
            status = destination.withUnsafeMutableBytes { buffer -> Int32 in
                stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress!
                stream.avail_out = uInt(buffer.count)
                return inflate(&stream, Z_NO_FLUSH)
            }
            let produced = destination.count - Int(stream.avail_out)
            if produced > 0 {
                output.append(destination, count: produced)
            }
        } while status == Z_OK
        guard status == Z_STREAM_END else {
            throw KavitaError.transport("Shelf couldn’t decompress this download.")
        }
        return output
    }
}
