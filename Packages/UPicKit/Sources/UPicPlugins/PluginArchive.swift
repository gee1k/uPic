import UPicLocalization
import Foundation
import CQuickJS

/// Bounded ZIP reader shared by macOS/iOS. Supports stored/deflate files; no
/// executables, symlinks, encryption, ZIP64, volumes or filesystem extraction.
enum PluginArchive {
    static func decode(_ data: Data) throws -> [String: Data] {
        guard data.count >= 22, data.count <= PackageValidation.maximumPackageBytes else { throw PluginFailure.unsupportedArchive }
        let bytes = Array(data)
        func u16(_ offset: Int) throws -> Int {
            guard offset >= 0, offset + 2 <= bytes.count else { throw PluginFailure.unsupportedArchive }
            return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
        }
        func u32(_ offset: Int) throws -> Int {
            guard offset >= 0, offset + 4 <= bytes.count else { throw PluginFailure.unsupportedArchive }
            return (0..<4).reduce(0) { $0 | Int(bytes[offset + $1]) << ($1 * 8) }
        }
        var end: Int?
        for offset in stride(from: bytes.count - 22, through: max(0, bytes.count - 65557), by: -1) {
            if try u32(offset) == 0x06054b50, try offset + 22 + u16(offset + 20) == bytes.count { end = offset; break }
        }
        guard let end, try u16(end + 4) == 0, try u16(end + 6) == 0,
              try u16(end + 8) == u16(end + 10) else { throw PluginFailure.unsupportedArchive }
        let count = try u16(end + 10)
        let centralSize = try u32(end + 12)
        let centralOffset = try u32(end + 16)
        guard count > 0, count <= PackageValidation.maximumFiles,
              centralOffset + centralSize == end else { throw PluginFailure.unsupportedArchive }
        var cursor = centralOffset
        var result: [String: Data] = [:]
        var seen = Set<String>()
        var ranges: [Range<Int>] = []
        var totalSize = 0
        for _ in 0..<count {
            guard try u32(cursor) == 0x02014b50, cursor + 46 <= end else { throw PluginFailure.unsupportedArchive }
            let flags = try u16(cursor + 8), method = try u16(cursor + 10)
            let crc = try u32(cursor + 16), compressed = try u32(cursor + 20), expanded = try u32(cursor + 24)
            let nameLength = try u16(cursor + 28), extraLength = try u16(cursor + 30), commentLength = try u16(cursor + 32)
            let attributes = try u32(cursor + 38), local = try u32(cursor + 42)
            let fileType = (attributes >> 16) & 0xf000
            guard flags & 1 == 0, flags & ~0x080e == 0, [0, 8].contains(method),
                  [0, 0x4000, 0x8000].contains(fileType), try u16(cursor + 34) == 0,
                  cursor + 46 + nameLength + extraLength + commentLength <= end,
                  nameLength > 0, nameLength <= 240,
                  expanded <= PackageValidation.maximumEntryBytes else { throw PluginFailure.unsupportedArchive }
            let nameBytes = Array(bytes[(cursor + 46)..<(cursor + 46 + nameLength)])
            guard let name = String(bytes: nameBytes, encoding: .utf8) else { throw PluginFailure.unsupportedArchive }
            let isDirectory = name.hasSuffix("/")
            let path = isDirectory ? String(name.dropLast()) : name
            try PackageValidation.path(path)
            let folded = path.precomposedStringWithCanonicalMapping.lowercased()
            guard seen.insert(folded).inserted else { throw PluginFailure.invalidPackage(L10n.tr("包内路径重复")) }
            guard try u32(local) == 0x04034b50, local + 30 <= centralOffset,
                  try u16(local + 6) == flags, try u16(local + 8) == method,
                  try u16(local + 26) == nameLength else { throw PluginFailure.unsupportedArchive }
            let bodyStart = try local + 30 + nameLength + u16(local + 28)
            let bodyEnd = bodyStart + compressed
            guard bodyEnd <= centralOffset, local + 30 + nameLength <= bodyStart,
                  Array(bytes[(local + 30)..<(local + 30 + nameLength)]) == nameBytes,
                  !ranges.contains(where: { $0.overlaps(local..<bodyEnd) }) else { throw PluginFailure.unsupportedArchive }
            ranges.append(local..<bodyEnd)
            if flags & 8 == 0 {
                guard try u32(local + 14) == crc, try u32(local + 18) == compressed, try u32(local + 22) == expanded else { throw PluginFailure.unsupportedArchive }
            }
            totalSize += expanded
            guard totalSize <= PackageValidation.maximumPackageBytes else { throw PluginFailure.resourceLimit }
            if isDirectory {
                guard expanded == 0, compressed == 0 else { throw PluginFailure.unsupportedArchive }
            } else {
                guard fileType != 0x4000 else { throw PluginFailure.unsupportedArchive }
                let input = Data(bytes[bodyStart..<bodyEnd])
                let output: Data
                if method == 0 {
                    guard compressed == expanded else { throw PluginFailure.unsupportedArchive }
                    output = input
                } else {
                    // Allocate one sentinel byte for valid empty deflate files.
                    var buffer = [UInt8](repeating: 0, count: max(1, expanded))
                    let valid = input.withUnsafeBytes { inputBytes in
                        buffer.withUnsafeMutableBytes { outputBytes in
                            upic_inflate_raw(inputBytes.bindMemory(to: UInt8.self).baseAddress, input.count,
                                             outputBytes.bindMemory(to: UInt8.self).baseAddress, expanded)
                        }
                    }
                    guard valid == 1 else { throw PluginFailure.unsupportedArchive }
                    output = Data(buffer.prefix(expanded))
                }
                let actualCRC = output.withUnsafeBytes { upic_crc32($0.bindMemory(to: UInt8.self).baseAddress, output.count) }
                guard actualCRC == UInt32(crc) else { throw PluginFailure.unsupportedArchive }
                result[path] = output
            }
            cursor += 46 + nameLength + extraLength + commentLength
        }
        guard cursor == end else { throw PluginFailure.unsupportedArchive }
        for path in result.keys {
            let components = path.split(separator: "/")
            for length in 1..<components.count {
                guard result[components.prefix(length).joined(separator: "/")] == nil else { throw PluginFailure.invalidPackage(L10n.tr("文件与目录冲突")) }
            }
        }
        return result
    }
}
