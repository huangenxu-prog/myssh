import Foundation

struct Shortcut: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var command: String
    var hostID: UUID? = nil
}

enum ShortcutCatalog {
    static let limit = 18
    static let key = "myssh.shortcuts.v3"
    static let legacyKey = "myssh.shortcuts.v2"
    static let defaults: [Shortcut] = [
        Shortcut(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, title: "内存状态", command: "free -h"),
        Shortcut(id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!, title: "磁盘空间", command: "df -h"),
        Shortcut(id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!, title: "系统负载", command: "uptime"),
        Shortcut(id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!, title: "容器状态", command: "docker ps"),
        Shortcut(id: UUID(uuidString: "00000000-0000-4000-8000-000000000005")!, title: "异常服务", command: "systemctl --failed"),
        Shortcut(id: UUID(uuidString: "00000000-0000-4000-8000-000000000006")!, title: "监听端口", command: "ss -lntp")
    ]
    static func load(from store: UserDefaults = .standard) -> [Shortcut] {
        let decoder = JSONDecoder()
        if let data = store.data(forKey: key), let saved = try? decoder.decode([Shortcut].self, from: data) { return saved }
        let previous = store.data(forKey: legacyKey).flatMap { try? decoder.decode([Shortcut].self, from: $0) } ?? []
        // Keep legacy entries and their host bindings, even if over the new limit.
        return defaults + previous
    }
    static func save(_ items: [Shortcut], to store: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(items) { store.set(data, forKey: key) }
    }
}
