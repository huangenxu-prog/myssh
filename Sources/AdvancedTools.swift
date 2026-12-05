import SwiftUI
import Citadel
import NIOCore
import SwiftTerm
import UniformTypeIdentifiers
import Crypto
import UIKit

enum MySSHError: LocalizedError {
    case unavailable, oversized, invalidName, invalidText, timeout, operationTimeout, incompleteTransfer
    var errorDescription: String? {
        switch self {
        case .unavailable: return "连接不可用或正在忙碌"
        case .timeout: return "SSH 连接超时"
        case .operationTimeout: return "操作超时，远端结果未知，请核实后再试"
        case .incompleteTransfer: return "文件传输完整性校验失败，请核实远端文件"
        case .oversized: return "文件超过 5 MB 或大小未知"
        case .invalidName: return "文件名不合法"
        case .invalidText: return "不是 UTF-8 文本"
        }
    }
}

private final class SafeTerminalView: TerminalView {
    var pasteHandler: ((String) -> Void)?
    @objc override func paste(_ sender: Any?) {
        if let text = UIPasteboard.general.string, !text.isEmpty {
            pasteHandler?(text)
        }
    }
}

@MainActor
private final class PTYModel: NSObject, ObservableObject, TerminalViewDelegate {
    private enum Input { case bytes([UInt8]), resize(Int, Int) }
    @Published var status = "正在建立交互终端"
    @Published var pendingPaste: String?
    let terminal = SafeTerminalView(frame: .zero, font: nil)
    private var task: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private var input: AsyncStream<Input>.Continuation?
    private var generation = UUID()
    private var pendingSize = (80, 24)
    override init() {
        super.init()
        terminal.terminalDelegate = self
        terminal.pasteHandler = { [weak self] text in self?.preparePaste(text) }
    }
    func start(_ session: SSHSession) {
        guard task == nil else { return }
        let id = UUID()
        generation = id
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == id {
                    self.input?.finish(); self.input = nil
                    self.writeTask?.cancel(); self.writeTask = nil
                    self.task = nil
                }
            }
            do {
                try await session.interactive { inbound, outbound in
                    guard self.generation == id, !Task.isCancelled else { return }
                    let (queue, continuation) = AsyncStream<Input>.makeStream(bufferingPolicy: .bufferingOldest(256))
                    self.input = continuation
                    self.status = "交互终端已连接"
                    continuation.yield(.resize(self.pendingSize.0, self.pendingSize.1))
                    self.writeTask = Task { [weak self] in
                        for await item in queue {
                            guard let self, self.generation == id, !Task.isCancelled else { return }
                            do {
                                switch item {
                                case .bytes(let bytes):
                                    try await outbound.write(ByteBuffer(bytes: bytes))
                                case .resize(let cols, let rows):
                                    try await outbound.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
                                }
                            } catch {
                                self.status = "发送失败：\(error.localizedDescription)"
                                self.input?.finish()
                                self.input = nil
                                return
                            }
                        }
                    }
                    for try await event in inbound {
                        guard self.generation == id, !Task.isCancelled else { break }
                        switch event {
                        case .stdout(let b), .stderr(let b):
                            self.terminal.feed(byteArray: Array(b.readableBytesView)[...])
                        }
                    }
                }
                if self.generation == id { self.status = "交互终端已结束" }
            } catch {
                if self.generation == id { self.status = "交互终端：\(error.localizedDescription)" }
            }
        }
    }
    func stop(_ session: SSHSession) {
        generation = UUID()
        input?.finish(); input = nil
        writeTask?.cancel(); writeTask = nil
        task?.cancel(); task = nil
        pendingPaste = nil
        session.releaseInteractiveIfStuck()
    }
    private func enqueue(_ value: Input) {
        guard let input else { status = "交互终端尚未就绪"; return }
        if case .dropped = input.yield(value) { status = "发送队列已满，本次输入未发送" }
    }
    func sendBytes(_ bytes: [UInt8]) { enqueue(.bytes(bytes)) }
    private func preparePaste(_ text: String) {
        guard text.utf8.count <= 1024 * 1024 else { status = "单次交互粘贴超过 1 MiB，请分批粘贴"; return }
        if text.contains("\n") || text.contains("\r") { pendingPaste = text }
        else { pasteConfirmed(text) }
    }
    func pasteConfirmed(_ text: String) {
        pendingPaste = nil
        var bytes = Array(text.utf8)
        if terminal.getTerminal().bracketedPasteMode {
            bytes = Array("\u{1b}[200~".utf8) + bytes + Array("\u{1b}[201~".utf8)
        }
        sendBytes(bytes)
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        pendingSize = (max(1, newCols), max(1, newRows))
        if input != nil { enqueue(.resize(pendingSize.0, pendingSize.1)) }
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sendBytes(Array(data)) }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String:String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {} // no remote clipboard writes
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private struct PTYCanvas: UIViewRepresentable {
    let model: PTYModel
    func makeUIView(context: Context) -> TerminalView { model.terminal }
    func updateUIView(_ uiView: TerminalView, context: Context) {}
}

