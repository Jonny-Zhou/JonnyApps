import Foundation

/// 一条 App ID 注册记录：某个 App 在某天签名注册时占用的 App ID。
/// 占用数 = 1（主 App）+ 扩展数；注册 7 天后到期释放。
/// 注意：删除 App 不会释放 App ID，只有到期才会。
struct Registration: Identifiable, Codable, Equatable {
    var id: UUID
    var appName: String
    var bundleID: String
    var extensionCount: Int
    var registeredAt: Date
    var note: String

    init(id: UUID = UUID(), appName: String, bundleID: String, extensionCount: Int, registeredAt: Date, note: String = "") {
        self.id = id
        self.appName = appName
        self.bundleID = bundleID
        self.extensionCount = extensionCount
        self.registeredAt = registeredAt
        self.note = note
    }

    /// 占用的 App ID 数：主 App 1 个 + 每个扩展 1 个。
    var cost: Int { 1 + max(0, extensionCount) }

    /// 到期释放时间：注册后 7 天。
    var expiresAt: Date { registeredAt.addingTimeInterval(7 * 24 * 3600) }

    func isActive(at now: Date) -> Bool { now < expiresAt }

    /// 7 天窗口已消耗比例 0...1。
    func consumedFraction(at now: Date) -> Double {
        let total = 7.0 * 24 * 3600
        let elapsed = now.timeIntervalSince(registeredAt)
        return min(1, max(0, elapsed / total))
    }
}

/// 一次释放事件：某时刻有若干 App ID 到期空出来。
struct FreeingEvent: Identifiable {
    var id: Date { date }
    var date: Date
    var slots: Int
    var names: [String]
}

enum Format {
    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日"
        return f
    }()

    static func dateTime(_ date: Date) -> String { dateTimeFormatter.string(from: date) }
    static func date(_ date: Date) -> String { dateFormatter.string(from: date) }

    /// 距离到期还剩多久的中文描述。
    static func countdown(to expiry: Date, now: Date) -> String {
        let interval = expiry.timeIntervalSince(now)
        if interval <= 0 { return "已释放" }
        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return "还剩 \(days) 天 \(hours) 小时" }
        if hours > 0 { return "还剩 \(hours) 小时 \(minutes) 分" }
        return "还剩 \(max(1, minutes)) 分钟"
    }

    static func fileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
