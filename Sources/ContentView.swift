import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension SSHHost {
    var displayColor: Color {
        switch colorName { case "orange": return .orange; case "green": return .green; case "purple": return .purple; default: return .blue }
    }
}

private enum Page: Hashable { case servers, terminal, shortcuts }

@MainActor
private final class TerminalTab: ObservableObject, Identifiable {
    let id = UUID()
    let number: Int
    let host: SSHHost
    let session = SSHSession()
    @Published var draft = ""
    @Published var proposedDraft: String?
    @Published var history: [String] = []
    var recoveryTask: Task<Void, Never>?
    var recoveryExhausted = false
    var recoveryID = UUID()
    var pendingProbe = false
    var lastProbe = Date.distantPast
    var closing = false
    @AppStorage("myssh.persistHistory") private var persistHistory = false
    init(host: SSHHost, number: Int) {
        self.host = host; self.number = number
        if UserDefaults.standard.bool(forKey: "myssh.persistHistory") { history = UserDefaults.standard.stringArray(forKey: "myssh.history." + host.id.uuidString) ?? [] }
    }
    func remember(_ command: String) {
        history.removeAll { $0 == command }; history.insert(command, at: 0)
        if history.count > 50 { history.removeLast(history.count - 50) }
        if persistHistory {
            let key = "myssh.history." + host.id.uuidString
            let prior = UserDefaults.standard.stringArray(forKey: key) ?? []
            var seen = Set<String>()
            let merged = (history + prior).filter { seen.insert($0).inserted }
            UserDefaults.standard.set(Array(merged.prefix(50)), forKey: key)
        }
    }
}

