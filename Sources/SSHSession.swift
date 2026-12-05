import Foundation
import Combine
import Citadel
import NIOCore
import NIOSSH
import Crypto

struct CommandRecord: Identifiable {
    let id = UUID()
    let command: String
    let started = Date()
    var output = ""
    var errors = ""
    var status = "正在执行"
    var tone = 0
    var elapsed: Double?
}

struct HostMetrics {
    let cpu: Double
    let memory: Double
    let disk: Double
    let timestamp = Date()
}

@MainActor
final class SSHSession: ObservableObject {
    @Published private(set) var log = ""
    @Published private(set) var records: [CommandRecord] = []
    @Published private(set) var metrics: HostMetrics?
    @Published private(set) var metricError = ""
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var checkingConnection = false
    @Published private(set) var hostKeyChallenge: HostKeyChallenge?
    private var client: SSHClient?

    func connect(host: String, port: Int, user: String, password: String, hostPublicKey: String? = nil, authMode: String? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        guard !host.isEmpty, (1...65535).contains(port), !user.isEmpty else {
            log += "请填写有效的主机、端口和用户名\n"
            return
        }
        if let previous = client {
            client = nil
            connected = false
            try? await previous.close()
        }
        hostKeyChallenge = nil
        let endpoint = HostKeyStore.endpoint(host: host, port: port)
        let explicitKey = hostPublicKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let savedKey = explicitKey.isEmpty ? HostKeyStore.load(endpoint) : explicitKey
        let verifier: KnownHostValidator
        do { verifier = try KnownHostValidator(endpoint: endpoint, knownKey: savedKey) }
        catch {
            log = "服务器公钥格式无效，请检查配置"
            return
        }
        do {
            let validator = SSHHostKeyValidator.custom(verifier)
            let auth: SSHAuthenticationMethod
            if authMode == "key" {
                if let key = try? Curve25519.Signing.PrivateKey(sshEd25519: password) {
                    auth = .ed25519(username: user, privateKey: key)
                } else {
                    auth = .rsa(username: user, privateKey: try Insecure.RSA.PrivateKey(sshRsa: password))
                }
            } else { auth = .passwordBased(username: user, password: password) }
            let newClient = try await SSHClient.connect(
                host: host,
                port: port,
                authenticationMethod: auth,
                hostKeyValidator: validator,
                reconnect: .never
            )
            client = newClient
            connected = true
            if !explicitKey.isEmpty { HostKeyStore.save(explicitKey, endpoint: endpoint) }
            let identity = ObjectIdentifier(newClient)
            newClient.onDisconnect { [weak self] in
                Task { @MainActor in
                    guard let self, let current = self.client, ObjectIdentifier(current) == identity else { return }
                    self.connected = false
                    self.log = "SSH 连接已中断，请重连；命令不会自动重发"
                }
            }
            log += "已连接 \(user)@\(host):\(port)\n"
        } catch {
            connected = false
            client = nil
            if let challenge = verifier.challenge {
                hostKeyChallenge = challenge
                log = challenge.changed ? "服务器公钥与已保存公钥不一致，已阻止连接" : "等待首次确认服务器公钥（尚未认证）"
            } else { log += "连接失败：\(error.localizedDescription)\n" }
        }
    }

