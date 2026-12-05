import Foundation

// UI-facing connection and operation state are separate: a transport can drop
// while an operation is still unwinding.
enum SSHLinkState: Equatable {
    case disconnected, connecting, connected, trustRequired
}

enum SSHActivity: Equatable {
    case idle, connecting, checking, command, metrics, closing, interactive, files
}

// MainActor ownership means a timeout and a late response cannot both win.
// Do not use a structured task group here: it waits for cancelled children.
@MainActor
final class DeadlineGate<Value> {
    private var result: Value?
    private var continuation: CheckedContinuation<Value, Never>?
    @discardableResult
    func finish(_ value: Value) -> Bool {
        guard result == nil else { return false }
        result = value
        continuation?.resume(returning: value)
        continuation = nil
        return true
    }
    func wait() async -> Value {
        if let result { return result }
        return await withCheckedContinuation { continuation = $0 }
    }
}

enum RecoveryPolicy {
    static let delays: [UInt64] = [0, 1, 2, 4, 8, 15, 30]
}

// A unique receipt on stderr confirms exit 0 even when the SSH library only
// exposes nonzero exit statuses. The user's script runs in its own login
// shell executable (not a login session); no script is replayed.
struct ExitReceipt {
    let token: String
    init(id: UUID = UUID()) { token = "__MYSSH_EXIT_" + id.uuidString + "__:" }
    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    func wrapped(_ command: String) -> String {
        let body = "\"\(dollarShell)\" -c " + Self.quote(command) +
            "; status=$?; printf '\\n%s%d\\n' " + Self.quote(token) +
            " \"$status\" >&2; exit \"$status\""
        return "/bin/sh -c " + Self.quote(body)
    }
    private var dollarShell: String { "${SHELL:-/bin/sh}" }
    // Hold a short stderr suffix so receipt bytes never enter the visible log.
    static let tailLimit = 128
    func extract(from tail: Data) -> (Data, Int?) {
        let marker = Data(("\n" + token).utf8)
        guard let range = tail.range(of: marker, options: .backwards),
              tail.last == 10,
              let status = Int(String(decoding: tail[range.upperBound..<tail.index(before: tail.endIndex)], as: UTF8.self)),
              (0...255).contains(status) else { return (tail, nil) }
        return (Data(tail[..<range.lowerBound]), status)
    }
}
