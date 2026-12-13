import Foundation
import Compression

struct ExtensionInfo : Identifiable {
    var id : String { bundleID }
    var name : String
    var bundleID : String
    var extensionPoint : String?
    var extensionType : String
    var size : Int64
}

struct PrivacyUsageInfo : Identifiable {
    var key : String
    var name : String
    var detail : String
    var id : String { key }
}

struct IPAFileInfo : Identifiable {
    var path : String
    var size : Int64
    var id : String { path }
}

struct EmbeddedLibraryInfo : Identifiable {
    var name : String
    var kind : String
    var path : String
    var size : Int64
    var id : String { path }
}

struct PrivacyManifestInfo {
    var tracking : Bool?
    var trackingDomainCount : Int
    var collectedDataTypeCount : Int
    var accessedAPICategoryCount : Int
}

struct IPAInspection {
    var fileName : String
    var fileSize : Int64
    var appName : String
    var displayName : String
    var bundleName : String?
    var bundleID : String
    var version : String
    var build : String
    var minOS : String?
    var sdkName : String?
    var platformVersion : String?
    var deviceFamilies : [String]
    var orientations : [String]
    var ipadOrientations : [String]
    var category : String?
    var categoryRaw : String?
    var appSize : Int64
    var architectures : [String]
    var executableName : String?
    var executableSize : Int64?
    var isEncrypted : Bool?
    var linkedLibraryCount : Int?
    var embeddedLibraries : [EmbeddedLibraryInfo]
    var extensions : [ExtensionInfo]
    var teamName : String?
    var teamID : String?
    var profileName : String?
    var profileCreationDate : Date?
    var profileExpiry : Date?
    var certificateExpiry : Date?
    var provisionedDeviceCount : Int?
    var provisionsAllDevices : Bool
    var getTaskAllow : Bool?
    var applicationIdentifier : String?
    var appGroups : [String]
    var pushEnvironment : String?
    var associatedDomains : [String]
    var keychainAccessGroups : [String]
    var iCloudContainers : [String]
    var privacyUsages : [PrivacyUsageInfo]
    var backgroundModes : [String]
    var urlSchemes : [String]
    var allowsArbitraryLoads : Bool?
    var allowsArbitraryLoadsInWebContent : Bool?
    var allowsLocalNetworking : Bool?
    var atsExceptionDomains : [String]
    var privacyManifest : PrivacyManifestInfo?
    var fileCount : Int
    var appFileCount : Int
    var largestFiles : [IPAFileInfo]
    var pluginNames : [String]
    var iconData : Data?
    var iconPixelSize : String?
    var iconNote : String?

    /// App ID 消耗：主 App 1 个 + 每个扩展 1 个。
    var appIDCost : Int { 1 + extensions.count }

    var summaryText : String {
        var lines : [String] = []
        lines.append("【IPA 体检】\(appName)")
        lines.append("Bundle ID：\(bundleID)")
        lines.append("版本：\(version) (\(build))")
        if let minOS { lines.append("最低系统：iOS \(minOS)") }
        if let sdkName { lines.append("构建 SDK：\(sdkName)") }
        if !deviceFamilies.isEmpty { lines.append("设备支持：\(deviceFamilies.joined(separator : "、"))") }
        if let category { lines.append("应用分类：\(category)") }
        lines.append("App ID 成本：主 App 1 + 扩展 \(extensions.count) = \(appIDCost) 个")
        if !extensions.isEmpty {
            lines.append("扩展：" + extensions.map { "\($0.name)（\($0.extensionType)，\($0.bundleID)）" }.joined(separator : "；"))
        }
        if let teamName { lines.append("签名团队：\(teamName)\(teamID.map { "（\($0)）" } ?? "")") }
        if let certificateExpiry { lines.append("证书到期：\(Format.date(certificateExpiry))") }
        if let profileExpiry { lines.append("描述文件到期：\(Format.date(profileExpiry))") }
        if getTaskAllow == true { lines.append("⚠️ 可调试（get-task-allow=true）") }
        if !privacyUsages.isEmpty {
            lines.append("隐私权限：共 \(privacyUsages.count) 项（\(privacyUsages.map(\.name).joined(separator : "、"))）")
        }
        if !backgroundModes.isEmpty { lines.append("后台模式：\(backgroundModes.joined(separator : "、"))") }
        if !urlSchemes.isEmpty { lines.append("URL Schemes：\(urlSchemes.joined(separator : "、"))") }
        if allowsArbitraryLoads == true { lines.append("⚠️ ATS 允许任意加载") }
        if !architectures.isEmpty { lines.append("架构：\(architectures.joined(separator : "、"))") }
        if let isEncrypted { lines.append("加密：\(isEncrypted ? "已加密" : "未加密")") }
        if let linkedLibraryCount { lines.append("LC_LOAD_DYLIB：\(linkedLibraryCount) 个") }
        lines.append("文件：\(fileName) · IPA \(Format.fileSize(fileSize))，.app \(Format.fileSize(appSize))，共 \(fileCount) 个文件")
        return lines.joined(separator : "\n")
    }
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

