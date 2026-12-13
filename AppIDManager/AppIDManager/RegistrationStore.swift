import Foundation

/// App ID 注册记录的本地存储：Codable JSON 存在 Documents。
@MainActor
final class RegistrationStore: ObservableObject {
    @Published private(set) var registrations: [Registration] = []

    private let fileURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        fileURL = docs.appendingPathComponent("registrations.json")
        load()
    }

    // MARK: - 增删改

    func add(_ registration: Registration) {
        registrations.append(registration)
        save()
    }

    func update(_ registration: Registration) {
        guard let index = registrations.firstIndex(where: { $0.id == registration.id }) else { return }
        registrations[index] = registration
        save()
    }

    func delete(_ registration: Registration) {
        registrations.removeAll { $0.id == registration.id }
        save()
    }

    func deleteAll() {
        registrations = []
        save()
    }

    // MARK: - 统计

    func activeRegistrations(at now: Date) -> [Registration] {
        registrations.filter { $0.isActive(at: now) }.sorted { $0.expiresAt < $1.expiresAt }
    }

    func expiredRegistrations(at now: Date) -> [Registration] {
        registrations.filter { !$0.isActive(at: now) }.sorted { $0.expiresAt > $1.expiresAt }
    }

    func usedSlots(at now: Date) -> Int {
        activeRegistrations(at: now).reduce(0) { $0 + $1.cost }
    }

    /// 未来的释放事件（按时间升序，同一时刻合并）。
    func freeingEvents(at now: Date) -> [FreeingEvent] {
        var byDate: [Date: FreeingEvent] = [:]
        for reg in activeRegistrations(at: now) {
            if var event = byDate[reg.expiresAt] {
                event.slots += reg.cost
                event.names.append(reg.appName)
                byDate[reg.expiresAt] = event
            } else {
                byDate[reg.expiresAt] = FreeingEvent(date: reg.expiresAt, slots: reg.cost, names: [reg.appName])
            }
        }
        return byDate.values.sorted { $0.date < $1.date }
    }

    /// 模拟注册一个占用 cost 个 App ID 的应用：现在能否装下；不能的话最早何时能。
    func simulate(cost: Int, limit: Int, at now: Date) -> (fitsNow: Bool, earliest: Date?) {
        if cost > limit { return (false, nil) }
        let remaining = limit - usedSlots(at: now)
        if cost <= remaining { return (true, now) }
        var freed = 0
        for event in freeingEvents(at: now) {
            freed += event.slots
            if remaining + freed >= cost {
                return (false, event.date)
            }
        }
        return (false, nil)
    }

    // MARK: - 持久化

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([Registration].self, from: data) {
            registrations = decoded
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(registrations) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