struct ContentView: View {
    @State private var page: Page = .servers
    @State private var sessions: [TerminalTab] = []
    @State private var activeTabID: UUID?
    @State private var hosts = SSHHostStore.load()
    @State private var editingHost: SSHHost?
    @State private var pendingDelete: SSHHost?
    @State private var passwordHost: SSHHost?
    @State private var showDelete = false
    @State private var showAlert = false
    @State private var message = ""
    @State private var shortcuts = ShortcutCatalog.load()
    @State private var pendingShortcutDelete: Shortcut?
    @State private var editingShortcut: Shortcut?
    @AppStorage("myssh.appearance") private var appearance = "system"
    @AppStorage("myssh.fontSize") private var fontSize = 13.0
    @AppStorage("myssh.persistHistory") private var persistHistory = false
    @State private var showSettings = false
    @State private var pendingShortcut: Shortcut?
    @State private var chooseShortcutHost = false
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var reachability = NetworkReachability()
    private var active: TerminalTab? { sessions.first { $0.id == activeTabID } }
    var body: some View {
        shortcutPresentation
    }
    private var shortcutDeletePresented: Binding<Bool> {
        Binding(get: { pendingShortcutDelete != nil }, set: { if !$0 { pendingShortcutDelete = nil } })
    }
    private var tabPresentation: some View {
        TabView(selection: $page) {
            NavigationStack {
                serverPage.navigationDestination(isPresented: $showSettings) { settingsPage }
            }.tabItem { Label("服务器", systemImage: "server.rack") }.tag(Page.servers)
            NavigationStack { terminalPage }.tabItem { Label("终端", systemImage: "terminal") }.tag(Page.terminal)
            NavigationStack { shortcutPage }.tabItem { Label("快捷命令", systemImage: "bolt") }.tag(Page.shortcuts)
        }
    }
    private var lifecyclePresentation: some View {
        tabPresentation
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { requestRecoveryForAll() }
            if phase == .background {
                for tab in sessions { tab.recoveryTask?.cancel(); tab.pendingProbe = true }
            }
        }
        .onChange(of: reachability.revision) { _, _ in
            if scenePhase == .active && reachability.reachable { requestRecoveryForAll() }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
                guard UIApplication.shared.applicationState == .active, reachability.reachable else { continue }
                for tab in sessions where tab.session.canAutoRecover {
                    let probe = tab.pendingProbe || Date().timeIntervalSince(tab.lastProbe) >= 60
                    if !tab.session.connected || probe { recover(tab, probe: probe) }
                }
            }
        }
        .onChange(of: persistHistory) { _, enabled in
            if !enabled {
                for host in hosts { UserDefaults.standard.removeObject(forKey: "myssh.history." + host.id.uuidString) }
            }
        }
    }
    private var hostEditorPresentation: some View {
        lifecyclePresentation
        .sheet(item: $editingHost) { host in
            HostEditor(host: host, onSave: { updated, password in
                guard SSHPasswordStore.save(password, account: updated.credentialAccount) else {
                    editingHost = nil; notify("密码保存失败，请重试。"); return
                }
                if let i = hosts.firstIndex(where: { $0.id == updated.id }) { hosts[i] = updated } else { hosts.append(updated) }
                SSHHostStore.save(hosts); editingHost = nil
            }, onDelete: { editingHost = nil; pendingDelete = host; showDelete = true }, onCancel: { editingHost = nil })
        }
    }
    private var hostDeletePresentation: some View {
        hostEditorPresentation
        .confirmationDialog("删除服务器？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard let host = pendingDelete else { return }
                guard !sessions.contains(where: { $0.host.id == host.id }) else { notify("请先关闭此服务器的所有终端。"); return }
                guard SSHPasswordStore.save("", account: host.credentialAccount) else {
                    notify("凭据删除失败，请重试"); return
                }
                hosts.removeAll { $0.id == host.id }; SSHHostStore.save(hosts)
                UserDefaults.standard.removeObject(forKey: "myssh.history." + host.id.uuidString)
            }
        }
    }
    private var hostChoicePresentation: some View {
        hostDeletePresentation
        .confirmationDialog("选择服务器", isPresented: $chooseShortcutHost, titleVisibility: .visible) {
            ForEach(hosts.filter { pendingShortcut?.hostID == nil || pendingShortcut?.hostID == $0.id }) { host in
                Button(host.displayName) {
                    if let shortcut = pendingShortcut { open(host, command: shortcut.command) }
                    pendingShortcut = nil
                }
            }
            Button("取消", role: .cancel) { pendingShortcut = nil }
        }
    }
    private var mainPresentation: some View {
        hostChoicePresentation
        .alert("MySSH", isPresented: $showAlert) {
            if let host = passwordHost { Button("编辑服务器") { editingHost = host; passwordHost = nil } }
            Button("关闭", role: .cancel) { passwordHost = nil }
        } message: { Text(message) }
    }
    private var shortcutPresentation: some View {
        mainPresentation
        .confirmationDialog("删除快捷命令？", isPresented: shortcutDeletePresented, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let item = pendingShortcutDelete {
                    shortcuts.removeAll { $0.id == item.id }; saveShortcuts()
                }
                pendingShortcutDelete = nil
            }
        }
        .sheet(item: $editingShortcut) { item in
            ShortcutEditor(item: item, hosts: hosts) { updated in
                if let i = shortcuts.firstIndex(where: { $0.id == updated.id }) { shortcuts[i] = updated }
                else if shortcuts.count < ShortcutCatalog.limit { shortcuts.append(updated) }
                else { editingShortcut = nil; notify("快捷命令已达18项，请先删除不常用的命令。"); return }
                saveShortcuts(); editingShortcut = nil
            }
        }
    }
    private var settingsPage: some View {
        Form {
            Picker("外观", selection: $appearance) {
                Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
            }
            Section("终端字号") {
                Slider(value: $fontSize, in: 10...22, step: 1)
                Text("\(Int(fontSize)) pt")
            }
            Section("安全") {
                Text("首次连接只需确认服务器指纹，之后自动校验。可在主机配置中手动填写已核实的服务器公钥。密码和私钥保存在系统钥匙串。")
                Toggle("保存跨会话命令历史", isOn: $persistHistory)
                Text("默认不持久化命令历史。启用后历史保存在本机，请勿输入或保存明文令牌。")
                Button("清除已保存历史", role: .destructive) {
                    for host in hosts { UserDefaults.standard.removeObject(forKey: "myssh.history." + host.id.uuidString) }
                    for tab in sessions { tab.history = [] }
                }
                Button("导出主机配置（不含密码或私钥）") {
                    if let data = try? JSONEncoder().encode(hosts) { UIPasteboard.general.string = String(decoding: data, as: UTF8.self) }
                }
            }.font(.footnote).foregroundStyle(.secondary)
        }.navigationTitle("设置").toolbar(.hidden, for: .tabBar)
    }
    private var serverPage: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if hosts.isEmpty { ContentUnavailableView("还没有服务器", systemImage: "server.rack", description: Text("点击右上角添加服务器")) }
                ForEach(hosts) { host in
                    let tabs = sessions.filter { $0.host.id == host.id }
                    let tab = tabs.first(where: { $0.id == activeTabID }) ?? tabs.first
                    Button {
                        open(host)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                Image(systemName: "server.rack").font(.title2).foregroundStyle(host.displayColor)
                                    .frame(width: 44, height: 44)
                                    .background(host.displayColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(host.displayName).font(.headline).foregroundStyle(.primary)
                                    Text("\(host.username)@\(host.address):\(host.port)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    if tab == nil { Text("未连接").font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer(minLength: 42)
                            }
                            if let tab {
                                MetricsView(session: tab.session, count: tabs.count)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(.background, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(alignment: .topTrailing) {
                        Menu {
                            if let tab {
                                Button("刷新资源状态", systemImage: "arrow.clockwise") { Task { await tab.session.refreshMetrics() } }
                                Button("新建会话", systemImage: "plus") { connect(host) }.disabled(sessions.count >= 5)
                            }
                            Button("编辑", systemImage: "pencil") { editingHost = host }
                            Button("复制主机信息", systemImage: "doc.on.doc") { UIPasteboard.general.string = "\(host.username)@\(host.address):\(host.port)" }
                            Button("上移", systemImage: "arrow.up") { move(host, -1) }
                            Button("下移", systemImage: "arrow.down") { move(host, 1) }
                            Button("删除", systemImage: "trash", role: .destructive) { pendingDelete = host; showDelete = true }
                        } label: { Image(systemName: "ellipsis.circle").font(.title2).foregroundStyle(.secondary).frame(width: 44, height: 44) }
                        .accessibilityLabel("管理 \(host.displayName)")
                        .padding(8)
                    }
                }
            }.padding()
        }.background(Color(uiColor: .systemGroupedBackground)).navigationTitle("MySSH")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { editingHost = SSHHost() } label: { Image(systemName: "plus") }
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("设置")
                }
            }
    }
    private var terminalPage: some View {
        VStack(spacing: 8) {
            if sessions.isEmpty { ContentUnavailableView("尚无终端", systemImage: "terminal", description: Text("点击 + 选择服务器")) }
            else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(sessions) { tab in
                            SessionTag(tab: tab, selected: activeTabID == tab.id, activate: { activeTabID = tab.id }, close: { close(tab) })
                        }
                    }.padding(.horizontal, 10)
                }
                if let tab = active {
                    TerminalPane(tab: tab, fontSize: fontSize,
                        shortcuts: shortcuts.filter { $0.hostID == nil || $0.hostID == tab.host.id },
                        canAddShortcut: shortcuts.count < ShortcutCatalog.limit,
                        reconnect: { reconnect(tab) },
                        saveCommand: { command in addShortcut(command: command) },
                        editShortcut: { editingShortcut = $0 },
                        deleteShortcut: { pendingShortcutDelete = $0 },
                        moveShortcut: { item, offset in moveShortcut(item, by: offset, hostID: tab.host.id) })
                        .id(tab.id).padding(.horizontal, 10)
                }
            }
        }.navigationTitle("终端").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        ForEach(hosts) { host in Button(host.displayName, systemImage: "server.rack") { connect(host) } }
                        Button("新增服务器") { editingHost = SSHHost() }
                    } label: { Image(systemName: "plus") }.disabled(sessions.count >= 5)
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 24, coordinateSpace: .local)
                    .onEnded { value in
                        guard page == .terminal, value.startLocation.x <= 20,
                              value.translation.width >= 70,
                              value.translation.width > abs(value.translation.height) * 1.5 else { return }
                        page = .servers
                    }
            )
    }
    // Transitional legacy tab, removed only when the real local terminal is integrated.
    private var shortcutPage: some View {
        List {
            ForEach(shortcuts) { item in
                Button { fill(item) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).foregroundStyle(.primary)
                        Text(item.command).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.swipeActions {
                    Button("删除", role: .destructive) { pendingShortcutDelete = item }
                    Button("编辑") { editingShortcut = item }.tint(.blue)
                }
            }
        }.navigationTitle("快捷命令").toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { addShortcut(command: "") } label: { Image(systemName: "plus") }
                    .disabled(shortcuts.count >= ShortcutCatalog.limit)
            }
        }
    }
    private func addShortcut(command: String) {
        guard shortcuts.count < ShortcutCatalog.limit else {
            notify("快捷命令已达18项，请先删除不常用的命令。"); return
        }
        editingShortcut = Shortcut(title: String(command.prefix(while: { !$0.isNewline }).prefix(40)), command: command)
    }
    private func moveShortcut(_ item: Shortcut, by offset: Int, hostID: UUID) {
        let visible = shortcuts.filter { $0.hostID == nil || $0.hostID == hostID }
        guard let index = visible.firstIndex(where: { $0.id == item.id }), visible.indices.contains(index + offset),
              let a = shortcuts.firstIndex(where: { $0.id == item.id }),
              let b = shortcuts.firstIndex(where: { $0.id == visible[index + offset].id }) else { return }
        shortcuts.swapAt(a, b)
        saveShortcuts()
    }
    private func notify(_ text: String) { message = text; showAlert = true }
    private func saveShortcuts() {
        ShortcutCatalog.save(shortcuts)
    }
    private func show(_ tab: TerminalTab) {
        activeTabID = tab.id
        page = .terminal
    }
    private func open(_ host: SSHHost, command: String? = nil) {
        let matching = sessions.filter { $0.host.id == host.id }
        if let tab = matching.first(where: { $0.session.connected && $0.id == activeTabID }) ??
            matching.first(where: { $0.session.connected }) ??
            matching.first(where: { $0.id == activeTabID }) ?? matching.first {
            if let command {
                if tab.draft.isEmpty || tab.draft == command { tab.draft = command }
                else { tab.proposedDraft = command }
            }
            show(tab)
            if !tab.session.connected && !tab.session.busy && tab.session.hostKeyChallenge == nil { reconnect(tab) }
        } else { connect(host, command: command) }
    }
    private func fill(_ item: Shortcut) {
        let eligible = hosts.filter { item.hostID == nil || item.hostID == $0.id }
        guard !eligible.isEmpty else { notify("没有可用服务器，请先添加服务器或检查命令绑定。"); return }
        if item.hostID != nil, let host = eligible.first { open(host, command: item.command); return }
        let connected = eligible.filter { host in sessions.contains { $0.host.id == host.id && $0.session.connected } }
        if connected.count == 1, let host = connected.first { open(host, command: item.command); return }
        pendingShortcut = item
        chooseShortcutHost = true
    }
    private func move(_ host: SSHHost, _ delta: Int) {
        guard let i = hosts.firstIndex(where: { $0.id == host.id }), hosts.indices.contains(i + delta) else { return }
        hosts.swapAt(i, i + delta); SSHHostStore.save(hosts)
    }
    private func connect(_ host: SSHHost, command: String? = nil) {
        guard sessions.count < 5, let port = Int(host.port), (1...65535).contains(port) else { notify("会话数已达上限或端口无效。"); return }
        let password = SSHPasswordStore.load(account: host.credentialAccount)
        guard !password.isEmpty else { passwordHost = host; notify("请先保存 SSH 密码或私钥。"); return }
        let tab = TerminalTab(host: host, number: (sessions.map(\.number).max() ?? 0) + 1)
        tab.draft = command ?? ""
        sessions.append(tab)
        show(tab)
        reconnect(tab)
    }
    private func requestRecoveryForAll() {
        for tab in sessions {
            tab.recoveryExhausted = false
            tab.pendingProbe = true
            recover(tab, probe: true)
        }
    }
    private func recover(_ tab: TerminalTab, probe: Bool) {
        guard !tab.closing, tab.session.canAutoRecover, tab.session.hostKeyChallenge == nil,
              !tab.recoveryExhausted, tab.recoveryTask == nil,
              UIApplication.shared.applicationState == .active, reachability.reachable else { return }
        if tab.session.busy { tab.pendingProbe = tab.pendingProbe || probe; return }
        let id = UUID()
        tab.recoveryID = id
        tab.recoveryTask = Task {
            defer { if tab.recoveryID == id { tab.recoveryTask = nil } }
            tab.pendingProbe = false
            tab.lastProbe = Date()
            if tab.session.connected {
                if !probe { return }
                if await tab.session.validateIdleConnection() { return }
                guard !Task.isCancelled, tab.recoveryID == id else { return }
            }
            for delay in RecoveryPolicy.delays {
                if delay > 0 {
                    do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) } catch { return }
                }
                guard !Task.isCancelled, tab.recoveryID == id, !tab.closing, !tab.session.busy,
                      tab.session.canAutoRecover, tab.session.hostKeyChallenge == nil,
                      UIApplication.shared.applicationState == .active, reachability.reachable,
                      sessions.contains(where: { $0.id == tab.id }) else { return }
                if tab.session.connected { return }
                guard await dial(tab, interactive: false) else {
                    tab.recoveryExhausted = true
                    return
                }
                if tab.session.connected { tab.lastProbe = Date(); return }
            }
            tab.recoveryExhausted = true
        }
    }
    private func reconnect(_ tab: TerminalTab) {
        guard !tab.closing, !tab.session.busy else { return }
        tab.recoveryTask?.cancel()
        tab.recoveryExhausted = false
        let id = UUID()
        tab.recoveryID = id
        tab.recoveryTask = Task {
            defer { if tab.recoveryID == id { tab.recoveryTask = nil } }
            guard !Task.isCancelled, !tab.closing else { return }
            _ = await dial(tab, interactive: true)
            tab.lastProbe = Date()
        }
    }
    // Returns false for a configuration error; transport failures may be retried.
    private func dial(_ tab: TerminalTab, interactive: Bool) async -> Bool {
        guard !tab.closing, !tab.session.busy, let host = hosts.first(where: { $0.id == tab.host.id }),
              let port = Int(host.port) else { return false }
        guard host.address == tab.host.address, host.port == tab.host.port, host.username == tab.host.username else {
            if interactive { notify("服务器地址、端口或用户名已改变，请关闭旧终端后重新连接。") }
            return false
        }
        let password = SSHPasswordStore.load(account: host.credentialAccount)
        guard !password.isEmpty else {
            if interactive { passwordHost = host; notify("请先保存 SSH 密码或私钥。") }
            return false
        }
        await tab.session.connect(host: host.address.trimmingCharacters(in: .whitespacesAndNewlines), port: port, user: host.username, password: password, hostPublicKey: host.hostPublicKey, authMode: host.authMode)
        return true
    }
    private func close(_ tab: TerminalTab) {
        guard !tab.closing, !tab.session.busy else { notify("会话正在执行或连接，请等待结束。"); return }
        tab.closing = true
        tab.recoveryTask?.cancel()
        Task {
            await tab.session.disconnect(); sessions.removeAll { $0.id == tab.id }
            if activeTabID == tab.id { activeTabID = sessions.last?.id }
        }
    }
}