    /// 读取某个条目的指定字节区间（读 Mach-O 代码签名等尾部数据时用，避免整文件解压）。
    func data(for entry : ZipEntry, range : Range<Int64>) throws -> Data {
        let lower = max(0, range.lowerBound)
        let upper = min(entry.uncompressedSize, range.upperBound)
        guard lower < upper else { return Data() }
        let header = [UInt8](try readAt(offset : entry.localOffset, count : 30))
        guard header.count == 30, header[0] == 0x50, header[1] == 0x4B, header[2] == 0x03, header[3] == 0x04 else {
            throw InspectError.readFailed("本地文件头损坏：\(entry.name)")
        }
        let nameLen = Int(header[26]) | (Int(header[27]) << 8)
        let extraLen = Int(header[28]) | (Int(header[29]) << 8)
        let dataOffset = entry.localOffset + 30 + Int64(nameLen) + Int64(extraLen)
        switch entry.method {
        case 0 :
            return try readAt(offset : dataOffset + lower, count : Int(upper - lower))
        case 8 :
            let compressed = try readAt(offset : dataOffset, count : Int(entry.compressedSize))
            return try Self.inflate(compressed, expectedSize : Int(entry.uncompressedSize), range : lower..<upper)
        default :
            throw InspectError.unsupportedCompression(entry.method)
        }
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

    /// 原始 DEFLATE 解压并只保留指定输出区间。
    private static func inflate(_ compressed : Data, expectedSize : Int, range : Range<Int64>) throws -> Data {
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
        output.reserveCapacity(Int(range.upperBound - range.lowerBound))
        let chunkSize = 64 * 1024
        var dstBuffer = [UInt8](repeating : 0, count : chunkSize)
        var status : compression_status = COMPRESSION_STATUS_OK
        var producedTotal : Int64 = 0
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
                        let chunkStart = producedTotal
                        let chunkEnd = producedTotal + Int64(produced)
                        let overlapStart = max(chunkStart, range.lowerBound)
                        let overlapEnd = min(chunkEnd, range.upperBound)
                        if overlapStart < overlapEnd {
                            output.append(dstBase.advanced(by : Int(overlapStart - chunkStart)), count : Int(overlapEnd - overlapStart))
                        }
                        producedTotal = chunkEnd
                    }
                }
                if producedTotal >= range.upperBound { break }
                if status == COMPRESSION_STATUS_END { break }
                if stream.src_size == 0 { break }
            }
        }

        if failed || (output.isEmpty && expectedSize > 0 && status != COMPRESSION_STATUS_END) {
            if let fallback = try? (compressed as NSData).decompressed(using : .zlib) as Data {
                let lower = Int(min(range.lowerBound, Int64(fallback.count)))
                let upper = Int(min(range.upperBound, Int64(fallback.count)))
                return lower < upper ? Data(fallback[lower..<upper]) : Data()
            }
            throw InspectError.readFailed("解压失败")
        }
        return output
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

        let displayName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? String(appDir.dropFirst("Payload/".count).dropLast(".app/".count))
        let bundleName = info["CFBundleName"] as? String
        let appName = displayName
        let bundleID = info["CFBundleIdentifier"] as? String ?? "未知"
        let version = info["CFBundleShortVersionString"] as? String ?? "未知"
        let build = info["CFBundleVersion"] as? String ?? "未知"
        let minOS = info["MinimumOSVersion"] as? String
        let sdkName = info["DTSDKName"] as? String
        let platformVersion = info["DTPlatformVersion"] as? String
        let deviceFamilies = intArray(info["UIDeviceFamily"]).map { deviceFamilyName($0) }
        let orientations = orientationNames(stringArray(info["UISupportedInterfaceOrientations"]))
        let ipadOrientations = orientationNames(stringArray(info["UISupportedInterfaceOrientations~ipad"]))
        let categoryRaw = info["LSApplicationCategoryType"] as? String
        let category = categoryRaw.map { categoryName($0) }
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
            let appexDir = String(appexName.dropLast("Info.plist".count))
            let appexSize = zip.entries.values
                .filter { $0.name.hasPrefix(appexDir) }
                .reduce(Int64(0)) { $0 + $1.uncompressedSize }
            extensions.append(ExtensionInfo(
                name : extName,
                bundleID : extBundleID,
                extensionPoint : point,
                extensionType : extensionTypeName(point),
                size : appexSize
            ))
        }

        // 二进制：Mach-O 架构、加密、链接库与代码签名 entitlements
        var macho = MachOAnalysis()
        var executableSize : Int64? = nil
        if let executableName, let execEntry = zip.entries[appDir + executableName] {
            executableSize = execEntry.uncompressedSize
            macho = analyzeMachO(zip : zip, entry : execEntry)
        }
        let architectures = macho.architectures

        // 描述文件：团队、证书、到期与 entitlements
        var teamName : String? = nil
        var teamID : String? = nil
        var profileName : String? = nil
        var profileCreationDate : Date? = nil
        var profileExpiry : Date? = nil
        var certificateExpiry : Date? = nil
        var deviceCount : Int? = nil
        var provisionsAllDevices = false
        var profileEntitlements : [String : Any] = [:]
        if let provisionEntry = zip.entries[appDir + "embedded.mobileprovision"],
           let provisionData = try? zip.data(for : provisionEntry),
           let profile = parseProvision(provisionData) {
            teamName = profile["TeamName"] as? String
            teamID = stringArray(profile["TeamIdentifier"]).first
            profileName = profile["Name"] as? String
            profileCreationDate = profile["CreationDate"] as? Date
            profileExpiry = profile["ExpirationDate"] as? Date
            deviceCount = stringArray(profile["ProvisionedDevices"]).isEmpty && profile["ProvisionedDevices"] == nil ? nil : stringArray(profile["ProvisionedDevices"]).count
            provisionsAllDevices = boolValue(profile["ProvisionsAllDevices"]) ?? false
            profileEntitlements = (profile["Entitlements"] as? [String : Any]) ?? [:]
            let certExpiries = dataArray(profile["DeveloperCertificates"]).compactMap { Self.certificateExpiry($0) }
            certificateExpiry = certExpiries.max()
        }
        let entitlements = macho.entitlements ?? profileEntitlements
        if teamID == nil {
            teamID = entitlements["com.apple.developer.team-identifier"] as? String
        }
        let getTaskAllow = boolValue(entitlements["get-task-allow"])
        let applicationIdentifier = entitlements["application-identifier"] as? String
        let appGroups = stringArray(entitlements["com.apple.security.application-groups"])
        let pushEnvironment = entitlements["aps-environment"] as? String
        let associatedDomains = stringArray(entitlements["com.apple.developer.associated-domains"])
        let keychainAccessGroups = stringArray(entitlements["keychain-access-groups"])
        let iCloudContainers = uniqueStrings(
            stringArray(entitlements["com.apple.developer.icloud-container-identifiers"]) +
            stringArray(entitlements["com.apple.developer.ubiquity-container-identifiers"])
        )

        // 隐私与权限
        let privacyUsages = parsePrivacyUsages(info)
        let backgroundModes = stringArray(info["UIBackgroundModes"]).map { backgroundModeName($0) }
        let urlSchemes = parseURLSchemes(info)
        let ats = (info["NSAppTransportSecurity"] as? [String : Any]) ?? [:]
        let allowsArbitraryLoads = boolValue(ats["NSAllowsArbitraryLoads"])
        let allowsArbitraryLoadsInWebContent = boolValue(ats["NSAllowsArbitraryLoadsInWebContent"])
        let allowsLocalNetworking = boolValue(ats["NSAllowsLocalNetworking"])
        let atsExceptionDomains = ((ats["NSExceptionDomains"] as? [String : Any]) ?? [:]).keys.sorted()
        let privacyManifest = parsePrivacyManifest(zip : zip, appDir : appDir)

        // 文件构成与内嵌库
        let fileEntries = zip.entries.values.filter { !$0.name.hasSuffix("/") }
        let appEntries = fileEntries.filter { $0.name.hasPrefix(appDir) }
        let appSize = appEntries.reduce(Int64(0)) { $0 + $1.uncompressedSize }
        let largestFiles = fileEntries
            .sorted { $0.uncompressedSize > $1.uncompressedSize }
            .prefix(5)
            .map { IPAFileInfo(path : displayPath($0.name, appDir : appDir), size : $0.uncompressedSize) }
        let pluginNames = parsePluginNames(zip : zip, appDir : appDir)
        let embeddedLibraries = parseEmbeddedLibraries(zip : zip, appDir : appDir)

        // 图标：优先 Info.plist 声明的图标文件，其次 .app 根目录最大的图标 PNG
        let icon = extractIcon(zip : zip, appDir : appDir, info : info)

        return IPAInspection(
            fileName : url.lastPathComponent,
            fileSize : fileSize,
            appName : appName,
            displayName : displayName,
            bundleName : bundleName,
            bundleID : bundleID,
            version : version,
            build : build,
            minOS : minOS,
            sdkName : sdkName,
            platformVersion : platformVersion,
            deviceFamilies : deviceFamilies,
            orientations : orientations,
            ipadOrientations : ipadOrientations,
            category : category,
            categoryRaw : categoryRaw,
            appSize : appSize,
            architectures : architectures,
            executableName : executableName,
            executableSize : executableSize,
            isEncrypted : macho.isEncrypted,
            linkedLibraryCount : macho.linkedLibraryCount,
            embeddedLibraries : embeddedLibraries,
            extensions : extensions,
            teamName : teamName,
            teamID : teamID,
            profileName : profileName,
            profileCreationDate : profileCreationDate,
            profileExpiry : profileExpiry,
            certificateExpiry : certificateExpiry,
            provisionedDeviceCount : deviceCount,
            provisionsAllDevices : provisionsAllDevices,
            getTaskAllow : getTaskAllow,
            applicationIdentifier : applicationIdentifier,
            appGroups : appGroups,
            pushEnvironment : pushEnvironment,
            associatedDomains : associatedDomains,
            keychainAccessGroups : keychainAccessGroups,
            iCloudContainers : iCloudContainers,
            privacyUsages : privacyUsages,
            backgroundModes : backgroundModes,
            urlSchemes : urlSchemes,
            allowsArbitraryLoads : allowsArbitraryLoads,
            allowsArbitraryLoadsInWebContent : allowsArbitraryLoadsInWebContent,
            allowsLocalNetworking : allowsLocalNetworking,
            atsExceptionDomains : atsExceptionDomains,
            privacyManifest : privacyManifest,
            fileCount : fileEntries.count,
            appFileCount : appEntries.count,
            largestFiles : Array(largestFiles),
            pluginNames : pluginNames,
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

    // MARK: - plist 值辅助

    private static func stringArray(_ value : Any?) -> [String] {
        if let array = value as? [String] { return array }
        if let array = value as? [Any] {
            return array.compactMap { item in
                if let string = item as? String { return string }
                if let number = item as? NSNumber { return number.stringValue }
                return nil
            }
        }
        if let string = value as? String { return [string] }
        return []
    }

    private static func intArray(_ value : Any?) -> [Int] {
        if let array = value as? [Int] { return array }
        if let array = value as? [Any] {
            return array.compactMap { item in
                if let number = item as? NSNumber { return number.intValue }
                if let int = item as? Int { return int }
                if let string = item as? String { return Int(string) }
                return nil
            }
        }
        if let number = value as? NSNumber { return [number.intValue] }
        if let int = value as? Int { return [int] }
        return []
    }

    private static func boolValue(_ value : Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            let lower = string.lowercased()
            if lower == "true" || lower == "yes" { return true }
            if lower == "false" || lower == "no" { return false }
        }
        return nil
    }

    private static func dataArray(_ value : Any?) -> [Data] {
        if let array = value as? [Data] { return array }
        if let array = value as? [Any] {
            return array.compactMap { $0 as? Data }
        }
        if let data = value as? Data { return [data] }
        return []
    }

    private static func uniqueStrings(_ values : [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    // MARK: - Info.plist 字段映射

    private static func deviceFamilyName(_ value : Int) -> String {
        switch value {
        case 1 : return "iPhone"
        case 2 : return "iPad"
        case 3 : return "Apple TV"
        case 4 : return "Apple Watch"
        case 6 : return "Mac"
        default : return "设备族 \(value)"
        }
    }

    private static func orientationNames(_ values : [String]) -> [String] {
        let map : [String : String] = [
            "UIInterfaceOrientationPortrait" : "竖屏",
            "UIInterfaceOrientationPortraitUpsideDown" : "倒置竖屏",
            "UIInterfaceOrientationLandscapeLeft" : "横屏（左）",
            "UIInterfaceOrientationLandscapeRight" : "横屏（右）",
        ]
        return uniqueStrings(values.map { map[$0] ?? $0 })
    }

    private static func categoryName(_ raw : String) -> String {
        let map : [String : String] = [
            "public.app-category.books" : "图书",
            "public.app-category.business" : "商务",
            "public.app-category.developer-tools" : "开发者工具",
            "public.app-category.education" : "教育",
            "public.app-category.entertainment" : "娱乐",
            "public.app-category.finance" : "财务",
            "public.app-category.food-and-drink" : "美食佳饮",
            "public.app-category.games" : "游戏",
            "public.app-category.graphics-design" : "图形与设计",
            "public.app-category.healthcare-fitness" : "健康健美",
            "public.app-category.lifestyle" : "生活",
            "public.app-category.medical" : "医疗",
            "public.app-category.music" : "音乐",
            "public.app-category.navigation" : "导航",
            "public.app-category.news" : "新闻",
            "public.app-category.photo-video" : "照相与录像",
            "public.app-category.productivity" : "效率",
            "public.app-category.reference" : "参考",
            "public.app-category.shopping" : "购物",
            "public.app-category.social-networking" : "社交",
            "public.app-category.sports" : "体育",
            "public.app-category.travel" : "旅游",
            "public.app-category.utilities" : "工具",
            "public.app-category.video" : "视频",
            "public.app-category.weather" : "天气",
        ]
        return map[raw] ?? raw
    }

    private static func extensionTypeName(_ point : String?) -> String {
        guard let point else { return "扩展" }
        let map : [String : String] = [
            "com.apple.widgetkit-extension" : "小组件",
            "com.apple.widget-extension" : "今日小组件",
            "com.apple.share-services" : "分享扩展",
            "com.apple.notificationservice" : "通知服务扩展",
            "com.apple.notification-content" : "通知内容扩展",
            "com.apple.keyboard-service" : "键盘扩展",
            "com.apple.fileprovider-nonui" : "文件提供程序",
            "com.apple.fileprovider-actions" : "文件提供程序操作",
            "com.apple.intents-service" : "Siri 意图扩展",
            "com.apple.intents-ui-service" : "Siri 意图界面",
            "com.apple.callkit.call-directory" : "来电识别/拦截",
            "com.apple.message-payload-provider" : "iMessage 扩展",
            "com.apple.Safari.web-extension" : "Safari Web 扩展",
            "com.apple.Safari.content-blocker" : "Safari 内容拦截",
            "com.apple.authentication-services-credential-provider-services" : "凭据提供程序",
            "com.apple.authentication-services-account-authentication-modification-ui-services" : "账号认证修改",
            "com.apple.broadcast-services-upload" : "直播上传扩展",
            "com.apple.broadcast-services-setupui" : "直播设置扩展",
            "com.apple.photo-editing" : "照片编辑扩展",
            "com.apple.action-services" : "操作扩展",
            "com.apple.services" : "服务扩展",
            "com.apple.spotlight.index" : "Spotlight 索引",
            "com.apple.background-asset-downloader-extension" : "后台资源下载",
            "com.apple.AppSSO.idp-extension" : "单点登录身份提供程序",
            "com.apple.app-intents-extension" : "App Intents 扩展",
            "com.apple.packet-tunnel-provider" : "Packet Tunnel VPN",
            "com.apple.tunnel-provider" : "网络隧道扩展",
            "com.apple.classkit-context-provider" : "ClassKit 扩展",
            "com.apple.identitylookup.classification" : "来电/短信分类",
            "com.apple.identitylookup.message-filter" : "短信过滤扩展",
            "com.apple.live-activity" : "实时活动",
            "com.apple.ar.viewer" : "AR 查看器",
        ]
        if let mapped = map[point] { return mapped }
        if point.contains("widget") { return "小组件" }
        if point.contains("share") { return "分享扩展" }
        if point.contains("notification") { return "通知扩展" }
        if point.contains("keyboard") { return "键盘扩展" }
        if point.contains("fileprovider") { return "文件提供程序" }
        if point.contains("intents") { return "意图扩展" }
        return point.split(separator : ".").last.map(String.init) ?? point
    }

    private static func privacyName(for key : String) -> String {
        let map : [String : String] = [
            "NSCameraUsageDescription" : "相机",
            "NSPhotoLibraryUsageDescription" : "相册（读取）",
            "NSPhotoLibraryAddUsageDescription" : "相册（添加）",
            "NSMicrophoneUsageDescription" : "麦克风",
            "NSLocationUsageDescription" : "定位",
            "NSLocationWhenInUseUsageDescription" : "使用期间定位",
            "NSLocationAlwaysUsageDescription" : "始终定位",
            "NSLocationAlwaysAndWhenInUseUsageDescription" : "定位（始终/使用期间）",
            "NSLocationTemporaryUsageDescriptionDictionary" : "临时精确定位",
            "NSContactsUsageDescription" : "通讯录",
            "NSCalendarsUsageDescription" : "日历",
            "NSCalendarsFullAccessUsageDescription" : "日历（完全访问）",
            "NSCalendarsWriteOnlyAccessUsageDescription" : "日历（仅写入）",
            "NSRemindersUsageDescription" : "提醒事项",
            "NSRemindersFullAccessUsageDescription" : "提醒事项（完全访问）",
            "NSMotionUsageDescription" : "运动与健身",
            "NSHealthShareUsageDescription" : "健康数据（读取）",
            "NSHealthUpdateUsageDescription" : "健康数据（写入）",
            "NSHealthClinicalHealthRecordsShareUsageDescription" : "临床健康记录",
            "NSBluetoothAlwaysUsageDescription" : "蓝牙",
            "NSBluetoothPeripheralUsageDescription" : "蓝牙外设",
            "NSFaceIDUsageDescription" : "面容 ID",
            "NSSpeechRecognitionUsageDescription" : "语音识别",
            "NSAppleMusicUsageDescription" : "媒体与 Apple Music",
            "NSHomeKitUsageDescription" : "HomeKit",
            "NSLocalNetworkUsageDescription" : "本地网络",
            "NSUserTrackingUsageDescription" : "跟踪（ATT）",
            "NFCReaderUsageDescription" : "NFC 读取",
            "NSSiriUsageDescription" : "Siri",
            "NSNearbyInteractionUsageDescription" : "附近互动",
            "NSNearbyInteractionAllowOnceUsageDescription" : "附近互动（单次）",
            "NSSensorKitUsageDescription" : "SensorKit",
            "NSFallDetectionUsageDescription" : "跌倒检测",
            "NSGKFriendListUsageDescription" : "Game Center 好友列表",
            "NSIdentityUsageDescription" : "身份验证",
            "NSAlarmKitUsageDescription" : "闹钟",
            "NSVideoSubscriberAccountUsageDescription" : "视频订阅账号",
            "NSFileProviderPresenceUsageDescription" : "文件提供程序状态",
            "NSDesktopFolderUsageDescription" : "桌面文件夹",
            "NSDocumentsFolderUsageDescription" : "文稿文件夹",
            "NSDownloadsFolderUsageDescription" : "下载文件夹",
            "NSNetworkVolumesUsageDescription" : "网络卷",
            "NSRemovableVolumesUsageDescription" : "可移动卷",
        ]
        if let mapped = map[key] { return mapped }
        var name = key
        if name.hasPrefix("NS") { name = String(name.dropFirst(2)) }
        if name.hasSuffix("UsageDescriptionDictionary") { name = String(name.dropLast("UsageDescriptionDictionary".count)) }
        if name.hasSuffix("UsageDescription") { name = String(name.dropLast("UsageDescription".count)) }
        return name.isEmpty ? key : name
    }

    private static func parsePrivacyUsages(_ info : [String : Any]) -> [PrivacyUsageInfo] {
        var result : [PrivacyUsageInfo] = []
        for key in info.keys.sorted() where key.contains("UsageDescription") {
            let value = info[key]
            var detail = ""
            if let string = value as? String {
                detail = string
            } else if let dict = value as? [String : Any] {
                detail = dict.keys.sorted().map { purpose in
                    "\(purpose)：\(dict[purpose] as? String ?? "")"
                }.joined(separator : "；")
            } else if let string = value as? NSString {
                detail = string as String
            }
            result.append(PrivacyUsageInfo(key : key, name : privacyName(for : key), detail : detail))
        }
        return result.sorted { $0.name < $1.name }
    }

    private static func backgroundModeName(_ raw : String) -> String {
        let map : [String : String] = [
            "audio" : "音频播放/录制",
            "location" : "定位",
            "voip" : "VoIP",
            "fetch" : "后台获取",
            "remote-notification" : "远程通知",
            "processing" : "后台处理",
            "bluetooth-central" : "蓝牙中心",
            "bluetooth-peripheral" : "蓝牙外设",
            "external-accessory" : "外部配件",
            "nearby-interaction" : "附近互动",
            "network-authentication" : "网络认证",
            "push-to-talk" : "对讲",
        ]
        if let mapped = map[raw] { return "\(mapped)（\(raw)）" }
        return raw
    }

    private static func parseURLSchemes(_ info : [String : Any]) -> [String] {
        var schemes : [String] = []
        if let types = info["CFBundleURLTypes"] as? [Any] {
            for item in types {
                if let dict = item as? [String : Any] {
                    schemes.append(contentsOf : stringArray(dict["CFBundleURLSchemes"]))
                }
            }
        }
        return uniqueStrings(schemes)
    }

    private static func parsePrivacyManifest(zip : ZipReader, appDir : String) -> PrivacyManifestInfo? {
        guard let entry = zip.entries[appDir + "PrivacyInfo.xcprivacy"],
              let data = try? zip.data(for : entry),
              let dict = (try? plistDict(data)) ?? nil else { return nil }
        func count(_ key : String) -> Int {
            if let array = dict[key] as? [Any] { return array.count }
            if let array = dict[key] as? [String] { return array.count }
            return 0
        }
        return PrivacyManifestInfo(
            tracking : boolValue(dict["NSPrivacyTracking"]),
            trackingDomainCount : count("NSPrivacyTrackingDomains"),
            collectedDataTypeCount : count("NSPrivacyCollectedDataTypes"),
            accessedAPICategoryCount : count("NSPrivacyAccessedAPITypes")
        )
    }

    // MARK: - 文件与内嵌库

    private static func displayPath(_ path : String, appDir : String) -> String {
        if path.hasPrefix(appDir) {
            return String(path.dropFirst(appDir.count))
        }
        return path
    }

    private static func parsePluginNames(zip : ZipReader, appDir : String) -> [String] {
        var names = Set<String>()
        let prefix = appDir + "PlugIns/"
        for name in zip.entries.keys where name.hasPrefix(prefix) {
            let rest = String(name.dropFirst(prefix.count))
            let first = rest.split(separator : "/").first.map(String.init) ?? ""
            if first.hasSuffix(".appex") { names.insert(first) }
        }
        return names.sorted()
    }

    private static func parseEmbeddedLibraries(zip : ZipReader, appDir : String) -> [EmbeddedLibraryInfo] {
        let prefix = appDir + "Frameworks/"
        var frameworkSizes : [String : Int64] = [:]
        var result : [EmbeddedLibraryInfo] = []
        for entry in zip.entries.values where entry.name.hasPrefix(prefix) && !entry.name.hasSuffix("/") {
            let rest = String(entry.name.dropFirst(prefix.count))
            let parts = rest.split(separator : "/").map(String.init)
            guard let first = parts.first else { continue }
            if first.hasSuffix(".framework") {
                frameworkSizes[first, default : 0] += entry.uncompressedSize
            } else if entry.name.lowercased().hasSuffix(".dylib") {
                result.append(EmbeddedLibraryInfo(
                    name : parts.last ?? first,
                    kind : "动态库",
                    path : rest,
                    size : entry.uncompressedSize
                ))
            }
        }
        for (framework, size) in frameworkSizes {
            result.append(EmbeddedLibraryInfo(
                name : String(framework.dropLast(".framework".count)),
                kind : "Framework",
                path : framework,
                size : size
            ))
        }
        return result.sorted { $0.size > $1.size }
    }

    // MARK: - 证书到期（DER X.509）

    private static func certificateExpiry(_ certData : Data) -> Date? {
        let bytes = [UInt8](certData)
        func readTLV(_ offset : Int) -> (tag : Int, contentStart : Int, length : Int, end : Int)? {
            guard offset >= 0, offset + 2 <= bytes.count else { return nil }
            var pos = offset
            let tag = Int(bytes[pos])
            pos += 1
            if (tag & 0x1F) == 0x1F {
                while pos < bytes.count {
                    let byte = bytes[pos]
                    pos += 1
                    if (byte & 0x80) == 0 { break }
                }
            }
            guard pos < bytes.count else { return nil }
            let firstLength = Int(bytes[pos])
            pos += 1
            var length = 0
            if firstLength < 0x80 {
                length = firstLength
            } else {
                let count = firstLength & 0x7F
                guard count >= 1, count <= 4, pos + count <= bytes.count else { return nil }
                for i in 0..<count {
                    length = (length << 8) | Int(bytes[pos + i])
                }
                pos += count
            }
            guard length >= 0, pos + length <= bytes.count else { return nil }
            return (tag, pos, length, pos + length)
        }
        func parseTime(tag : Int, start : Int, length : Int) -> Date? {
            guard let text = String(bytes : Array(bytes[start..<(start + length)]), encoding : .ascii) else { return nil }
            let chars = Array(text)
            let yearDigits = tag == 0x17 ? 2 : 4
            guard chars.count >= yearDigits + 8 else { return nil }
            func number(_ start : Int, _ count : Int) -> Int? {
                guard start + count <= chars.count else { return nil }
                return Int(String(chars[start..<(start + count)]))
            }
            guard var year = number(0, yearDigits),
                  let month = number(yearDigits, 2),
                  let day = number(yearDigits + 2, 2),
                  let hour = number(yearDigits + 4, 2),
                  let minute = number(yearDigits + 6, 2) else { return nil }
            if tag == 0x17 { year = year < 50 ? 2000 + year : 1900 + year }
            var pos = yearDigits + 8
            var second = 0
            if pos + 2 <= chars.count, number(pos, 2) != nil,
               pos + 2 == chars.count || chars[pos + 2] == "Z" || chars[pos + 2] == "+" || chars[pos + 2] == "-" || chars[pos + 2] == "." {
                second = number(pos, 2) ?? 0
                pos += 2
            }
            if pos < chars.count, chars[pos] == "." {
                pos += 1
                while pos < chars.count, chars[pos].isNumber { pos += 1 }
            }
            var offsetSeconds = 0
            if pos < chars.count, chars[pos] == "+" || chars[pos] == "-" {
                let sign = chars[pos] == "+" ? 1 : -1
                guard let offsetHour = number(pos + 1, 2), let offsetMinute = number(pos + 3, 2) else { return nil }
                offsetSeconds = sign * (offsetHour * 3600 + offsetMinute * 60)
            }
            var components = DateComponents()
            components.calendar = Calendar(identifier : .gregorian)
            components.timeZone = TimeZone(secondsFromGMT : 0)
            components.year = year
            components.month = month
            components.day = day
            components.hour = hour
            components.minute = minute
            components.second = second
            guard let date = components.calendar?.date(from : components) else { return nil }
            return date.addingTimeInterval(TimeInterval(-offsetSeconds))
        }

        guard let cert = readTLV(0), cert.tag == 0x30,
              let tbs = readTLV(cert.contentStart), tbs.tag == 0x30 else { return nil }
        var pos = tbs.contentStart
        guard let first = readTLV(pos) else { return nil }
        if first.tag == 0xA0 {
            pos = first.end
            guard let serial = readTLV(pos) else { return nil }
            pos = serial.end
        } else {
            pos = first.end
        }
        guard let signature = readTLV(pos) else { return nil }
        pos = signature.end
        guard let issuer = readTLV(pos) else { return nil }
        pos = issuer.end
        guard let validity = readTLV(pos), validity.tag == 0x30,
              let notBefore = readTLV(validity.contentStart),
              let notAfter = readTLV(notBefore.end) else { return nil }
        return parseTime(tag : notAfter.tag, start : notAfter.contentStart, length : notAfter.length)
    }

    // MARK: - Mach-O 分析

    private struct MachOAnalysis {
        var architectures : [String] = []
        var isEncrypted : Bool? = nil
        var linkedLibraryCount : Int? = nil
        var entitlements : [String : Any]? = nil
    }

    private struct MachOSlice {
        var cpu : UInt32
        var subtype : UInt32
        var offset : Int64
        var size : Int64
    }

    private static func analyzeMachO(zip : ZipReader, entry : ZipEntry) -> MachOAnalysis {
        var analysis = MachOAnalysis()
        guard let headData = try? zip.data(for : entry, range : 0..<min(entry.uncompressedSize, 65536)) else { return analysis }
        let head = [UInt8](headData)
        func be32(_ bytes : [UInt8], _ offset : Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            return (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
        }
        func le32(_ bytes : [UInt8], _ offset : Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            return UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
        }
        func archName(cpu : UInt32, subtype : UInt32) -> String {
            switch cpu {
            case 0x0100000C : return (subtype & 0xFFFFFF) == 2 ? "arm64e" : "arm64"
            case 0x0200000C : return "arm64_32"
            case 12 : return "arm"
            case 7 : return "i386"
            case 0x01000007 : return "x86_64"
            default : return "cpu-\(cpu)"
            }
        }

        var slices : [MachOSlice] = []
        if let magic = be32(head, 0), magic == 0xCAFEBABE || magic == 0xCAFEBABF {
            let count = Int(be32(head, 4) ?? 0)
            let stride = magic == 0xCAFEBABF ? 32 : 20
            guard count > 0, count < 64 else { return analysis }
            for i in 0..<count {
                let offset = 8 + i * stride
                guard let cpu = be32(head, offset), let subtype = be32(head, offset + 4) else { break }
                let sliceOffset : Int64
                let sliceSize : Int64
                if magic == 0xCAFEBABF {
                    guard let hi = be32(head, offset + 8), let lo = be32(head, offset + 12),
                          let sizeHi = be32(head, offset + 16), let sizeLo = be32(head, offset + 20) else { break }
                    sliceOffset = (Int64(hi) << 32) | Int64(lo)
                    sliceSize = (Int64(sizeHi) << 32) | Int64(sizeLo)
                } else {
                    guard let off = be32(head, offset + 8), let size = be32(head, offset + 12) else { break }
                    sliceOffset = Int64(off)
                    sliceSize = Int64(size)
                }
                slices.append(MachOSlice(cpu : cpu, subtype : subtype, offset : sliceOffset, size : sliceSize))
            }
        } else if let magic = le32(head, 0), magic == 0xFEEDFACF || magic == 0xFEEDFACE,
                  let cpu = le32(head, 4), let subtype = le32(head, 8) {
            slices.append(MachOSlice(cpu : cpu, subtype : subtype, offset : 0, size : entry.uncompressedSize))
        }
        guard !slices.isEmpty else { return analysis }
        analysis.architectures = uniqueStrings(slices.map { archName(cpu : $0.cpu, subtype : $0.subtype) })

        let preferred = slices.first(where : { $0.cpu == 0x0100000C }) ?? slices[0]
        for slice in slices {
            let sliceAnalysis = analyzeMachOSlice(zip : zip, entry : entry, slice : slice, le32 : le32, be32 : be32)
            if sliceAnalysis.isEncrypted == true { analysis.isEncrypted = true }
            if analysis.isEncrypted == nil { analysis.isEncrypted = sliceAnalysis.isEncrypted }
            if slice.offset == preferred.offset && slice.cpu == preferred.cpu {
                analysis.linkedLibraryCount = sliceAnalysis.linkedLibraryCount
                analysis.entitlements = sliceAnalysis.entitlements
            }
            if analysis.entitlements == nil { analysis.entitlements = sliceAnalysis.entitlements }
            if analysis.linkedLibraryCount == nil { analysis.linkedLibraryCount = sliceAnalysis.linkedLibraryCount }
        }
        return analysis
    }

    private static func analyzeMachOSlice(
        zip : ZipReader,
        entry : ZipEntry,
        slice : MachOSlice,
        le32 : ([UInt8], Int) -> UInt32?,
        be32 : ([UInt8], Int) -> UInt32?
    ) -> MachOAnalysis {
        var analysis = MachOAnalysis()
        let initialLength = min(slice.size, 1_048_576)
        guard initialLength > 0,
              let data = try? zip.data(for : entry, range : slice.offset..<(slice.offset + initialLength)) else { return analysis }
        var bytes = [UInt8](data)
        guard let magic = le32(bytes, 0), magic == 0xFEEDFACF || magic == 0xFEEDFACE else { return analysis }
        let is64 = magic == 0xFEEDFACF
        let headerSize = is64 ? 32 : 28
        guard let commandCount = le32(bytes, 16).map(Int.init),
              let commandsSize = le32(bytes, 20).map(Int.init),
              commandCount >= 0, commandCount < 10000, commandsSize >= 0 else { return analysis }
        let needed = headerSize + commandsSize
        if needed > bytes.count {
            let fetchLength = min(slice.size, Int64(needed))
            guard fetchLength <= 16_777_216,
                  let larger = try? zip.data(for : entry, range : slice.offset..<(slice.offset + fetchLength)) else { return analysis }
            bytes = [UInt8](larger)
        }
        guard needed <= bytes.count else { return analysis }

        var linkedCount = 0
        var sawLoadCommand = false
        var pos = headerSize
        for _ in 0..<commandCount {
            guard let cmd = le32(bytes, pos), let cmdSize = le32(bytes, pos + 4).map(Int.init),
                  cmdSize >= 8, pos + cmdSize <= bytes.count else { break }
            switch cmd {
            case 0xC : // LC_LOAD_DYLIB
                linkedCount += 1
                sawLoadCommand = true
            case 0x21, 0x1C : // LC_ENCRYPTION_INFO_64 / LC_ENCRYPTION_INFO
                if let cryptid = le32(bytes, pos + 16) {
                    analysis.isEncrypted = cryptid != 0
                }
            case 0x1D : // LC_CODE_SIGNATURE
                if let dataOffset = le32(bytes, pos + 8).map(Int64.init),
                   let dataSize = le32(bytes, pos + 12).map(Int64.init),
                   dataSize > 0, dataSize <= 67_108_864,
                   let signatureData = try? zip.data(for : entry, range : (slice.offset + dataOffset)..<(slice.offset + dataOffset + dataSize)) {
                    analysis.entitlements = parseCodeSignatureEntitlements(signatureData, be32 : be32)
                }
            default :
                break
            }
            pos += cmdSize
        }
        analysis.linkedLibraryCount = sawLoadCommand || linkedCount > 0 ? linkedCount : 0
        return analysis
    }

    private static func parseCodeSignatureEntitlements(_ data : Data, be32 : ([UInt8], Int) -> UInt32?) -> [String : Any]? {
        let bytes = [UInt8](data)
        guard be32(bytes, 0) == 0xFADE0CC0,
              let count = be32(bytes, 8).map(Int.init), count >= 0, count < 1000 else { return nil }
        for i in 0..<count {
            let indexOffset = 12 + i * 8
            guard let type = be32(bytes, indexOffset), let blobOffset = be32(bytes, indexOffset + 4).map(Int.init) else { continue }
            guard type == 5 else { continue } // CSSLOT_ENTITLEMENTS
            guard be32(bytes, blobOffset) == 0xFADE7171,
                  let length = be32(bytes, blobOffset + 4).map(Int.init),
                  length > 8, blobOffset + length <= bytes.count else { return nil }
            let xml = Data(bytes[(blobOffset + 8)..<(blobOffset + length)])
            return try? plistDict(xml)
        }
        return nil
    }
}
