import Foundation
import Combine
import Citadel
import NIOCore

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
    private var client: SSHClient?

    func connect(host: String, port: Int, user: String, password: String) async {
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
        do {
            // TODO: replace permissive host-key handling with TOFU fingerprint verification.
            let newClient = try await SSHClient.connect(
                host: host,
                port: port,
                authenticationMethod: .passwordBased(username: user, password: password),
                hostKeyValidator: .acceptAnything(),
                reconnect: .never
            )
            client = newClient
            connected = true
            log += "已连接 \(user)@\(host):\(port)\n"
        } catch {
            connected = false
            client = nil
            log += "连接失败：\(error.localizedDescription)\n"
        }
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
            records[i].status = "SSH 输出流正常结束"
            records[i].tone = 1
        } catch let error as SSHClient.CommandFailed {
            records[i].status = "非零退出码 \(error.exitCode)；部分操作仍可能已完成"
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

    func clear() { guard !busy else { return }; records.removeAll(); log = "" }
}
