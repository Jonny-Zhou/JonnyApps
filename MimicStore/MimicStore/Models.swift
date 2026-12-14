import Foundation

/// MimicStore 中登记的一个客体应用。
struct MimicApp: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var version: String
    var buildVersion: String
    var bundleIdentifier: String
    var executableName: String
    var minimumOSVersion: String
    var installedAt: Date
    var sourceName: String?      // 来源源名称，文件导入为 nil
    var appBundleName: String    // 如 "Foo.app"
    var sizeBytes: Int64

    /// 客体应用包在 Documents/Apps/<uuid>/Payload/ 下的相对路径。
    var payloadRelativePath: String { "Apps/\(id.uuidString)/Payload/\(appBundleName)" }
    var dataRelativePath: String { "Apps/\(id.uuidString)/Data" }
    var iconRelativePath: String { "Apps/\(id.uuidString)/icon.png" }
}

/// 供 LaunchAppExtension 读取的精简索引条目。
struct MimicAppIndexEntry: Identifiable, Codable {
    var id: UUID
    var name: String
    var bundleIdentifier: String
    var version: String
}

// MARK: - AltStore 源格式

struct AltSource: Codable {
    var name: String
    var identifier: String?
    var subtitle: String?
    var iconURL: String?
    var apps: [AltSourceApp]
}

struct AltSourceApp: Codable, Identifiable {
    var name: String
    var bundleIdentifier: String
    var developerName: String?
    var subtitle: String?
    var localizedDescription: String?
    var description: String?
    var iconURL: String?
    var versions: [AltSourceVersion]?
    // 旧格式顶层字段
    var version: String?
    var downloadURL: String?
    var size: Int64?

    var id: String { bundleIdentifier }

    var latestVersion: AltSourceVersion? {
        if let versions, let first = versions.first { return first }
        if let version, let downloadURL {
            return AltSourceVersion(version: version, buildVersion: nil, date: nil,
                                    downloadURL: downloadURL, size: size, minOSVersion: nil)
        }
        return nil
    }
}

struct AltSourceVersion: Codable {
    var version: String
    var buildVersion: String?
    var date: String?
    var downloadURL: String
    var size: Int64?
    var minOSVersion: String?
}

/// 用户订阅的一个源。
struct SubscribedSource: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var urlString: String
    var name: String = ""
    var lastFetchedAt: Date?
}

// MARK: - 模块

/// 一个注入模块（.dylib）。文件本体在 Documents/Modules/ 下，
/// 启用且作用范围命中的应用在启动时注入。
struct MimicModule: Identifiable, Codable, Equatable {
    enum Scope: Codable, Equatable {
        /// 全部应用都注入。
        case global
        /// 只注入指定应用（MimicApp.id 列表）。
        case apps([UUID])
    }

    var id: UUID = UUID()
    /// Modules 文件夹里的实际文件名。
    var fileName: String
    /// 展示名（默认取文件名主干去掉版本号部分）。
    var displayName: String
    /// 从文件名解析的版本号，解析不到为空。
    var version: String = ""
    var enabled: Bool = true
    var scope: Scope = .global
    var addedAt: Date = Date()
    var sizeBytes: Int64 = 0

    func applies(to app: MimicApp) -> Bool {
        guard enabled else { return false }
        switch scope {
        case .global: return true
        case .apps(let ids): return ids.contains(app.id)
        }
    }

    /// 从文件名解析展示名与版本号：认 "Name_1.2.3" / "Name-1.2" / "Name 1.2.3" 这类尾缀。
    static func parseNameAndVersion(fileName: String) -> (name: String, version: String) {
        let stem = (fileName as NSString).deletingPathExtension
        let pattern = #"^(.*?)[\s_\-vV]*(\d+(?:\.\d+){1,3})$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
           match.numberOfRanges == 3,
           let nameRange = Range(match.range(at: 1), in: stem),
           let versionRange = Range(match.range(at: 2), in: stem) {
            let name = String(stem[nameRange])
                .trimmingCharacters(in: CharacterSet(charactersIn: " _-"))
            if !name.isEmpty {
                return (name, String(stem[versionRange]))
            }
        }
        return (stem, "")
    }
}
