import Foundation

// A private, bounded, disposable per-command cache. The on-screen preview
// remains small; copying reads the larger cache in SSH delivery order.
final class OutputCapture {
    static let maxBytes = 16 * 1024 * 1024
    static let sessionBudget = 32 * 1024 * 1024
    private let url: URL
    private var handle: FileHandle?
    private(set) var size = 0
    private(set) var truncated = false
    private(set) var unavailable = false
    private var receipt: String?
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("myssh-output-" + UUID().uuidString)
        do {
            try Data().write(to: url, options: .atomic)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
            #endif
            handle = try FileHandle(forWritingTo: url)
        } catch { unavailable = true }
    }
    func append(_ bytes: Data) {
        guard !unavailable, let handle else { return }
        let room = max(0, Self.maxBytes - size)
        let part = Data(bytes.prefix(room))
        if part.count < bytes.count { truncated = true }
        guard !part.isEmpty else { return }
        do { try handle.write(contentsOf: part); size += part.count }
        catch { unavailable = true; close() }
    }
    func finish(receipt: String?) { self.receipt = receipt; close() }
    private func close() { try? handle?.close(); handle = nil }
    func discard() {
        close(); try? FileManager.default.removeItem(at: url)
        unavailable = true; size = 0
    }
    func copyText(fallback: String) -> String {
        guard !unavailable, let data = try? Data(contentsOf: url) else {
            return fallback + "\n[完整输出缓存不可用；仅保留屏幕预览]"
        }
        var text = String(decoding: data, as: UTF8.self)
        if let receipt, let range = text.range(of: receipt, options: .backwards) {
            text.removeSubrange(range)
        }
        if truncated { text += "\n[输出超过 16 MiB 缓存上限，后续内容未保存]" }
        return text
    }
    deinit { close(); try? FileManager.default.removeItem(at: url) }
    static func purgeAbandonedFiles() {
        let folder = FileManager.default.temporaryDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix("myssh-output-") {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