private struct MetricsView: View {
    @ObservedObject var session: SSHSession
    let count: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(count) 个会话 · \(session.connected ? "已连接" : session.busy ? "连接中" : "未连接")").font(.caption)
                    .foregroundStyle(session.connected ? Color.green : Color.secondary)
                Spacer()

            }
            if let m = session.metrics {
                HStack(spacing: 16) { meter("CPU", m.cpu); meter("内存", m.memory); meter("磁盘 /", m.disk) }
                Text("采集于 \(m.timestamp.formatted(date: .omitted, time: .standard)) · 非实时").font(.caption2).foregroundStyle(.secondary)
            } else { Text("通过管理菜单刷新 Linux 资源状态").font(.caption).foregroundStyle(.secondary) }
            if !session.metricError.isEmpty { Text(session.metricError).font(.caption2).foregroundStyle(.orange) }
        }
    }
    private func meter(_ name: String, _ v: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text("\(Int(v.rounded()))%").font(.headline.monospacedDigit())
            ProgressView(value: v, total: 100).tint(v >= 90 ? .orange : .blue)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SessionTag: View {
    let tab: TerminalTab
    @ObservedObject var session: SSHSession
    let selected: Bool
    let activate: () -> Void
    let close: () -> Void
    init(tab: TerminalTab, selected: Bool, activate: @escaping () -> Void, close: @escaping () -> Void) {
        self.tab = tab; self.selected = selected; self.activate = activate; self.close = close
        _session = ObservedObject(wrappedValue: tab.session)
    }
    var body: some View {
        HStack(spacing: 8) {
            Button(action: activate) {
                HStack(spacing: 5) {
                    Circle().fill(session.busy ? Color.orange : session.connected ? Color.green : Color.gray).frame(width: 7, height: 7)
                    Text("\(tab.host.displayName) · \(tab.number)").font(.subheadline.weight(.medium))
                }
            }.buttonStyle(.plain)
            Button(action: close) { Image(systemName: "xmark").font(.caption) }.buttonStyle(.plain)
        }.padding(10).background(selected ? Color.blue.opacity(0.16) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct TerminalPane: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject var session: SSHSession
    let fontSize: Double
    let shortcuts: [Shortcut]
    let canAddShortcut: Bool
    let reconnect: () -> Void
    let saveCommand: (String) -> Void
    let editShortcut: (Shortcut) -> Void
    let deleteShortcut: (Shortcut) -> Void
    let moveShortcut: (Shortcut, Int) -> Void
    @State private var showShortcutGrid = false
    @State private var shortcutPageIndex = 0
    @State private var shortcutAfterDismiss: (() -> Void)?
    @State private var exportDocument: MySSHLogDocument?
    @State private var exportFilename = "MySSH-log"
    @State private var exporting = false
    @State private var exportError: String?
    @State private var connectionReport: String?
    @FocusState private var focused: Bool
    @State private var editor = false
    @State private var history = false
    @State private var pendingFavorite: String?
    @State private var searching = false
    @State private var search = ""
    @State private var collapsed: Set<UUID> = []
    @State private var replacement = ""
    @State private var confirmReplace = false
    @State private var showPTY = false
    @State private var showFiles = false
    @State private var confirmStop = false
    @State private var pasteUnavailable = false
    @State private var followOutput = true
    init(tab: TerminalTab, fontSize: Double, shortcuts: [Shortcut], canAddShortcut: Bool, reconnect: @escaping () -> Void, saveCommand: @escaping (String) -> Void, editShortcut: @escaping (Shortcut) -> Void, deleteShortcut: @escaping (Shortcut) -> Void, moveShortcut: @escaping (Shortcut, Int) -> Void) {
        _tab = ObservedObject(wrappedValue: tab); _session = ObservedObject(wrappedValue: tab.session)
        self.fontSize = fontSize; self.shortcuts = shortcuts; self.canAddShortcut = canAddShortcut
        self.reconnect = reconnect; self.saveCommand = saveCommand
        self.editShortcut = editShortcut; self.deleteShortcut = deleteShortcut; self.moveShortcut = moveShortcut
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(tab.host.username)@\(tab.host.address):\(tab.host.port)").font(.caption.monospaced()).lineLimit(1)
                Spacer()
                if session.busy { ProgressView().controlSize(.small) }
                Text(session.checkingConnection ? "检查连接" : session.activity == .connecting ? "连接中" : session.busy ? "处理中" : session.connected ? "已连接" : "未连接").font(.caption).foregroundStyle(session.connected ? Color.green : Color.secondary)
                Button("重连", action: reconnect).font(.caption).disabled(session.busy)
                Menu {
                    Button("复制最近一次结果", systemImage: "doc.on.doc") {
                        if let record = session.records.last { UIPasteboard.general.string = record.copyText }
                    }.disabled(session.records.isEmpty)
                    Button("复制全部终端内容", systemImage: "doc.on.clipboard") {
                        UIPasteboard.general.string = session.transcript
                    }.disabled(session.records.isEmpty && session.log.isEmpty)
                    Button("导出终端日志", systemImage: "square.and.arrow.up") {
                        export(session.transcript)
                    }.disabled(session.busy || (session.records.isEmpty && session.log.isEmpty))
                    Divider()
                    Button("检测连接耗时", systemImage: "timer") {
                        Task {
                            let ok = await session.validateIdleConnection()
                            let login = session.connectionMilliseconds.map { "\($0) ms" } ?? "未记录"
                            let probe = ok ? (session.probeMilliseconds.map { "\($0) ms" } ?? "未测得") : "失败或超时"
                            connectionReport = "登录及握手：\(login)\nSSH 命令往返：\(probe)\n不是 ICMP ping 延迟。"
                        }
                    }.disabled(!session.connected || session.busy)
                    Button("交互终端", systemImage: "terminal") { focused = false; showPTY = true }.disabled(!session.connected || session.busy)
                    Button("SFTP 文件", systemImage: "folder") { focused = false; showFiles = true }.disabled(!session.connected || session.busy)
                } label: { Image(systemName: "ellipsis.circle") }
            }
            if let challenge = session.hostKeyChallenge {
                VStack(alignment: .leading, spacing: 8) {
                    Text(challenge.changed ? "服务器身份已变化，连接已阻止" : "首次连接 · 确认服务器身份")
                        .font(.subheadline.bold()).foregroundStyle(challenge.changed ? Color.red : Color.primary)
                    Text(challenge.fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                    if challenge.changed {
                        Text("请通过云服务商控制台核实新公钥，再返回服务器配置手动更新。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("建议与云控制台指纹核对。信任后会自动保存，之后无需再次确认。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("信任并连接") {
                            if session.trustFirstHostKey() { reconnect() }
                        }.buttonStyle(.borderedProminent)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            if searching { TextField("搜索命令及输出", text: $search).textFieldStyle(.roundedBorder) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        Text(session.log.isEmpty ? "SSH 终端" : session.log).font(.caption.monospaced()).foregroundStyle(.gray).textSelection(.enabled)
                        ForEach(session.records.filter { search.isEmpty || ($0.command + $0.output + $0.errors).localizedCaseInsensitiveContains(search) }) { record in
                            recordView(record)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                }.background(Color(red: 0.06, green: 0.08, blue: 0.11), in: RoundedRectangle(cornerRadius: 12))
                    .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { value in
                        if abs(value.translation.height) > abs(value.translation.width) { followOutput = false }
                    })
                    .onChange(of: session.records.last?.id) {
                        followOutput = true
                        if search.isEmpty { proxy.scrollTo("end", anchor: .bottom) }
                    }
                    .onChange(of: session.outputRevision) {
                        if followOutput && search.isEmpty { proxy.scrollTo("end", anchor: .bottom) }
                    }
                    .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
            HStack(spacing: 18) {
                Button { history = true } label: { Image(systemName: "clock.arrow.circlepath") }.accessibilityLabel("历史命令")
                Button {
                    focused = false
                    shortcutPageIndex = 0
                    showShortcutGrid = true
                } label: { Image(systemName: "bolt") }
                    .accessibilityLabel("快捷命令")
                    .popover(isPresented: $showShortcutGrid, arrowEdge: .bottom) {
                        shortcutGrid
                            .presentationCompactAdaptation(.popover)
                    }
                    .onChange(of: showShortcutGrid) { _, shown in
                        if !shown, let action = shortcutAfterDismiss {
                            shortcutAfterDismiss = nil
                            action()
                        }
                    }
                Button {
                    guard let pasted = UIPasteboard.general.string, !pasted.isEmpty else {
                        pasteUnavailable = true
                        return
                    }
                    guard pasted != tab.draft else { return }
                    if tab.draft.isEmpty { tab.draft = pasted }
                    else { replacement = pasted; confirmReplace = true }
                } label: { Image(systemName: "clipboard") }
                    .accessibilityLabel("粘贴命令")
                Button { session.clear() } label: { Image(systemName: "eraser") }
                    .accessibilityLabel("清屏").disabled(session.busy)
                Spacer()
                Button { searching.toggle(); if !searching { search = "" } } label: { Image(systemName: "magnifyingglass") }
                Button { focused = false; editor = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
            }.foregroundStyle(.secondary).padding(.horizontal, 6)
            if let proposal = tab.proposedDraft {
                HStack {
                    Text("当前有未执行的草稿").font(.caption)
                    Spacer()
                    Button("保留") { tab.proposedDraft = nil }
                    Button("替换") { tab.draft = proposal; tab.proposedDraft = nil }.tint(.orange)
                }.padding(8).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    TextEditor(text: $tab.draft).font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().scrollContentBackground(.hidden).focused($focused)
                        .frame(height: CGFloat(min(6, max(1, tab.draft.components(separatedBy: .newlines).count))) * 22 + 16)
                        .overlay(alignment: .topLeading) {
                            if tab.draft.isEmpty { Text("输入 Shell 命令").foregroundStyle(.secondary).padding(8).allowsHitTesting(false) }
                        }
                    if !tab.draft.isEmpty { Text("\(tab.draft.components(separatedBy: .newlines).count) 行").font(.caption2).foregroundStyle(.secondary).padding(.leading, 8) }
                }.padding(3).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.secondary.opacity(0.25)))
                if !tab.draft.isEmpty {
                    Button { tab.draft = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("清空命令").padding(.bottom, 9)
                }
                if session.activity == .command {
                    Button("中止", role: .destructive) { confirmStop = true }.buttonStyle(.bordered)
                } else {
                Button("执行") {
                    guard session.connected, !session.busy, !tab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    let command = tab.draft
                    guard session.startCommand(command) else { return }
                    tab.remember(command); tab.draft = ""; focused = false
                }.buttonStyle(.borderedProminent).disabled(!session.connected || session.busy || tab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }.padding(.bottom, 6)
            .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .plainText, defaultFilename: exportFilename) { result in
                exportDocument = nil
                if case .failure(let error) = result { exportError = error.localizedDescription }
            }
            .alert("连接耗时", isPresented: Binding(get: { connectionReport != nil }, set: { if !$0 { connectionReport = nil } })) {
                Button("关闭", role: .cancel) { connectionReport = nil }
            } message: { Text(connectionReport ?? "") }
            .alert("日志导出失败", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("关闭", role: .cancel) { exportError = nil }
            } message: { Text(exportError ?? "") }
            .fullScreenCover(isPresented: $showPTY) { PTYScreen(session: session, host: tab.host.displayName) }
            .sheet(isPresented: $showFiles) { RemoteFiles(session: session, host: tab.host.displayName) }
            .confirmationDialog("关闭 SSH 连接以中止等待？", isPresented: $confirmStop, titleVisibility: .visible) {
                Button("断开连接", role: .destructive) { Task { await session.stopCommand() } }
            } message: { Text("远端进程可能继续运行，请重新连接后核实，不会自动重试。") }
            .sheet(isPresented: $history, onDismiss: {
                if let command = pendingFavorite { pendingFavorite = nil; saveCommand(command) }
            }) {
                NavigationStack {
                    List {
                        if tab.history.isEmpty { Text("暂无当前会话历史").foregroundStyle(.secondary) }
                        ForEach(tab.history, id: \.self) { command in
                            Button { history = false; fill(command) } label: { Text(command).font(.system(.body, design: .monospaced)).lineLimit(5).foregroundStyle(.primary) }
                                .contextMenu {
                                    Button("保存为快捷命令", systemImage: "star") {
                                        history = false
                                        // Present the existing shortcut editor after the history sheet is dismissed.
                                        pendingFavorite = command
                                    }
                                }
                        }
                    }.navigationTitle("历史命令").toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { history = false } } }
                }
            }
            .fullScreenCover(isPresented: $editor) {
                ScriptEditor(command: tab.draft, complete: { tab.draft = $0; editor = false }, cancel: { editor = false })
            }
            .alert("无法粘贴", isPresented: $pasteUnavailable) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("剪贴板没有可用文本，或系统未允许粘贴。也可以长按命令输入框，使用系统粘贴菜单。")
            }
            .confirmationDialog("替换当前命令草稿？", isPresented: $confirmReplace, titleVisibility: .visible) {
                Button("替换", role: .destructive) { tab.draft = replacement }
            }
    }
    private func fill(_ command: String) {
        if tab.draft.isEmpty { tab.draft = command } else { replacement = command; confirmReplace = true }
    }
    private var shortcutGrid: some View {
        let pageCount = max(1, (shortcuts.count + ShortcutCatalog.limit - 1) / ShortcutCatalog.limit)
        let index = min(shortcutPageIndex, pageCount - 1)
        let items = Array(shortcuts.dropFirst(index * ShortcutCatalog.limit).prefix(ShortcutCatalog.limit))
        return VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(items) { item in
                    Button {
                        afterShortcutGrid { fill(item.command) }
                    } label: {
                        Text(item.title).font(.subheadline).foregroundStyle(.primary)
                            .lineLimit(2).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("编辑", systemImage: "pencil") { afterShortcutGrid { editShortcut(item) } }
                        Button("前移", systemImage: "arrow.left") { moveShortcut(item, -1) }
                            .disabled(shortcuts.first?.id == item.id)
                        Button("后移", systemImage: "arrow.right") { moveShortcut(item, 1) }
                            .disabled(shortcuts.last?.id == item.id)
                        Button("删除", systemImage: "trash", role: .destructive) { afterShortcutGrid { deleteShortcut(item) } }
                    }
                }
                if canAddShortcut && items.count < ShortcutCatalog.limit {
                    Button {
                        afterShortcutGrid { saveCommand("") }
                    } label: {
                        Image(systemName: "plus").font(.body).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("新增快捷命令")
                }
            }
            // Only shown for legacy users with more than 18 stored items. Never drop old scripts.
            if pageCount > 1 {
                HStack {
                    Button { shortcutPageIndex = max(0, index - 1) } label: { Image(systemName: "chevron.left") }.disabled(index == 0)
                    Spacer()
                    Text("\(index + 1) / \(pageCount)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { shortcutPageIndex = min(pageCount - 1, index + 1) } label: { Image(systemName: "chevron.right") }.disabled(index == pageCount - 1)
                }.padding(.horizontal, 8)
            }
        }.padding(12).frame(width: 300)
    }
    private func afterShortcutGrid(_ action: @escaping () -> Void) {
        shortcutAfterDismiss = action
        showShortcutGrid = false
    }
    private func export(_ text: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        exportFilename = "MySSH-" + stamp
        exportDocument = MySSHLogDocument(text: text)
        exporting = true
    }
    private func recordView(_ record: CommandRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(record.started.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.gray)
                Spacer()
                Menu {
                    Button("复制命令") { UIPasteboard.general.string = record.command }
                    Button("复制结果") { UIPasteboard.general.string = record.copyText }
                    Button("重新填入") { fill(record.command) }
                    Button("保存为快捷命令", systemImage: "star") { saveCommand(record.command) }
                    Button("导出此条日志", systemImage: "square.and.arrow.up") {
                        export(["$ " + record.command, record.copyText, record.status].joined(separator: "\n"))
                    }.disabled(session.busy)
                    Button(collapsed.contains(record.id) ? "展开输出" : "折叠输出") {
                        if collapsed.contains(record.id) { collapsed.remove(record.id) } else { collapsed.insert(record.id) }
                    }
                } label: { Image(systemName: "ellipsis").foregroundStyle(.gray) }
            }
            Text("$ " + record.command).foregroundStyle(Color(red: 0.4, green: 0.87, blue: 0.58)).textSelection(.enabled)
            if !collapsed.contains(record.id) {
                if !record.output.isEmpty { Text(record.output).foregroundStyle(Color(white: 0.9)).textSelection(.enabled) }
                if !record.errors.isEmpty { Text(record.errors).foregroundStyle(.orange).textSelection(.enabled) }
            }
            HStack {
                Text(record.status)
                if let t = record.elapsed { Text(String(format: "· %.2fs", t)) }
            }.font(.caption).foregroundStyle(record.tone == 1 ? Color.green : record.tone == 2 ? Color.red : record.tone == 3 ? Color.orange : Color.gray)
            Divider().overlay(Color.white.opacity(0.12))
        }.font(.system(size: fontSize, design: .monospaced))
    }
}

private struct ScriptEditor: View {
    @State var command: String
    let complete: (String) -> Void
    let cancel: () -> Void
    var body: some View {
        NavigationStack {
            VStack {
                TextEditor(text: $command).font(.system(.body, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    Text("\(command.components(separatedBy: .newlines).count) 行").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    PasteButton(payloadType: String.self) { strings in
                        let pasted = strings.joined(separator: "\n")
                        if !pasted.isEmpty && pasted != command { command = pasted }
                    }
                    Button("清空", role: .destructive) { command = "" }
                }.padding()
            }.navigationTitle("脚本编辑器").navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: cancel) }
                ToolbarItem(placement: .confirmationAction) { Button("填入终端") { complete(command) } }
            }
        }
    }
}

