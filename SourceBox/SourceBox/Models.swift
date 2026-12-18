import Foundation
import SwiftUI

// MARK: - AltSource models (tolerant decoding)
//
// Real-world AltSources vary a lot: legacy flat app format (version fields on
// the app instead of a versions array), numbers encoded as strings or vice
// versa, alias keys (bundleID, downloadUrl), entries missing optional fields.
// Decoding must never let one malformed app or version kill the whole source:
// scalar fields coerce, arrays decode lossily, and only an entry without a
// bundle identifier (app) or without version+downloadURL (version) is skipped.

/// Thrown inside tolerant decoding to skip a single unusable entry.
private enum SkipEntry: Error { case unusable }

/// Decodes String / Int / Double / Bool into a String; anything else → nil.
private struct FlexibleString: Decodable {
    var value: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = nil; return }
        if let s = try? c.decode(String.self) { value = s; return }
        if let i = try? c.decode(Int64.self) { value = String(i); return }
        if let d = try? c.decode(Double.self) {
            value = d == d.rounded() && abs(d) < 9.0e15 ? String(Int64(d)) : String(d)
            return
        }
        if let b = try? c.decode(Bool.self) { value = b ? "true" : "false"; return }
        value = nil
    }
}

/// Decodes Int / Double / numeric String into Int64; anything else → nil.
private struct FlexibleInt64: Decodable {
    var value: Int64?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = nil; return }
        if let i = try? c.decode(Int64.self) { value = i; return }
        if let d = try? c.decode(Double.self) { value = Int64(d); return }
        if let s = try? c.decode(String.self) {
            let t = s.trimmingCharacters(in: .whitespaces)
            value = Int64(t) ?? Double(t).map { Int64($0) }
            return
        }
        value = nil
    }
}

/// Consumes one arbitrary JSON value; used to advance past a skipped element.
private struct DiscardedValue: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { return }
        if (try? c.decode(Bool.self)) != nil { return }
        if (try? c.decode(Double.self)) != nil { return }
        if (try? c.decode(String.self)) != nil { return }
        if (try? c.decode([DiscardedValue].self)) != nil { return }
        if (try? c.decode([String: DiscardedValue].self)) != nil { return }
    }
}

/// Array that skips elements which fail to decode instead of failing entirely.
private struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element] = []
    var skipped: Int = 0

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                elements.append(element)
            } else {
                skipped += 1
                _ = try? container.decode(DiscardedValue.self)
            }
        }
    }
}

private extension String {
    var nonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

private extension KeyedDecodingContainer {
    /// Flexible string for a key; missing/null/wrong-type all yield nil.
    func flexibleString(forKey key: Key) -> String? {
        guard contains(key) else { return nil }
        return (try? decodeIfPresent(FlexibleString.self, forKey: key))??.value?.nonEmpty
    }

    func flexibleInt64(forKey key: Key) -> Int64? {
        guard contains(key) else { return nil }
        return (try? decodeIfPresent(FlexibleInt64.self, forKey: key))??.value
    }
}

/// Normalizes a tint value: numeric colors become "#RRGGBB".
private func normalizedTint(_ raw: String?) -> String? {
    guard let raw else { return nil }
    if raw.allSatisfy({ $0.isNumber }), let value = Int64(raw) {
        return String(format: "#%06X", value & 0xFFFFFF)
    }
    return raw
}

/// Normalizes a date string: epoch seconds/milliseconds become ISO8601.
private func normalizedDate(_ raw: String?) -> String? {
    guard let raw else { return nil }
    if raw.allSatisfy({ $0.isNumber }), let value = Double(raw), value > 0 {
        let seconds = value > 1.0e11 ? value / 1000 : value
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date(timeIntervalSince1970: seconds))
    }
    return raw
}

struct AltSource: Decodable, Sendable {
    var name: String
    var identifier: String?
    var subtitle: String?
    var description: String?
    var iconURL: String?
    var tintColor: String?
    var apps: [AltApp]
    /// App entries skipped because they were unusable (no bundle identifier).
    var skippedApps: Int = 0