struct PTYScreen: View {
    @ObservedObject var session: SSHSession
    let host: String
    @StateObject private var model = PTYModel()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 6) {
                Text(model.status).font(.caption).foregroundStyle(.secondary)
                PTYCanvas(model: model)
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(["Ctrl+C","Tab","Esc","↑","↓","←","→","Ctrl+D"], id: \.self) { key in
                            Button(key) {
                                let values: [String:[UInt8]] = ["Ctrl+C":[3],"Tab":[9],"Esc":[27],"↑":[27,91,65],"↓":[27,91,66],"←":[27,91,68],"→":[27,91,67],"Ctrl+D":[4]]
                                model.sendBytes(values[key] ?? [])
                            }.buttonStyle(.bordered)
                        }
                    }.padding(.horizontal)
                }
            }.navigationTitle(host + " · PTY").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { model.stop(session); dismiss() } } }
                .confirmationDialog("粘贴多行命令？", isPresented: Binding(
                    get: { model.pendingPaste != nil },
                    set: { if !$0 { model.pendingPaste = nil } }
                ), titleVisibility: .visible, presenting: model.pendingPaste) { text in
                    Button("确认粘贴") { model.pasteConfirmed(text) }
                    Button("取消", role: .cancel) { model.pendingPaste = nil }
                } message: { _ in Text("交互终端可能直接执行多行输入，请确认。") }
        }.task { model.start(session) }.onDisappear { model.stop(session) }
            .onChange(of: session.linkState) { _, state in
                if state == .disconnected {
                    model.stop(session)
                    model.status = "连接已断开，请关闭交互终端后重连"
                }
            }
    }
}

private struct RemoteEntry: Identifiable {
    let name: String
    let detail: String
    var id: String { name }
    var directory: Bool { detail.hasPrefix("d") }
    var regular: Bool { detail.hasPrefix("-") }
}

