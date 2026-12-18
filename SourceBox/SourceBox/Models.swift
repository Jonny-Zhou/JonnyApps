import Foundation
import SwiftUI

// MARK: - AltSource models

struct AltSource: Decodable, Sendable {
    var name: String
    var identifier: String?
    var subtitle: String?
    var description: String?
    var iconURL: String?
    var tintColor: String?
    var apps: [AltApp]
}

struct AltApp: Decodable, Sendable, Identifiable {
    var name: String
    var bundleIdentifier: String
    var developerName: String?
    var subtitle: String?
    var localizedDescription: String?
    var iconURL: String?
    var tintColor: String?
    var category: String?
    var versions: [AltVersion]
    var screenshotURLs: [String]

    var id: String { bundleIdentifier }
    var latest: AltVersion? { versions.first }

    private enum CodingKeys: String, CodingKey {
        case name, bundleIdentifier, developerName, subtitle, localizedDescription
        case iconURL, tintColor, category, versions, screenshotURLs, screenshots
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        bundleIdentifier = try c.decode(String.self, forKey: .bundleIdentifier)
        developerName = try c.decodeIfPresent(String.self, forKey: .developerName)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        localizedDescription = try c.decodeIfPresent(String.self, forKey: .localizedDescription)
        iconURL = try c.decodeIfPresent(String.self, forKey: .iconURL)
        tintColor = try c.decodeIfPresent(String.self, forKey: .tintColor)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        versions = try c.decodeIfPresent([AltVersion].self, forKey: .versions) ?? []
        if let urls = try c.decodeIfPresent([String].self, forKey: .screenshotURLs) {
            screenshotURLs = urls
        } else if let shots = try c.decodeIfPresent([ScreenshotObject].self, forKey: .screenshots) {
            screenshotURLs = shots.compactMap { $0.imageURL }
        } else {
            screenshotURLs = []
        }
    }

    private struct ScreenshotObject: Decodable {
        var imageURL: String?
    }
}

struct AltVersion: Decodable, Sendable, Identifiable {
    var version: String
    var buildVersion: String?
    var date: String?
    var downloadURL: String
    var size: Int64?
    var localizedDescription: String?
    var minOSVersion: String?

    var id: String { version + "|" + (buildVersion ?? "") + "|" + downloadURL }

    var parsedDate: Date? {
        guard let date else { return nil }
        return SourceBoxDate.parse(date)
    }
}

enum SourceBoxDate {
    static func parse(_ string: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: string) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: string) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: string) { return d }
        }
        return nil
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "尚未更新" }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "更新于 今天" }
        if cal.isDateInYesterday(date) { return "更新于 昨天" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "yyyy/M/d"
        return "更新于 " + f.string(from: date)
    }
}

// MARK: - Version comparison

enum VersionCompare {
    /// Returns .orderedAscending when lhs < rhs.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = components(lhs)
        let b = components(rhs)
        let count = max(a.numbers.count, b.numbers.count)
        for i in 0..<count {
            let x = i < a.numbers.count ? a.numbers[i] : 0
            let y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        if a.suffix == b.suffix { return .orderedSame }
        if a.suffix.isEmpty { return .orderedDescending }
        if b.suffix.isEmpty { return .orderedAscending }
        return a.suffix < b.suffix ? .orderedAscending : .orderedDescending
    }

    static func isNewer(version: String, build: String?, than installedVersion: String, installedBuild: String?) -> Bool {
        switch compare(version, installedVersion) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        case .orderedSame:
            guard let build, let installedBuild,
                  let b = Int(build), let ib = Int(installedBuild) else { return false }
            return b > ib
        }
    }

    private static func components(_ version: String) -> (numbers: [Int], suffix: String) {
        let trimmed = version.trimmingCharacters(in: .whitespaces)
        var numbers: [Int] = []
        var suffix = ""
        for part in trimmed.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = part.prefix { $0.isNumber }
            if digits.count == part.count, let n = Int(digits) {
                numbers.append(n)
            } else {
                if let n = Int(digits) { numbers.append(n) }
                suffix = String(part.dropFirst(digits.count))
                break
            }
        }
        return (numbers, suffix.lowercased())
    }
}

// MARK: - Local records

struct SourceRecord: Codable, Identifiable, Sendable {
    var id: UUID
    var urlString: String
    var isLocalFile: Bool
    var enabled: Bool
    var addedAt: Date
    var lastFetchedAt: Date?
    var lastError: String?

    var url: URL? { URL(string: urlString) }
}

struct InstalledApp: Sendable, Identifiable {
    var bundleIdentifier: String
    var name: String
    var version: String?
    var build: String?
    var folder: String?
    var origin: Origin

    var id: String { bundleIdentifier }

    enum Origin: String, Sendable {
        case zContainer
        case liveContainer
        case record

        var label: String {
            switch self {
            case .zContainer: return "zContainer"
            case .liveContainer: return "LiveContainer"
            case .record: return "本机记录"
            }
        }
    }
}

struct DispatchRecord: Codable, Sendable {
    var bundleIdentifier: String
    var version: String
    var build: String?
    var container: String
    var succeeded: Bool
    var finishedAt: Date
}

/// One app flattened across sources, ready for lists.
struct CatalogApp: Identifiable, Sendable {
    var app: AltApp
    var sourceID: UUID
    var sourceName: String
    var sourceTint: String?

    var id: String { app.bundleIdentifier }
    var latest: AltVersion? { app.latest }
}

enum AppInstallState: Equatable {
    case notInstalled
    case installed
    case updateAvailable(installedVersion: String)
    case downloading(progress: Double)
    case queued

    var buttonTitle: String {
        switch self {
        case .notInstalled: return "安装"
        case .installed: return "已安装"
        case .updateAvailable: return "更新"
        case .downloading: return "下载中"
        case .queued: return "等待中"
        }
    }

    var isActionable: Bool {
        switch self {
        case .notInstalled, .updateAvailable: return true
        default: return false
        }
    }
}

// MARK: - Formatting helpers

enum Format {
    static func bytes(_ value: Int64?) -> String {
        guard let value, value > 0 else { return "未知大小" }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }
}

extension Color {
    init(hex: String?) {
        guard let hex else {
            self = Color(red: 0.05, green: 0.49, blue: 0.53)
            return
        }
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        guard s.count == 6, Scanner(string: s).scanHexInt64(&value) else {
            self = Color(red: 0.05, green: 0.49, blue: 0.53)
            return
        }
        self = Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    static func fallbackTint(for seed: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.48, green: 0.36, blue: 1.0),
            Color(red: 0.85, green: 0.30, blue: 0.52),
            Color(red: 0.04, green: 0.55, blue: 1.0),
            Color(red: 0.65, green: 0.20, blue: 0.95),
            Color(red: 0.0, green: 0.55, blue: 0.55),
            Color(red: 0.95, green: 0.55, blue: 0.10),
        ]
        var hash = 0
        for scalar in seed.unicodeScalars { hash = (hash &* 31 &+ Int(scalar.value)) & 0x7fffffff }
        return palette[hash % palette.count]
    }
}
