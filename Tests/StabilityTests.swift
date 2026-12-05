import Foundation

@main
struct StabilityTests {
    static func main() async throws {
        let cases: [(String, Int32, String, String)] = [
            ("printf '%s' \"hello world\"", 0, "hello world", ""),
            ("printf 'one\\ntwo\\n'\nprintf 'warning' >&2\nexit 7", 7, "one\ntwo\n", "warning"),
            ("cat <<'END'\n$HOME 'quoted' 中文\nEND", 0, "$HOME 'quoted' 中文\n", ""),
            ("exec /bin/sh -c 'exit 23'", 23, "", ""),
            ("printf 'normal stderr\\n' >&2", 0, "", "normal stderr\n"),
            ("false", 1, "", "")
        ]
        for (script, status, expectedOut, expectedErr) in cases {
            let receipt = ExitReceipt()
            let p = Process(), out = Pipe(), err = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", receipt.wrapped(script)]
            p.environment = ["SHELL": "/bin/sh", "PATH": "/usr/bin:/bin"]
            p.standardOutput = out; p.standardError = err
            try p.run(); p.waitUntilExit()
            let (stderr, code) = receipt.extract(from: err.fileHandleForReading.readDataToEndOfFile())
            precondition(p.terminationStatus == status && code == Int(status))
            precondition(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == expectedOut)
            precondition(String(decoding: stderr, as: UTF8.self) == expectedErr)
        }
        let receipt = ExitReceipt()
        precondition(receipt.extract(from: Data("missing receipt".utf8)).1 == nil)
        precondition(receipt.extract(from: Data(("\n" + receipt.token + "999\n").utf8)).1 == nil)
        precondition(RecoveryPolicy.delays == [0, 1, 2, 4, 8, 15, 30])
        await gateTests()
        let cache = OutputCapture()
        let large = String(repeating: "x", count: 300_000)
        let marker = "\n" + receipt.token + "0\n"
        cache.append(Data(large.utf8))
        cache.append(Data(("中文" + marker).utf8))
        cache.finish(receipt: marker)
        precondition(cache.copyText(fallback: "") == large + "中文")
        cache.discard()
        precondition(cache.copyText(fallback: "preview").hasPrefix("preview"))
        let limited = OutputCapture()
        limited.append(Data(repeating: 65, count: OutputCapture.maxBytes + 1))
        limited.finish(receipt: nil)
        precondition(limited.size == OutputCapture.maxBytes && limited.truncated)
        precondition(limited.copyText(fallback: "").contains("16 MiB"))
        print("PASS: shell receipts, missing/invalid receipt, recovery policy, deadline first-winner, full output and truncation")
    }
    @MainActor static func gateTests() async {
        let gate = DeadlineGate<Bool>()
        let task = Task { gate.finish(false) }
        let value = await gate.wait()
        precondition(value == false)
        precondition(!gate.finish(true))
        _ = await task.value
        let early = DeadlineGate<Int>()
        precondition(early.finish(7))
        let n = await early.wait()
        precondition(n == 7)
    }
}
