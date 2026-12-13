import Foundation
import Compression

struct ExtensionInfo : Identifiable {
    var id : String { bundleID }
    var name : String
    var bundleID : String
    var extensionPoint : String?
}

struct IPAInspection {
    var fileName : String
    var fileSize : Int64
    var appName : String
    var bundleID : String
    var version : String
    var build : String
    var minOS : String?
    var architectures : [String]
    var extensions : [ExtensionInfo]
    var teamName : String?
    var teamID : String?
    var profileName : String?
    var profileExpiry : Date?
    var provisionedDeviceCount : Int?
    var iconData : Data?
    var iconPixelSize : String?
    var iconNote : String?

    /// App ID 消耗：主 App 1 个 + 每个扩展 1 个。
    var appIDCost : Int { 1 + extensions.count }
}

enum InspectError : LocalizedError {
    case notAZip
    case noAppFound
    case badInfoPlist
    case unsupportedCompression(Int)
    case readFailed(String)
    case notAnAPK
    case badManifest

    var errorDescription : String? {
        switch self {
        case .notAZip : return "这个文件不是有效的 IPA（ZIP 结构损坏或不是 IPA）。"
        case .noAppFound : return "IPA 里没找到 Payload/*.app，无法体检。"
        case .badInfoPlist : return "应用的 Info.plist 解析失败。"
        case .unsupportedCompression(let method) : return "不支持的压缩方式（method \(method)），无法读取。"
        case .readFailed(let detail) : return "读取失败：\(detail)"
        case .notAnAPK : return "这个文件不是有效的 APK（ZIP 结构损坏，或缺少 AndroidManifest.xml）。"
        case .badManifest : return "AndroidManifest.xml 解析失败，文件可能已损坏或不是标准 APK。"
        }
    }
}

// MARK: - ZIP 读取（只读，支持 stored / deflate，含 ZIP64 基本支持）

struct ZipEntry {
    var name : String
    var method : Int
    var compressedSize : Int64
    var uncompressedSize : Int64
    var localOffset : Int64
}

final class ZipReader {
    private let handle : FileHandle
    private(set) var entries : [String : ZipEntry] = [:]

    init(url : URL) throws {
        handle = try FileHandle(forReadingFrom : url)
        try parseCentralDirectory()
    }

    deinit { try? handle.close() }

    private func readAt(offset : Int64, count : Int) throws -> Data {
        try handle.seek(toOffset : UInt64(offset))
        guard let data = try handle.read(upToCount : count), data.count == count else {
            throw InspectError.readFailed("文件截断")
        }
        return data
    }