    init(name: String, identifier: String? = nil, subtitle: String? = nil, description: String? = nil,
         iconURL: String? = nil, tintColor: String? = nil, apps: [AltApp], skippedApps: Int = 0) {
        self.name = name
        self.identifier = identifier
        self.subtitle = subtitle
        self.description = description
        self.iconURL = iconURL
        self.tintColor = tintColor
        self.apps = apps
        self.skippedApps = skippedApps
    }

    private enum CodingKeys: String, CodingKey {
        case name, identifier, subtitle, description, iconURL, iconUrl, tintColor, apps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identifier = c.flexibleString(forKey: .identifier)
        name = c.flexibleString(forKey: .name) ?? identifier ?? "未命名源"
        subtitle = c.flexibleString(forKey: .subtitle)
        description = c.flexibleString(forKey: .description)
        iconURL = c.flexibleString(forKey: .iconURL) ?? c.flexibleString(forKey: .iconUrl)
        tintColor = normalizedTint(c.flexibleString(forKey: .tintColor))
        if let lossy = try? c.decodeIfPresent(LossyArray<AltApp>.self, forKey: .apps) {
            apps = lossy.elements
            skippedApps = lossy.skipped
        } else {
            apps = []
            skippedApps = 0
        }
    }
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
        case name, bundleIdentifier, bundleID, bundleId
        case developerName, subtitle, localizedDescription, versionDescription
        case iconURL, iconUrl, tintColor, category, categories
        case versions, screenshotURLs, screenshots
        // Legacy flat-format fields (pre-versions-array AltSources).
        case version, buildVersion, versionDate, date, downloadURL, downloadUrl, size, minOSVersion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let bundleID = c.flexibleString(forKey: .bundleIdentifier)
            ?? c.flexibleString(forKey: .bundleID)
            ?? c.flexibleString(forKey: .bundleId) else {
            throw SkipEntry.unusable
        }
        bundleIdentifier = bundleID
        name = c.flexibleString(forKey: .name) ?? bundleID
        developerName = c.flexibleString(forKey: .developerName)
        subtitle = c.flexibleString(forKey: .subtitle)
        localizedDescription = c.flexibleString(forKey: .localizedDescription)
            ?? c.flexibleString(forKey: .versionDescription)
        iconURL = c.flexibleString(forKey: .iconURL) ?? c.flexibleString(forKey: .iconUrl)
        tintColor = normalizedTint(c.flexibleString(forKey: .tintColor))
        category = c.flexibleString(forKey: .category)
            ?? (try? c.decodeIfPresent(LossyArray<FlexibleString>.self, forKey: .categories))??.elements.first?.value?.nonEmpty

        var decodedVersions: [AltVersion] = []
        if let lossy = try? c.decodeIfPresent(LossyArray<AltVersion>.self, forKey: .versions) {
            decodedVersions = lossy.elements
        } else if let single = try? c.decodeIfPresent(AltVersion.self, forKey: .versions) {
            decodedVersions = [single]
        }
        if decodedVersions.isEmpty,
           let legacyVersion = c.flexibleString(forKey: .version),
           let legacyURL = c.flexibleString(forKey: .downloadURL) ?? c.flexibleString(forKey: .downloadUrl) {
            decodedVersions = [AltVersion(
                version: legacyVersion,
                buildVersion: c.flexibleString(forKey: .buildVersion),
                date: normalizedDate(c.flexibleString(forKey: .versionDate) ?? c.flexibleString(forKey: .date)),
                downloadURL: legacyURL,
                size: c.flexibleInt64(forKey: .size),
                localizedDescription: c.flexibleString(forKey: .versionDescription),
                minOSVersion: c.flexibleString(forKey: .minOSVersion)
            )]
        }
        versions = decodedVersions