    var transcript: String {
        ([log] + records.map { record in
            ["$ " + record.command, record.output, record.errors, record.status]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // Probe only an idle transport. Never replay an application command.
    func validateIdleConnection() async -> Bool {
        guard !busy else { return true }
        guard connected, let current = client, current.isConnected else {
            connected = false
            return false
        }
        busy = true
        checkingConnection = true
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
            guard let self, self.checkingConnection, self.client === current else { return }
            self.client = nil
            self.connected = false
            self.log += "\nSSH 连接检查超时，正在恢复连接\n"
            try? await current.close()
        }
        defer {
            timeout.cancel()
            checkingConnection = false
            busy = false
        }
        do {
            _ = try await current.executeCommand("true")
            if self.client === current, current.isConnected, connected { return true }
        } catch {}
        if self.client === current {
            self.client = nil
            connected = false
            try? await current.close()
            log += "\nSSH 连接检查失败，正在恢复连接\n"
        }
        return false
    }

    func trustFirstHostKey() -> Bool {
        guard !busy, let challenge = hostKeyChallenge, !challenge.changed else { return false }
        guard HostKeyStore.trustIfNew(challenge.key, endpoint: challenge.endpoint) else {
            hostKeyChallenge = nil
            log = "服务器身份记录已变化，请重新连接核对"
            return false
        }
        hostKeyChallenge = nil
        return true
    }

    func run(_ command: String) async {
        guard !busy, connected, let client, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        busy = true
        defer { busy = false }
        let record = CommandRecord(command: command)
        records.append(record)
        if records.count > 50 { records.removeFirst(records.count - 50) }
        let i = records.count - 1
        var out = Data(), err = Data()
        var outClipped = false, errClipped = false
        let limit = 256 * 1024
        func append(_ buffer: ByteBuffer, to data: inout Data, clipped: inout Bool) {
            let remaining = max(0, limit - data.count)
            data.append(contentsOf: buffer.readableBytesView.prefix(remaining))
            if buffer.readableBytes > remaining { clipped = true }
        }
        func refresh() {
            records[i].output = String(decoding: out, as: UTF8.self) + (outClipped ? "\n[输出超出显示上限]" : "")
            records[i].errors = String(decoding: err, as: UTF8.self) + (errClipped ? "\n[输出超出显示上限]" : "")
        }
        do {
            let stream = try await client.executeCommandStream(command)
            var last = Date.distantPast
            for try await chunk in stream {
                switch chunk {
                case .stdout(let buffer): append(buffer, to: &out, clipped: &outClipped)
                case .stderr(let buffer): append(buffer, to: &err, clipped: &errClipped)
                }
                if Date().timeIntervalSince(last) > 0.15 { refresh(); last = Date() }
            }
            if self.client === client, client.isConnected, connected {
                records[i].status = "命令正常结束（输出流）"
                records[i].tone = 1
            } else {
                records[i].status = "执行结果未知：连接已断开，请核实服务器状态"
                records[i].tone = 3
            }
        } catch let error as SSHClient.CommandFailed {
            let stderr = String(decoding: err, as: UTF8.self)
            switch error.exitCode {
            case 127 where stderr.localizedCaseInsensitiveContains("command not found"):
                records[i].status = "命令不存在（127）"
            case 126:
                records[i].status = "命令无法执行（126）"
            default:
                records[i].status = "命令异常退出（\(error.exitCode)）；部分操作仍可能已完成"
            }
            records[i].tone = 2
        } catch {
            records[i].status = "执行结果未知：\(error.localizedDescription)；请核实，不自动重试"
            records[i].tone = 3
        }
        refresh()
        records[i].elapsed = Date().timeIntervalSince(record.started)
    }

    func refreshMetrics() async {
        guard !busy, connected, let client else { return }
        busy = true
        defer { busy = false }
        metricError = ""
        let script = """
        export LC_ALL=C
        a=$(awk '/^cpu / {s=0; for(i=2;i<=9;i++)s+=$i; print s, $5+$6; exit}' /proc/stat)
        sleep 1
        b=$(awk '/^cpu / {s=0; for(i=2;i<=9;i++)s+=$i; print s, $5+$6; exit}' /proc/stat)
        awk -v a="$a" -v b="$b" 'BEGIN {split(a,x); split(b,y); d=y[1]-x[1]; if(d<=0)exit 1; printf "%.1f ",100*(1-(y[2]-x[2])/d)}' || exit 1
        awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2; found=1} END {if(t<=0 || !found)exit 1; printf "%.1f ",100*(1-a/t)}' /proc/meminfo || exit 1
        df -P / | awk 'NR==2 {gsub(/%/,"",$5); print $5}'
        """
        do {
            let output = try await client.executeCommand(script)
            let v = String(buffer: output).split(whereSeparator: { $0.isWhitespace }).compactMap { Double($0) }
            guard v.count == 3, v.allSatisfy({ $0.isFinite && (0...100).contains($0) }) else {
                metricError = "未取得有效 Linux 资源数据"; return
            }
            metrics = HostMetrics(cpu: v[0], memory: v[1], disk: v[2])
        } catch { metricError = "采集失败：\(error.localizedDescription)" }
    }

    func disconnect() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        try? await client?.close()
        client = nil
        connected = false
        log += "连接已断开\n"
    }

    func stopCommand() async {
        guard busy, !checkingConnection, let current = client else { return }
        // Closing transport does not prove that a remote process has stopped.
        client = nil
        connected = false
        try? await current.close()
        log = "已关闭 SSH 连接；请核实远端命令是否仍在运行"
    }

    func interactive(_ perform: @escaping (TTYOutput, TTYStdinWriter) async throws -> Void) async throws {
        guard connected, !busy, let client else { throw MySSHError.unavailable }
        busy = true
        defer { busy = false }
        try await client.withPTY(
            SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true, term: "xterm-256color",
                terminalCharacterWidth: 80, terminalRowHeight: 24,
                terminalPixelWidth: 0, terminalPixelHeight: 0,
                terminalModes: .init([.ECHO: 1])
            ), perform: perform
        )
    }

    func fileOperation<T>(_ perform: @escaping @Sendable (SFTPClient) async throws -> T) async throws -> T {
        guard connected, !busy, let client else { throw MySSHError.unavailable }
        busy = true
        defer { busy = false }
        return try await client.withSFTP(perform)
    }

    func clear() { guard !busy else { return }; records.removeAll(); log = "" }
}