    private func parseCentralDirectory() throws {
        let fileSize = Int64(try handle.seekToEnd())
        let tailCount = Int(min(fileSize, 65557 + 22))
        let tail = [UInt8](try readAt(offset : fileSize - Int64(tailCount), count : tailCount))

        // 找 EOCD（签名 0x06054b50，小端字节 50 4B 05 06）
        var eocdIndex : Int? = nil
        if tail.count >= 22 {
            var i = tail.count - 22
            while i >= 0 {
                if tail[i] == 0x50 && tail[i + 1] == 0x4B && tail[i + 2] == 0x05 && tail[i + 3] == 0x06 {
                    eocdIndex = i
                    break
                }
                i -= 1
            }
        }
        guard let eocd = eocdIndex else { throw InspectError.notAZip }

        func u16(_ b : [UInt8], _ o : Int) -> Int { Int(b[o]) | (Int(b[o + 1]) << 8) }
        func u32(_ b : [UInt8], _ o : Int) -> Int64 {
            Int64(b[o]) | (Int64(b[o + 1]) << 8) | (Int64(b[o + 2]) << 16) | (Int64(b[o + 3]) << 24)
        }
        func u64(_ b : [UInt8], _ o : Int) -> Int64 {
            var value : Int64 = 0
            for k in 0..<8 { value |= Int64(b[o + k]) << (8 * k) }
            return value
        }

        var cdOffset = u32(tail, eocd + 16)
        var cdSize = u32(tail, eocd + 12)
        var totalEntries = Int64(u16(tail, eocd + 10))

        // ZIP64：EOCD 字段被截断时，读 ZIP64 EOCD
        if cdOffset == 0xFFFFFFFF || cdSize == 0xFFFFFFFF || totalEntries == 0xFFFF {
            // ZIP64 EOCD 定位器在普通 EOCD 前 20 字节
            let locatorIndex = eocd - 20
            guard locatorIndex >= 0,
                  tail[locatorIndex] == 0x50, tail[locatorIndex + 1] == 0x4B,
                  tail[locatorIndex + 2] == 0x06, tail[locatorIndex + 3] == 0x07 else {
                throw InspectError.notAZip
            }
            let zip64Offset = u64(tail, locatorIndex + 8)
            let zip64 = [UInt8](try readAt(offset : zip64Offset, count : 56))
            guard zip64.count >= 56, zip64[0] == 0x50, zip64[1] == 0x4B, zip64[2] == 0x06, zip64[3] == 0x06 else {
                throw InspectError.notAZip
            }
            totalEntries = u64(zip64, 32)
            cdSize = u64(zip64, 40)
            cdOffset = u64(zip64, 48)
        }

        let cd = [UInt8](try readAt(offset : cdOffset, count : Int(cdSize)))
        var pos = 0
        var parsed : Int64 = 0
        while pos + 46 <= cd.count && parsed < totalEntries {
            guard cd[pos] == 0x50, cd[pos + 1] == 0x4B, cd[pos + 2] == 0x01, cd[pos + 3] == 0x02 else { break }
            let method = u16(cd, pos + 10)
            var compressed = u32(cd, pos + 20)
            var uncompressed = u32(cd, pos + 24)
            let nameLen = u16(cd, pos + 28)
            let extraLen = u16(cd, pos + 30)
            let commentLen = u16(cd, pos + 32)
            var localOffset = u32(cd, pos + 42)
            let nameStart = pos + 46
            guard nameStart + nameLen + extraLen + commentLen <= cd.count else { break }
            let nameBytes = Array(cd[nameStart..<(nameStart + nameLen)])
            let name = String(bytes : nameBytes, encoding : .utf8) ?? String(bytes : nameBytes, encoding : .isoLatin1) ?? ""

            // ZIP64 扩展字段（0x0001）：依次为未压缩大小、压缩大小、本地头偏移
            if uncompressed == 0xFFFFFFFF || compressed == 0xFFFFFFFF || localOffset == 0xFFFFFFFF {
                var extraPos = nameStart + nameLen
                let extraEnd = extraPos + extraLen
                while extraPos + 4 <= extraEnd {
                    let tag = u16(cd, extraPos)
                    let size = u16(cd, extraPos + 2)
                    if tag == 0x0001 {
                        var p = extraPos + 4
                        if uncompressed == 0xFFFFFFFF { uncompressed = u64(cd, p); p += 8 }
                        if compressed == 0xFFFFFFFF { compressed = u64(cd, p); p += 8 }
                        if localOffset == 0xFFFFFFFF { localOffset = u64(cd, p) }
                    }
                    extraPos += 4 + size
                }
            }

            entries[name] = ZipEntry(name : name, method : method, compressedSize : compressed, uncompressedSize : uncompressed, localOffset : localOffset)
            pos = nameStart + nameLen + extraLen + commentLen
            parsed += 1
        }
        if entries.isEmpty { throw InspectError.notAZip }
    }

    /// 读取并解压某个条目；limit 限制返回字节数（读可执行文件头时用）。
    func data(for entry : ZipEntry, limit : Int = Int.max) throws -> Data {
        let header = [UInt8](try readAt(offset : entry.localOffset, count : 30))
        guard header.count == 30, header[0] == 0x50, header[1] == 0x4B, header[2] == 0x03, header[3] == 0x04 else {
            throw InspectError.readFailed("本地文件头损坏：\(entry.name)")
        }
        let nameLen = Int(header[26]) | (Int(header[27]) << 8)
        let extraLen = Int(header[28]) | (Int(header[29]) << 8)
        let dataOffset = entry.localOffset + 30 + Int64(nameLen) + Int64(extraLen)
        let compressed = try readAt(offset : dataOffset, count : Int(entry.compressedSize))
        switch entry.method {
        case 0 :
            return limit == Int.max ? compressed : Data(compressed.prefix(limit))
        case 8 :
            return try Self.inflate(compressed, expectedSize : Int(entry.uncompressedSize), limit : limit)
        default :
            throw InspectError.unsupportedCompression(entry.method)
        }
    }