private struct ShortcutEditor: View {
    @State var item: Shortcut
    let hosts: [SSHHost]
    let save: (Shortcut) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $item.title)
                Picker("适用服务器", selection: $item.hostID) {
                    Text("所有服务器").tag(UUID?.none)
                    ForEach(hosts) { host in Text(host.displayName).tag(Optional(host.id)) }
                }
                Section("命令或脚本") {
                    TextEditor(text: $item.command).font(.system(.body, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled().frame(minHeight: 180)
                    Text("快捷命令只填入草稿，不自动执行。").font(.caption).foregroundStyle(.secondary)
                }
            }.navigationTitle("编辑快捷命令").toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save(item) }.disabled(item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || item.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
        }
    }
}

private struct HostEditor: View {
    @State var host: SSHHost
    @State private var password: String
    let onSave: (SSHHost, String) -> Void
    let onDelete: () -> Void
    let onCancel: () -> Void

    init(host: SSHHost, onSave: @escaping (SSHHost, String) -> Void, onDelete: @escaping () -> Void, onCancel: @escaping () -> Void) {
        _host = State(initialValue: host)
        _password = State(initialValue: SSHPasswordStore.load(account: host.credentialAccount))
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称（例如：大阪 VPS）", text: $host.name)
                TextField("IP 或域名", text: $host.address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("端口", text: $host.port)
                    .keyboardType(.numberPad)
                TextField("用户名", text: $host.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("认证方式", selection: Binding(get: { host.authMode ?? "password" }, set: { mode in
                    if mode != host.authMode { password = "" }; host.authMode = mode
                })) {
                    Text("密码").tag("password")
                    Text("OpenSSH 私钥").tag("key")
                }
                if host.authMode == "key" {
                    TextEditor(text: $password).font(.caption.monospaced()).frame(minHeight: 120)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("粘贴未加密的 Ed25519 / RSA OpenSSH 私钥，保存在钥匙串。").font(.caption).foregroundStyle(.secondary)
                } else { SecureField("密码", text: $password) }
                Section("服务器身份验证") {
                    TextEditor(text: Binding(get: { host.hostPublicKey ?? "" }, set: { host.hostPublicKey = $0 }))
                        .font(.caption.monospaced()).frame(minHeight: 70).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("填入从云控制台核实的 SSH 主机公钥（类型 + Base64），不是登录私钥。留空时首次连接自动获取指纹，确认后记住；公钥变化时阻止连接。").font(.caption).foregroundStyle(.secondary)
                }
                Picker("标识颜色", selection: Binding(get: { host.colorName ?? "blue" }, set: { host.colorName = $0 })) {
                    Text("蓝色").tag("blue"); Text("橙色").tag("orange"); Text("绿色").tag("green"); Text("紫色").tag("purple")
                }
                if !host.address.isEmpty {
                    Button("删除此服务器", role: .destructive, action: onDelete)
                }
            }
            .navigationTitle("编辑服务器")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消", action: onCancel) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { onSave(host, password) }
                        .disabled(host.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  host.username.isEmpty || !(1...65535).contains(Int(host.port) ?? 0))
                }
            }
        }
    }
}
