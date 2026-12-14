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