    /// 原始 DEFLATE 解压（Compression 框架的 ZLIB 即 raw deflate）。
    private static func inflate(_ compressed : Data, expectedSize : Int, limit : Int) throws -> Data {
        var stream = compression_stream(
            dst_ptr : UnsafeMutablePointer<UInt8>(bitPattern : 1)!,
            dst_size : 0,
            src_ptr : UnsafePointer<UInt8>(bitPattern : 1)!,
            src_size : 0,
            state : nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw InspectError.readFailed("解压初始化失败")
        }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        output.reserveCapacity(min(expectedSize, limit))
        let chunkSize = 64 * 1024
        var dstBuffer = [UInt8](repeating : 0, count : chunkSize)
        var status : compression_status = COMPRESSION_STATUS_OK
        var failed = false

        compressed.withUnsafeBytes { (raw : UnsafeRawBufferPointer) in
            guard let srcBase = raw.bindMemory(to : UInt8.self).baseAddress else {
                failed = true
                return
            }
            stream.src_ptr = srcBase
            stream.src_size = compressed.count
            while status == COMPRESSION_STATUS_OK {
                dstBuffer.withUnsafeMutableBufferPointer { buf in
                    guard let dstBase = buf.baseAddress else { return }
                    stream.dst_ptr = dstBase
                    stream.dst_size = chunkSize
                    status = compression_stream_process(&stream, Int32(bitPattern : COMPRESSION_STREAM_FINALIZE.rawValue))
                    let produced = chunkSize - stream.dst_size
                    if produced > 0 {
                        output.append(dstBase, count : produced)
                    }
                }
                if output.count >= limit { break }
                if status == COMPRESSION_STATUS_END { break }
                if stream.src_size == 0 { break }
            }
        }

        if failed || (output.isEmpty && expectedSize > 0 && status != COMPRESSION_STATUS_END) {
            // 兜底：NSData 解压
            if let fallback = try? (compressed as NSData).decompressed(using : .zlib) as Data {
                return limit == Int.max ? fallback : Data(fallback.prefix(limit))
            }
            throw InspectError.readFailed("解压失败")
        }
        return limit == Int.max ? output : Data(output.prefix(limit))
    }
}

// MARK: - IPA 体检

