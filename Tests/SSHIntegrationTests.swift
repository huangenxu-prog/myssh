import Foundation
import Citadel
import NIOCore
import Crypto

enum IntegrationFailure: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case .failed(let message): return message } }
}

@main
struct SSHIntegrationTests {
    @MainActor static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let keyPath = env["MYSSH_TEST_KEY"],
              let hostKeyPath = env["MYSSH_TEST_HOST_KEY"],
              let user = env["MYSSH_TEST_USER"],
              let rawPort = env["MYSSH_TEST_PORT"], let port = Int(rawPort),
              let scratch = env["MYSSH_TEST_DIR"] else { throw IntegrationFailure.failed("Missing disposable SSH fixture") }
        let key = try String(contentsOfFile: keyPath, encoding: .utf8)
        let hostKey = try String(contentsOfFile: hostKeyPath, encoding: .utf8)
        func expect(_ condition: Bool, _ message: String) throws {
            if !condition { throw IntegrationFailure.failed(message) }
            print("PASS: \(message)")
        }
        func dial(_ session: SSHSession, pin: String? = nil) async {
            await session.connect(host: "127.0.0.1", port: port, user: user,
                                  password: key, hostPublicKey: pin, authMode: "key")
        }
        func settled(_ session: SSHSession, seconds: Double = 30) async throws {
            let deadline = Date().addingTimeInterval(seconds)
            while session.busy && Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
            if session.busy { throw IntegrationFailure.failed("SSH activity did not settle") }
        }
        func run(_ session: SSHSession, _ command: String) async throws -> CommandRecord {
            guard session.startCommand(command) else { throw IntegrationFailure.failed("Command not admitted") }
            try await settled(session)
            guard let record = session.records.last else { throw IntegrationFailure.failed("No command record") }
            return record
        }
        let endpoint = HostKeyStore.endpoint(host: "127.0.0.1", port: port)
        UserDefaults.standard.removeObject(forKey: "myssh.knownHost.v1." + endpoint)
        let first = SSHSession()
        await dial(first)
        try expect(!first.connected && first.hostKeyChallenge != nil, "unknown host rejected before trust")
        try expect(first.trustFirstHostKey(), "first-use host trust")
        await dial(first)
        try expect(first.connected, "real OpenSSH public-key login: \(first.log)")
        let alive = await first.validateIdleConnection()
        try expect(alive, "live connection probe")
        try expect(first.connectionMilliseconds != nil && first.probeMilliseconds != nil, "successful login and SSH command RTT are recorded")
        let second = SSHSession()
        await dial(second, pin: hostKey)
        try expect(second.connected, "second independent session")
        let script = "cat <<'END'\n中文 '$HOME'\nEND\nprintf 'normal stderr' >&2"
        let ok = try await run(first, script)
        try expect(ok.tone == 1 && ok.output == "中文 '$HOME'\n" && ok.errors == "normal stderr", "remote multiline and exact exit-zero receipt")
        let fail = try await run(first, "printf fail; exit 7")
        try expect(fail.tone == 2 && fail.status.contains("7") && fail.output == "fail", "remote exit 7 preserves output")
        let long = try await run(first, "head -c 1048576 /dev/zero | tr '\\000' x")
        try expect(long.tone == 1 && long.copyText.utf8.count == 1_048_576 && long.output.contains("显示上限"), "1 MiB output copy is complete")
        try expect(first.startCommand("sleep 1; printf first"), "first command accepted")
        try expect(!first.startCommand("printf duplicate"), "duplicate concurrent submission rejected")
        let other = try await run(second, "printf second")
        try await settled(first)
        try expect(other.output == "second" && first.records.last?.output == "first", "two concurrent sessions isolated")
        let file = scratch + "/sftp-payload"
        let payload = Data((0..<100_000).map { UInt8($0 % 251) })
        try await second.fileOperation { sftp in
            let flags = SFTPOpenFileFlags(rawValue: 0x2a)
            try await sftp.withFile(filePath: file, flags: flags) { handle in
                for start in stride(from: 0, to: payload.count, by: 32_000) {
                    let end = min(start + 32_000, payload.count)
                    try await handle.write(ByteBuffer(bytes: Array(payload[start..<end])), at: UInt64(start))
                }
            }
            let attrs = try await sftp.getAttributes(at: file)
            guard attrs.size == UInt64(payload.count) else { throw IntegrationFailure.failed("SFTP size mismatch") }
            let received = try await sftp.withFile(filePath: file, flags: .read) { handle in
                var bytes = Data()
                while bytes.count < payload.count {
                    let buffer = try await handle.read(from: UInt64(bytes.count), length: UInt32(min(32_000, payload.count - bytes.count)))
                    guard buffer.readableBytes > 0 else { throw IntegrationFailure.failed("Unexpected SFTP EOF") }
                    bytes.append(contentsOf: buffer.readableBytesView)
                }
                return bytes
            }
            guard SHA256.hash(data: received) == SHA256.hash(data: payload) else { throw IntegrationFailure.failed("SFTP digest mismatch") }
            try await sftp.remove(at: file)
        }
        try expect(true, "real SFTP chunked byte round trip")
        await first.disconnect()
        try expect(!first.connected && !first.canAutoRecover, "explicit disconnect disables recovery")
        await dial(first, pin: hostKey)
        try expect(first.connected, "new connection established")
        let after = try await run(first, "printf restored")
        try expect(after.output == "restored" && after.tone == 1, "post-reconnect command round trip")
        try expect(first.startCommand("sleep 15"), "long command accepted")
        try await Task.sleep(nanoseconds: 300_000_000)
        await first.stopCommand()
        try expect(!first.busy && !first.connected && first.records.last?.tone == 3, "stop releases activity; remote outcome unknown")
        let unaffected = try await run(second, "printf still-alive")
        try expect(unaffected.output == "still-alive", "stopping one connection does not affect another")
        await second.disconnect()
        UserDefaults.standard.removeObject(forKey: "myssh.knownHost.v1." + endpoint)
        print("ALL SSH INTEGRATION CHECKS PASSED")
    }
}
