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
    let capture = OutputCapture()
    var copyText: String {
        capture.copyText(fallback: [output, errors].filter { !$0.isEmpty }.joined(separator: "\n"))
    }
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
    @Published private(set) var outputRevision = 0
    @Published private(set) var metrics: HostMetrics?
    @Published private(set) var metricError = ""
    @Published private(set) var connectionMilliseconds: Int?
    @Published private(set) var probeMilliseconds: Int?
    @Published private(set) var linkState: SSHLinkState = .disconnected
    @Published private(set) var activity: SSHActivity = .idle
    var connected: Bool { linkState == .connected && client?.isConnected == true }
    var busy: Bool { activity != .idle }
    var checkingConnection: Bool { activity == .checking }
    private(set) var canAutoRecover = false
    private var commandID: UUID?
    private var commandTask: Task<Void, Never>?
    private var interactiveID: UUID?
    @Published private(set) var hostKeyChallenge: HostKeyChallenge?
    private var client: SSHClient?

    func connect(host: String, port: Int, user: String, password: String, hostPublicKey: String? = nil, authMode: String? = nil) async {
        guard !busy else { return }
        activity = .connecting
        let started = DispatchTime.now().uptimeNanoseconds
        connectionMilliseconds = nil
        probeMilliseconds = nil
        defer { activity = .idle }
        guard !host.isEmpty, (1...65535).contains(port), !user.isEmpty else {
            log += "请填写有效的主机、端口和用户名\n"
            return
        }
        let previous = client
        client = nil
        linkState = .connecting
        if let previous { Task { try? await previous.close() } }
        hostKeyChallenge = nil
        let endpoint = HostKeyStore.endpoint(host: host, port: port)
        let explicitKey = hostPublicKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let savedKey = explicitKey.isEmpty ? HostKeyStore.load(endpoint) : explicitKey
        let verifier: KnownHostValidator
        do { verifier = try KnownHostValidator(endpoint: endpoint, knownKey: savedKey) }
        catch {
            log = "服务器公钥格式无效，请检查配置"
            linkState = .disconnected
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
            let gate = DeadlineGate<Result<SSHClient, Error>>()
            let dial = Task {
                do {
                    let candidate = try await SSHClient.connect(
                        host: host, port: port, authenticationMethod: auth,
                        hostKeyValidator: validator, reconnect: .never,
                        connectTimeout: .seconds(12)
                    )
                    if !gate.finish(.success(candidate)) { try? await candidate.close() }
                } catch { gate.finish(.failure(error)) }
            }
            let timer = Task {
                do { try await Task.sleep(nanoseconds: 15_000_000_000) }
                catch { return }
                gate.finish(.failure(MySSHError.timeout))
            }
            let result = await gate.wait()
            dial.cancel(); timer.cancel()
            let newClient = try result.get()
            guard newClient.isConnected else { try? await newClient.close(); throw MySSHError.unavailable }
            client = newClient
            connectionMilliseconds = Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            linkState = .connected
            canAutoRecover = true
            if !explicitKey.isEmpty { HostKeyStore.save(explicitKey, endpoint: endpoint) }
            let identity = ObjectIdentifier(newClient)
            newClient.onDisconnect { [weak self] in
                Task { @MainActor in
                    guard let self, let current = self.client, ObjectIdentifier(current) == identity else { return }
                    self.client = nil
                    self.linkState = .disconnected
                    self.log += "\nSSH 连接已中断；命令不会自动重发\n"
                    if let id = self.commandID {
                        // Allow an already-delivered exit receipt to settle first.
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(nanoseconds: 1_000_000_000)
                            guard let self, self.commandID == id else { return }
                            self.abandonCommand("执行结果未知：连接中断，请核实服务器状态")
                        }
                    }
                }
            }
            log += "已连接 \(user)@\(host):\(port)\n"
        } catch {
            linkState = .disconnected
            client = nil
            if let challenge = verifier.challenge {
                linkState = .trustRequired
                hostKeyChallenge = challenge
                log = challenge.changed ? "服务器公钥与已保存公钥不一致，已阻止连接" : "等待首次确认服务器公钥（尚未认证）"
            } else { log += "连接失败：\(error.localizedDescription)\n" }
        }
    }

    var transcript: String {
        ([log] + records.map { record in
            ["$ " + record.command, record.copyText, record.status]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // Probe only idle transport; timeout invalidates old generation immediately.
    func validateIdleConnection() async -> Bool {
        guard !busy else { return true }
        guard connected, let current = client else {
            linkState = .disconnected
            return false
        }
        activity = .checking
        let started = DispatchTime.now().uptimeNanoseconds
        probeMilliseconds = nil
        defer { activity = .idle }
        let gate = DeadlineGate<Bool>()
        let probe = Task {
            do {
                _ = try await current.executeCommand("true", maxResponseSize: 1024)
                gate.finish(true)
            } catch is SSHClient.CommandFailed {
                gate.finish(current.isConnected)
            } catch { gate.finish(false) }
        }
        let timer = Task {
            do { try await Task.sleep(nanoseconds: 4_000_000_000) }
            catch { return }
            gate.finish(false)
        }
        let responsive = await gate.wait()
        probe.cancel(); timer.cancel()
        if responsive, client === current, connected {
            probeMilliseconds = Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            return true
        }
        if client === current {
            client = nil
            linkState = .disconnected
            log += "\nSSH 连接检查失败或超时\n"
            Task { try? await current.close() }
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

    // Reserve the operation synchronously before the editor can clear its draft.
    @discardableResult
    func startCommand(_ command: String) -> Bool {
        guard !busy, connected, let client,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        activity = .command
        let record = CommandRecord(command: command)
        records.append(record)
        if records.count > 50 { records.removeFirst(records.count - 50) }
        let i = records.count - 1
        commandID = record.id
        commandTask = Task { await runAccepted(command, client: client, record: record, index: i) }
        return true
    }

    private func runAccepted(_ command: String, client: SSHClient, record: CommandRecord, index i: Int) async {
        defer {
            if commandID == record.id { commandID = nil; commandTask = nil; activity = .idle }
        }
        guard commandID == record.id else { return }
        guard self.client === client, connected else {
            abandonCommand("命令尚未发送：连接已失效，可从历史重新填入")
            return
        }
        var out = Data(), err = Data(), stderrTail = Data()
        let receipt = ExitReceipt()
        var reportedExit: Int?
        var outClipped = false, errClipped = false
        let limit = 256 * 1024
        func append(_ buffer: ByteBuffer, to data: inout Data, clipped: inout Bool) {
            let remaining = max(0, limit - data.count)
            data.append(contentsOf: buffer.readableBytesView.prefix(remaining))
            if buffer.readableBytes > remaining { clipped = true }
        }
        func refresh() {
            guard commandID == record.id, records.indices.contains(i), records[i].id == record.id else { return }
            records[i].output = String(decoding: out, as: UTF8.self) + (outClipped ? "\n[输出超出显示上限]" : "")
            records[i].errors = String(decoding: err, as: UTF8.self) + (errClipped ? "\n[输出超出显示上限]" : "")
            outputRevision &+= 1
        }
        do {
            let stream = try await client.executeCommandStream(receipt.wrapped(command))
            var last = Date.distantPast
            for try await chunk in stream {
                guard commandID == record.id, !Task.isCancelled else { return }
                switch chunk {
                case .stdout(let buffer):
                    record.capture.append(Data(buffer.readableBytesView))
                    append(buffer, to: &out, clipped: &outClipped)
                case .stderr(let buffer):
                    record.capture.append(Data(buffer.readableBytesView))
                    stderrTail.append(contentsOf: buffer.readableBytesView)
                    let excess = max(0, stderrTail.count - ExitReceipt.tailLimit)
                    if excess > 0 {
                        append(ByteBuffer(bytes: Array(stderrTail.prefix(excess))), to: &err, clipped: &errClipped)
                        stderrTail.removeFirst(excess)
                    }
                }
                if Date().timeIntervalSince(last) > 0.15 { refresh(); last = Date() }
            }
        } catch let error as SSHClient.CommandFailed {
            reportedExit = error.exitCode
        } catch {
            guard commandID == record.id else { return }
            records[i].status = "执行结果未知：\(error.localizedDescription)；请核实，不自动重试"
            records[i].tone = 3
        }
        guard commandID == record.id else { return }
        let (remaining, confirmedExit) = receipt.extract(from: stderrTail)
        append(ByteBuffer(bytes: Array(remaining)), to: &err, clipped: &errClipped)
        if let code = reportedExit ?? confirmedExit {
            records[i].status = code == 0 ? "执行成功（退出码 0）" : "命令退出码 \(code)"
            records[i].tone = code == 0 ? 1 : 2
        } else if records[i].tone != 3 {
            records[i].status = "执行结果未知：未收到明确退出码，请核实"
            records[i].tone = 3
        }
        if self.client === client && !client.isConnected {
            self.client = nil
            linkState = .disconnected
        }
        record.capture.finish(receipt: confirmedExit.map { "\n" + receipt.token + String($0) + "\n" })
        refresh()
        records[i].elapsed = Date().timeIntervalSince(record.started)
        trimOutputCache()
    }

    private func trimOutputCache() {
        var total = records.reduce(0) { $0 + $1.capture.size }
        for record in records where total > OutputCapture.sessionBudget {
            total -= record.capture.size
            record.capture.discard()
        }
    }

    private func abandonCommand(_ message: String) {
        guard let id = commandID else { return }
        commandID = nil
        commandTask?.cancel(); commandTask = nil
        if let i = records.firstIndex(where: { $0.id == id }) {
            records[i].status = message
            records[i].tone = 3
            records[i].elapsed = Date().timeIntervalSince(records[i].started)
            records[i].capture.finish(receipt: nil)
        }
        activity = .idle
        trimOutputCache()
    }

    func refreshMetrics() async {
        guard !busy, connected, let client else { return }
        activity = .metrics
        defer { activity = .idle }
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
            let output = try await bounded(client: client, seconds: 10) {
                try await client.executeCommand(script, maxResponseSize: 4096)
            }
            let v = String(buffer: output).split(whereSeparator: { $0.isWhitespace }).compactMap { Double($0) }
            guard v.count == 3, v.allSatisfy({ $0.isFinite && (0...100).contains($0) }) else {
                metricError = "未取得有效 Linux 资源数据"; return
            }
            metrics = HostMetrics(cpu: v[0], memory: v[1], disk: v[2])
        } catch { metricError = "采集失败：\(error.localizedDescription)" }
    }

    func disconnect() async {
        guard !busy else { return }
        activity = .closing
        defer { activity = .idle }
        canAutoRecover = false
        let current = client
        client = nil
        linkState = .disconnected
        if let current { Task { try? await current.close() } }
        log += "连接已断开\n"
    }

    func stopCommand() async {
        guard activity == .command else { return }
        // Closing transport does not prove that a remote process has stopped.
        canAutoRecover = false
        let current = client
        client = nil
        linkState = .disconnected
        abandonCommand("执行结果未知：用户已中止等待，请核实远端状态")
        if let current { Task { try? await current.close() } }
        log += "\n已关闭 SSH 连接；请核实远端命令是否仍在运行\n"
    }

    func interactive(_ perform: @escaping (TTYOutput, TTYStdinWriter) async throws -> Void) async throws {
        guard connected, !busy, let client else { throw MySSHError.unavailable }
        activity = .interactive
        let id = UUID()
        interactiveID = id
        defer { if interactiveID == id { interactiveID = nil; activity = .idle } }
        try await client.withPTY(
            SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true, term: "xterm-256color",
                terminalCharacterWidth: 80, terminalRowHeight: 24,
                terminalPixelWidth: 0, terminalPixelHeight: 0,
                terminalModes: .init([.ECHO: 1])
            ), perform: perform
        )
    }

    func releaseInteractiveIfStuck() {
        guard activity == .interactive, let id = interactiveID else { return }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard interactiveID == id else { return }
            interactiveID = nil
            let old = client
            client = nil
            linkState = .disconnected
            activity = .idle
            if let old { Task { try? await old.close() } }
            log += "\n交互终端未及时关闭，已释放连接；不会重放输入\n"
        }
    }

    private func bounded<T>(client current: SSHClient, seconds: UInt64,
                            operation: @escaping () async throws -> T) async throws -> T {
        let gate = DeadlineGate<Result<T, Error>>()
        let worker = Task {
            do { gate.finish(.success(try await operation())) }
            catch { gate.finish(.failure(error)) }
        }
        let timer = Task {
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            if gate.finish(.failure(MySSHError.operationTimeout)), self.client === current {
                self.client = nil
                self.linkState = .disconnected
                Task { try? await current.close() }
            }
        }
        let result = await gate.wait()
        worker.cancel(); timer.cancel()
        return try result.get()
    }

    func fileOperation<T>(_ perform: @escaping @Sendable (SFTPClient) async throws -> T) async throws -> T {
        guard connected, !busy, let client else { throw MySSHError.unavailable }
        activity = .files
        defer { activity = .idle }
        return try await bounded(client: client, seconds: 120) {
            try await client.withSFTP(perform)
        }
    }

    func clear() { guard !busy else { return }; records.removeAll(); log = "" }
}