enum IPAInspector {
    static func inspect(url : URL) throws -> IPAInspection {
        let zip = try ZipReader(url : url)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath : url.path)[.size] as? Int64) ?? 0

        // 找 Payload/<App>.app/Info.plist
        let appInfoNames = zip.entries.keys.filter { name in
            let parts = name.split(separator : "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        }.sorted()
        guard let appInfoName = appInfoNames.first, let appInfoEntry = zip.entries[appInfoName] else {
            throw InspectError.noAppFound
        }
        let appDir = String(appInfoName.dropLast("Info.plist".count))

        let infoData = try zip.data(for : appInfoEntry)
        guard let info = (try? plistDict(infoData)) ?? nil else {
            throw InspectError.badInfoPlist
        }

        let appName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? String(appDir.dropFirst("Payload/".count).dropLast(".app/".count))
        let bundleID = info["CFBundleIdentifier"] as? String ?? "未知"
        let version = info["CFBundleShortVersionString"] as? String ?? "未知"
        let build = info["CFBundleVersion"] as? String ?? "未知"
        let minOS = info["MinimumOSVersion"] as? String
        let executableName = info["CFBundleExecutable"] as? String

        // 扩展：PlugIns/*.appex/Info.plist
        var extensions : [ExtensionInfo] = []
        let appexNames = zip.entries.keys.filter { name in
            let parts = name.split(separator : "/")
            return name.hasPrefix(appDir + "PlugIns/") && parts.count == 5 && parts[3].hasSuffix(".appex") && parts[4] == "Info.plist"
        }.sorted()
        for appexName in appexNames {
            guard let entry = zip.entries[appexName],
                  let data = try? zip.data(for : entry),
                  let extInfo = (try? plistDict(data)) ?? nil else { continue }
            let extBundleID = extInfo["CFBundleIdentifier"] as? String ?? String(appexName.split(separator : "/")[3])
            let extName = (extInfo["CFBundleDisplayName"] as? String) ?? (extInfo["CFBundleName"] as? String) ?? String(appexName.split(separator : "/")[3].dropLast(".appex".count))
            var point : String? = nil
            if let nsExt = extInfo["NSExtension"] as? [String : Any] {
                point = nsExt["NSExtensionPointIdentifier"] as? String
            }
            extensions.append(ExtensionInfo(name : extName, bundleID : extBundleID, extensionPoint : point))
        }

        // 架构：读可执行文件头
        var architectures : [String] = []
        if let executableName, let execEntry = zip.entries[appDir + executableName],
           let header = try? zip.data(for : execEntry, limit : 8192) {
            architectures = parseArchitectures(header)
        }

        // 描述文件：团队与到期
        var teamName : String? = nil
        var teamID : String? = nil
        var profileName : String? = nil
        var profileExpiry : Date? = nil
        var deviceCount : Int? = nil
        if let provisionEntry = zip.entries[appDir + "embedded.mobileprovision"],
           let provisionData = try? zip.data(for : provisionEntry),
           let profile = parseProvision(provisionData) {
            teamName = profile["TeamName"] as? String
            teamID = (profile["TeamIdentifier"] as? [String])?.first
            profileName = profile["Name"] as? String
            profileExpiry = profile["ExpirationDate"] as? Date
            deviceCount = (profile["ProvisionedDevices"] as? [String])?.count
        }

        // 图标：优先 Info.plist 声明的图标文件，其次 .app 根目录最大的图标 PNG
        let icon = extractIcon(zip : zip, appDir : appDir, info : info)

        return IPAInspection(
            fileName : url.lastPathComponent,
            fileSize : fileSize,
            appName : appName,
            bundleID : bundleID,
            version : version,
            build : build,
            minOS : minOS,
            architectures : architectures,
            extensions : extensions,
            teamName : teamName,
            teamID : teamID,
            profileName : profileName,
            profileExpiry : profileExpiry,
            provisionedDeviceCount : deviceCount,
            iconData : icon.data,
            iconPixelSize : icon.pixelSize,
            iconNote : icon.note
        )
    }

    private static func extractIcon(zip : ZipReader, appDir : String, info : [String : Any]) -> (data : Data?, pixelSize : String?, note : String?) {
        var candidateNames : [String] = []
        func collectIconFiles(from dict : [String : Any]) {
            if let primary = dict["CFBundlePrimaryIcon"] as? [String : Any],
               let files = primary["CFBundleIconFiles"] as? [String] {
                candidateNames.append(contentsOf : files)
            }
        }
        if let icons = info["CFBundleIcons"] as? [String : Any] { collectIconFiles(from : icons) }
        if let icons = info["CFBundleIcons~ipad"] as? [String : Any] { collectIconFiles(from : icons) }
        if let files = info["CFBundleIconFiles"] as? [String] { candidateNames.append(contentsOf : files) }
        if let iconName = info["CFBundleIconName"] as? String { candidateNames.append(iconName) }

        var candidates : [(entry : ZipEntry, pixels : Int)] = []
        func consider(_ entry : ZipEntry) {
            guard let data = try? zip.data(for : entry, limit : 64) else { return }
            let dims = pngDimensions(data)
            candidates.append((entry, dims.map { $0.width * $0.height } ?? 0))
        }

        for name in candidateNames {
            let base = name.hasSuffix(".png") ? String(name.dropLast(4)) : name
            for variant in [base + "@3x.png", base + "@2x.png", base + ".png", name] {
                if let entry = zip.entries[appDir + variant] {
                    consider(entry)
                    break
                }
            }
        }
        if candidates.isEmpty {
            // 兜底：.app 根目录的图标 PNG
            let rootIcons = zip.entries.values.filter { entry in
                guard entry.name.hasPrefix(appDir) else { return false }
                let rest = String(entry.name.dropFirst(appDir.count))
                guard !rest.contains("/") else { return false }
                let lower = rest.lowercased()
                return lower.hasSuffix(".png") && (lower.contains("appicon") || lower.contains("icon"))
            }
            for entry in rootIcons { consider(entry) }
        }

        if let best = candidates.max(by : { $0.pixels < $1.pixels }),
           let data = try? zip.data(for : best.entry) {
            let dims = pngDimensions(data)
            let sizeText = dims.map { "\($0.width)×\($0.height)" }
            return (data, sizeText, nil)
        }
        if zip.entries[appDir + "Assets.car"] != nil {
            return (nil, nil, "图标在 Assets.car 中，未提取")
        }
        return (nil, nil, "未找到图标文件")
    }

    /// 读 PNG IHDR 宽高（前 24 字节）。
    private static func pngDimensions(_ data : Data) -> (width : Int, height : Int)? {
        let b = [UInt8](data)
        guard b.count >= 24,
              b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47,
              b[12] == 0x49, b[13] == 0x48, b[14] == 0x44, b[15] == 0x52 else { return nil }
        func be32(_ o : Int) -> Int {
            (Int(b[o]) << 24) | (Int(b[o + 1]) << 16) | (Int(b[o + 2]) << 8) | Int(b[o + 3])
        }
        let width = be32(16)
        let height = be32(20)
        guard width > 0, height > 0, width < 100_000, height < 100_000 else { return nil }
        return (width, height)
    }

    private static func plistDict(_ data : Data) throws -> [String : Any]? {
        let object = try PropertyListSerialization.propertyList(from : data, options : [], format : nil)
        return object as? [String : Any]
    }

    /// embedded.mobileprovision 是 CMS 签名的 plist，截取其中的 XML 部分解析。
    private static func parseProvision(_ data : Data) -> [String : Any]? {
        guard let start = data.range(of : Data("<?xml".utf8)),
              let end = data.range(of : Data("</plist>".utf8)) else { return nil }
        let slice = data[start.lowerBound..<end.upperBound]
        return try? plistDict(Data(slice))
    }

    private static func parseArchitectures(_ data : Data) -> [String] {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { return [] }
        func be32(_ o : Int) -> UInt32 {
            (UInt32(bytes[o]) << 24) | (UInt32(bytes[o + 1]) << 16) | (UInt32(bytes[o + 2]) << 8) | UInt32(bytes[o + 3])
        }
        func le32(_ o : Int) -> UInt32 {
            UInt32(bytes[o]) | (UInt32(bytes[o + 1]) << 8) | (UInt32(bytes[o + 2]) << 16) | (UInt32(bytes[o + 3]) << 24)
        }
        func name(cpu : UInt32, subtype : UInt32) -> String {
            switch cpu {
            case 0x0100000C : return (subtype & 0xFFFFFF) == 2 ? "arm64e" : "arm64"
            case 0x0200000C : return "arm64_32"
            case 12 : return "arm"
            case 7 : return "i386"
            case 0x01000007 : return "x86_64"
            default : return "cpu-\(cpu)"
            }
        }
        var result : [String] = []
        let magicBE = be32(0)
        if magicBE == 0xCAFEBABE || magicBE == 0xCAFEBABF {
            // Fat：大端头
            let count = Int(be32(4))
            let stride = magicBE == 0xCAFEBABF ? 32 : 20
            for i in 0..<count {
                let offset = 8 + i * stride
                guard offset + 8 <= bytes.count else { break }
                let arch = name(cpu : be32(offset), subtype : be32(offset + 4))
                if !result.contains(arch) { result.append(arch) }
            }
        } else {
            let magicLE = le32(0)
            if magicLE == 0xFEEDFACF || magicLE == 0xFEEDFACE {
                result.append(name(cpu : le32(4), subtype : le32(8)))
            }
        }
        return result
    }
}