        screenshotURLs = Self.decodeScreenshots(c, key: .screenshotURLs)
            ?? Self.decodeScreenshots(c, key: .screenshots)
            ?? []
    }

    private struct ScreenshotObject: Decodable {
        var imageURL: String?
        var url: String?

        private enum CodingKeys: String, CodingKey { case imageURL, url }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            imageURL = c.flexibleString(forKey: .imageURL)
            url = c.flexibleString(forKey: .url)
        }
    }

    private static func decodeScreenshots(_ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> [String]? {
        guard c.contains(key) else { return nil }
        if let strings = try? c.decodeIfPresent(LossyArray<FlexibleString>.self, forKey: key) {
            let urls = strings.elements.compactMap { $0.value?.nonEmpty }
            if !urls.isEmpty { return urls }
        }
        if let objects = try? c.decodeIfPresent(LossyArray<ScreenshotObject>.self, forKey: key) {
            let urls = objects.elements.compactMap { $0.imageURL ?? $0.url }
            if !urls.isEmpty { return urls }
        }
        if let single = c.flexibleString(forKey: key) {
            return [single]
        }
        return nil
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

    init(version: String, buildVersion: String?, date: String?, downloadURL: String,
         size: Int64?, localizedDescription: String?, minOSVersion: String?) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.downloadURL = downloadURL
        self.size = size
        self.localizedDescription = localizedDescription
        self.minOSVersion = minOSVersion
    }

    private enum CodingKeys: String, CodingKey {
        case version, buildVersion, date, downloadURL, downloadUrl, size
        case localizedDescription, versionDescription, minOSVersion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let versionValue = c.flexibleString(forKey: .version),
              let urlValue = c.flexibleString(forKey: .downloadURL) ?? c.flexibleString(forKey: .downloadUrl) else {
            throw SkipEntry.unusable
        }
        version = versionValue
        downloadURL = urlValue
        buildVersion = c.flexibleString(forKey: .buildVersion)
        date = normalizedDate(c.flexibleString(forKey: .date))
        size = c.flexibleInt64(forKey: .size)
        localizedDescription = c.flexibleString(forKey: .localizedDescription)
            ?? c.flexibleString(forKey: .versionDescription)
        minOSVersion = c.flexibleString(forKey: .minOSVersion)
    }
}

// MARK: - Source parsing (format classification + tolerant decode)

enum SourceParseError: Error {
    case empty
    case webpage
    case aptRepo
    case notAltSource
    case noApps

    var userMessage: String {
        switch self {
        case .empty:
            return "源返回了空内容"
        case .webpage:
            return "该地址返回的是网页，不是源数据。请填写 AltSource 的 JSON 地址（通常以 .json 结尾）"
        case .aptRepo:
            return "这是 Cydia/Sileo 源格式，盒子只支持 AltStore/SideStore 的 JSON 源"
        case .notAltSource:
            return "该地址不是 AltSource 源格式"
        case .noApps:
            return "源里没有可识别的软件条目"
        }
    }
}

enum SourceParser {
    /// Parses source data of any AltSource flavour. Classifies non-AltSource
    /// payloads (web pages, Cydia/Sileo apt repos) into specific errors.
    static func parse(_ data: Data, fallbackName: String? = nil) throws -> AltSource {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes = Data(bytes.dropFirst(3))
        }
        guard !bytes.isEmpty else { throw SourceParseError.empty }

        let head = String(decoding: bytes.prefix(4096), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("<") {
            throw SourceParseError.webpage
        }

        guard let object = try? JSONSerialization.jsonObject(with: bytes) else {
            let full = String(decoding: bytes, as: UTF8.self)
            if full.contains("Package:") && full.contains("Filename:") {
                throw SourceParseError.aptRepo
            }
            throw SourceParseError.notAltSource
        }

        let decoder = JSONDecoder()
        if object is [Any] {
            guard let lossy = try? decoder.decode(LossyArray<AltApp>.self, from: bytes),
                  !lossy.elements.isEmpty else {
                throw SourceParseError.noApps
            }
            return AltSource(name: fallbackName ?? "未命名源", apps: lossy.elements, skippedApps: lossy.skipped)
        }

        guard let dict = object as? [String: Any] else {
            throw SourceParseError.notAltSource
        }
        var payload = bytes
        if dict["apps"] == nil {
            if let inner = dict["source"] as? [String: Any], inner["apps"] != nil,
               let innerData = try? JSONSerialization.data(withJSONObject: inner) {
                payload = innerData
            } else {
                throw SourceParseError.notAltSource
            }
        }
        guard let source = try? decoder.decode(AltSource.self, from: payload) else {
            throw SourceParseError.notAltSource
        }
        guard !source.apps.isEmpty else {
            throw SourceParseError.noApps
        }
        return source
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
