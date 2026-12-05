import Foundation
@main struct ShortcutCatalogTests {
    static func main() throws {
        let name = "myssh.catalog.test." + UUID().uuidString
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        precondition(ShortcutCatalog.load(from: store).count == 6)
        let host = UUID()
        let previous = (0..<20).map { Shortcut(title: "legacy \($0)", command: "echo \($0)", hostID: host) }
        let legacy = try JSONEncoder().encode(previous)
        store.set(legacy, forKey: ShortcutCatalog.legacyKey)
        let migrated = ShortcutCatalog.load(from: store)
        precondition(migrated.count == 26 && Array(migrated.suffix(20)) == previous)
        let updated = Array(migrated.dropFirst())
        ShortcutCatalog.save(updated, to: store)
        precondition(ShortcutCatalog.load(from: store) == updated)
        precondition(store.data(forKey: ShortcutCatalog.legacyKey) == legacy)
        ShortcutCatalog.save([], to: store)
        precondition(ShortcutCatalog.load(from: store).isEmpty)
        print("PASS: stable built-ins, migration, overflow preservation, host binding, order and deletion")
    }
}