private struct RemoteDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct RemoteFiles: View {
    @ObservedObject var session: SSHSession
    let host: String
    @Environment(\.dismiss) private var dismiss
    @State private var path = "."
    @State private var entries: [RemoteEntry] = []
    @State private var error = ""
    @State private var working = false
    @State private var showImport = false
    @State private var showExport = false
    @State private var exportFile = RemoteDocument(data: Data())
    @State private var exportName = "file"
    @State private var editing: RemoteEntry?
    @State private var contents = ""
    @State private var newName = ""
    @State private var pending: RemoteEntry?
    @State private var renaming = false
    @State private var deleting = false
    @State private var creating = false
    @State private var showSave = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Button { load(path == "/" ? "/" : (path as NSString).deletingLastPathComponent) } label: { Image(systemName: "arrow.up") }.disabled(working || path == "/")
                        Text(path).font(.caption.monospaced()).lineLimit(2)
                        Spacer()
                        if working { ProgressView() }
                    }
                    if !error.isEmpty { Text(error).foregroundStyle(.orange).font(.caption) }
                }
                ForEach(entries) { entry in
                    HStack {
                        Button {
                            if entry.directory { load(join(entry.name)) }
                            else if entry.regular { download(entry, preview: true) }
                        } label: {
                            Label(entry.name, systemImage: entry.directory ? "folder" : "doc").foregroundStyle(.primary)
                        }.buttonStyle(.plain).disabled(working || (!entry.directory && !entry.regular))
                        Spacer()
                        Menu {
                            if entry.regular {
                                Button("下载") { download(entry, preview: false) }
                            }
                            Button("重命名") { pending = entry; newName = entry.name; renaming = true }
                            Button("删除", role: .destructive) { pending = entry; deleting = true }
                        } label: { Image(systemName: "ellipsis.circle") }.disabled(working)
                    }
                }
            }.navigationTitle(host + " · 文件").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(working) }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { load(path) } label: { Image(systemName: "arrow.clockwise") }.disabled(working)
                        Menu {
                            Button("上传文件") { showImport = true }
                            Button("新建目录") { newName = ""; creating = true }
                        } label: { Image(systemName: "plus") }.disabled(working)
                    }
                }
                .interactiveDismissDisabled(working)
                .fileImporter(isPresented: $showImport, allowedContentTypes: [.data]) { result in
                    do {
                        let url = try result.get()
                        let accessing = url.startAccessingSecurityScopedResource()
                        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
                        guard size <= 5 * 1024 * 1024 else { throw MySSHError.oversized }
                        let data = try Data(contentsOf: url)
                        try upload(data, name: url.lastPathComponent)
                    } catch { self.error = error.localizedDescription }
                }
                .fileExporter(isPresented: $showExport, document: exportFile, contentType: .data, defaultFilename: exportName) { result in
                    if case .failure(let e) = result { error = e.localizedDescription }
                }
                .sheet(item: $editing) { entry in
                    NavigationStack {
                        VStack {
                            TextEditor(text: $contents).font(.system(.body, design: .monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never)
                            Text("为避免覆盖原文件，编辑后另存为新文件。").font(.caption).foregroundStyle(.secondary)
                        }.navigationTitle(entry.name).navigationBarTitleDisplayMode(.inline).toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("关闭") { editing = nil } }
                            ToolbarItem(placement: .confirmationAction) { Button("另存为") { newName = entry.name + ".edited"; showSave = true } }
                        }.alert("另存为", isPresented: $showSave) {
                            TextField("新文件名", text: $newName)
                            Button("保存") {
                                let data = Data(contents.utf8)
                                do { try upload(data, name: newName); editing = nil } catch { self.error = error.localizedDescription; editing = nil }
                            }
                            Button("取消", role: .cancel) {}
                        }
                    }
                }
                .alert("重命名", isPresented: $renaming) {
                    TextField("新名称", text: $newName)
                    Button("确定") {
                        guard let entry = pending, valid(newName) else { error = "文件名不合法"; return }
                        let old = join(entry.name), new = join(newName)
                        guard !entries.contains(where: { $0.name == newName }) else { error = "目标已存在"; return }
                        operation { try await $0.rename(at: old, to: new) }
                    }
                    Button("取消", role: .cancel) {}
                }
                .alert("新建目录", isPresented: $creating) {
                    TextField("目录名称", text: $newName)
                    Button("创建") {
                        guard valid(newName) else { error = "目录名不合法"; return }
                        let destination = join(newName)
                        operation { try await $0.createDirectory(atPath: destination) }
                    }
                    Button("取消", role: .cancel) {}
                }
                .confirmationDialog("确认删除？目录仅在为空时删除。", isPresented: $deleting, titleVisibility: .visible) {
                    Button("删除", role: .destructive) {
                        guard let item = pending else { return }
                        let target = join(item.name)
                        operation { if item.directory { try await $0.rmdir(at: target) } else { try await $0.remove(at: target) } }
                    }
                }
        }.onAppear { if entries.isEmpty { load(path) } }
    }
    private func valid(_ name: String) -> Bool { !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0") }
    private func join(_ name: String) -> String { (path as NSString).appendingPathComponent(name) }
    private func load(_ target: String) {
        guard !working else { return }
        working = true; error = ""
        Task {
            defer { working = false }
            do {
                let result = try await session.fileOperation { client in
                    let resolved = try await client.getRealPath(atPath: target.isEmpty ? "/" : target)
                    let list = try await client.listDirectory(atPath: resolved)
                    let items = list.flatMap(\.components).filter { $0.filename != "." && $0.filename != ".." && !$0.filename.contains("/") }
                        .map { RemoteEntry(name: $0.filename, detail: $0.longname) }
                    return (resolved, items)
                }
                path = result.0
                entries = result.1.sorted { $0.directory != $1.directory ? $0.directory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func operation(_ body: @escaping @Sendable (SFTPClient) async throws -> Void) {
        guard !working else { return }
        working = true; error = ""
        Task {
            do { try await session.fileOperation(body); working = false; load(path) }
            catch { self.error = error.localizedDescription; working = false }
        }
    }
    private func download(_ entry: RemoteEntry, preview: Bool) {
        guard !working else { return }
        let target = join(entry.name)
        working = true; error = ""
        Task {
            defer { working = false }
            do {
                let data = try await session.fileOperation { sftp in
                    let attrs = try await sftp.getAttributes(at: target)
                    guard let size = attrs.size, size <= 5 * 1024 * 1024 else { throw MySSHError.oversized }
                    return try await sftp.withFile(filePath: target, flags: .read) { file in
                        var data = Data()
                        while data.count < Int(size) {
                            let b = try await file.read(from: UInt64(data.count), length: UInt32(min(32000, Int(size) - data.count)))
                            guard b.readableBytes > 0, b.readableBytes <= Int(size) - data.count else { throw MySSHError.incompleteTransfer }
                            data.append(contentsOf: b.readableBytesView)
                        }
                        guard data.count == Int(size) else { throw MySSHError.incompleteTransfer }
                        let after = try await sftp.getAttributes(at: target)
                        guard after.size == size else { throw MySSHError.incompleteTransfer }
                        return data
                    }
                }
                if preview, let text = String(data: data, encoding: .utf8), !text.contains("\0") { contents = text; editing = entry }
                else { exportFile = RemoteDocument(data: data); exportName = entry.name; showExport = true }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func upload(_ data: Data, name: String) throws {
        guard valid(name), !entries.contains(where: { $0.name == name }) else { throw MySSHError.invalidName }
        guard data.count <= 5 * 1024 * 1024 else { throw MySSHError.oversized }
        let target = join(name)
        operation { sftp in
            // SFTP v3 SSH_FXF_WRITE | SSH_FXF_CREAT | SSH_FXF_EXCL; never overwrite.
            let flags = SFTPOpenFileFlags(rawValue: 0x2a)
            try await sftp.withFile(filePath: target, flags: flags) { file in
                var offset = 0
                while offset < data.count {
                    try Task.checkCancellation()
                    let count = min(32_000, data.count - offset)
                    let bytes = data[offset..<(offset + count)]
                    try await file.write(ByteBuffer(bytes: Array(bytes)), at: UInt64(offset))
                    offset += count
                }
            }
            let attrs = try await sftp.getAttributes(at: target)
            guard attrs.size == UInt64(data.count) else { throw MySSHError.incompleteTransfer }
            let digest = try await sftp.withFile(filePath: target, flags: .read) { file in
                var hash = SHA256()
                var offset = 0
                while offset < data.count {
                    try Task.checkCancellation()
                    let b = try await file.read(from: UInt64(offset), length: UInt32(min(32_000, data.count - offset)))
                    guard b.readableBytes > 0, b.readableBytes <= data.count - offset else { throw MySSHError.incompleteTransfer }
                    hash.update(data: Data(b.readableBytesView))
                    offset += b.readableBytes
                }
                return hash.finalize()
            }
            guard digest == SHA256.hash(data: data) else { throw MySSHError.incompleteTransfer }
        }
    }
}
