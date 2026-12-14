import Foundation
import Compression

/// 最小 ZIP 读取器：解析中央目录，支持 Stored 与 Deflate（Compression 框架的原始 deflate）。
/// 仅用于 IPA 解包，不做加密/Zip64 大文件等边缘处理（IPA 场景足够，异常时抛错）。
enum ZipReaderError: Error, LocalizedError {
    case notAZip
    case unsupportedMethod(UInt16)
    case inflateFailed(String)
    case unsafePath(String)

    var errorDescription: String? {
        switch self {
        case .notAZip: return "不是有效的 ZIP/IPA 文件"
        case .unsupportedMethod(let m): return "不支持的压缩方式（\(m)）"
        case .inflateFailed(let n): return "解压失败：\(n)"
        case .unsafePath(let p): return "不安全的路径：\(p)"
        }
    }
}

struct ZipEntry {
    var path: String
    var method: UInt16
    var compressedSize: Int
    var uncompressedSize: Int
    var localHeaderOffset: Int
    var isDirectory: Bool { path.hasSuffix("/") }
}

struct ZipArchive {
    let data: Data
    let entries: [ZipEntry]

    init(data: Data) throws {
        self.data = data
        self.entries = try Self.parseCentralDirectory(data)
    }

    private static func parseCentralDirectory(_ data: Data) throws -> [ZipEntry] {
        // 找 EOCD（签名 0x06054b50），从尾部向前扫（注释最长 64KB）
        let eocdSig: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        guard data.count >= 22 else { throw ZipReaderError.notAZip }
        var eocdOffset: Int? = nil
        let scanStart = max(0, data.count - 22 - 65536)
        var i = data.count - 22
        while i >= scanStart {
            if Array(data[i..<(i + 4)]) == eocdSig { eocdOffset = i; break }
            i -= 1
        }
        guard let eocd = eocdOffset else { throw ZipReaderError.notAZip }
        let totalEntries = Int(readUInt16(data, eocd + 10))
        var offset = Int(readUInt32(data, eocd + 16))
        var result: [ZipEntry] = []
        for _ in 0..<totalEntries {
            guard offset + 46 <= data.count, readUInt32(data, offset) == 0x02014b50 else { break }
            let method = readUInt16(data, offset + 10)
            let compSize = Int(readUInt32(data, offset + 20))
            let uncompSize = Int(readUInt32(data, offset + 24))
            let nameLen = Int(readUInt16(data, offset + 28))
            let extraLen = Int(readUInt16(data, offset + 30))
            let commentLen = Int(readUInt16(data, offset + 32))
            let localOffset = Int(readUInt32(data, offset + 42))
            let nameStart = offset + 46
            let nameData = data[nameStart..<(nameStart + nameLen)]
            let name = String(decoding: nameData, as: UTF8.self)
            result.append(ZipEntry(path: name, method: method, compressedSize: compSize,
                                   uncompressedSize: uncompSize, localHeaderOffset: localOffset))
            offset = nameStart + nameLen + extraLen + commentLen
        }
        return result
    }

    func data(for entry: ZipEntry) throws -> Data {
        let off = entry.localHeaderOffset
        guard off + 30 <= data.count, Self.readUInt32(data, off) == 0x04034b50 else {
            throw ZipReaderError.notAZip
        }
        let nameLen = Int(Self.readUInt16(data, off + 26))
        let extraLen = Int(Self.readUInt16(data, off + 28))
        let dataStart = off + 30 + nameLen + extraLen
        let compData = data[dataStart..<(dataStart + entry.compressedSize)]
        switch entry.method {
        case 0:
            return Data(compData)
        case 8:
            return try Self.inflate(Data(compData), expectedSize: entry.uncompressedSize, name: entry.path)
        default:
            throw ZipReaderError.unsupportedMethod(entry.method)
        }
    }

    private static func inflate(_ input: Data, expectedSize: Int, name: String) throws -> Data {
        if expectedSize == 0 { return Data() }
        var output = Data(count: expectedSize)
        let written: Int = output.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_decode_buffer(
                    dst.baseAddress!.assumingMemoryBound(to: UInt8.self), expectedSize,
                    src.baseAddress!.assumingMemoryBound(to: UInt8.self), input.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { throw ZipReaderError.inflateFailed(name) }
        return output
    }

    /// 把条目解包到目标目录，做路径穿越防护。
    func extract(entry: ZipEntry, to destinationRoot: URL) throws {
        let dest = destinationRoot.appendingPathComponent(entry.path).standardizedFileURL
        guard dest.path.hasPrefix(destinationRoot.standardizedFileURL.path) else {
            throw ZipReaderError.unsafePath(entry.path)
        }
        if entry.isDirectory {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            return
        }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data(for: entry).write(to: dest, options: .atomic)
    }

    private static func readUInt16(_ d: Data, _ off: Int) -> UInt16 {
        UInt16(d[off]) | (UInt16(d[off + 1]) << 8)
    }
    private static func readUInt32(_ d: Data, _ off: Int) -> UInt32 {
        UInt32(d[off]) | (UInt32(d[off + 1]) << 8) | (UInt32(d[off + 2]) << 16) | (UInt32(d[off + 3]) << 24)
    }
}
