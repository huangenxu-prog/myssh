#!/usr/bin/env python3
"""Stage a disposable upstream-based hybrid, preserving the full shell lifecycle."""
import pathlib
import shutil
import subprocess
import sys

source = pathlib.Path(sys.argv[1]).resolve()
upstream = pathlib.Path(sys.argv[2]).resolve()
dest = upstream / "MySSHBridge"
dest.mkdir(exist_ok=False)

def replace_once(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError("Expected exactly one match: " + old[:120])
    return text.replace(old, new, 1)

for path in sorted((source / "Sources").glob("*.swift")):
    if path.name == "MySSHApp.swift":
        continue  # keep upstream's UIApplicationMain and SceneDelegate.
    text = path.read_text()
    if path.name == "ContentView.swift":
        text = replace_once(text, "struct ContentView: View {", """struct MySSHRootView: View {
    let localTerminal: AnyView
    let dismissLocalKeyboard: () -> Void
    let copyLocalText: (Bool) -> Void
    let setLocalFontSize: (Double) -> Void
    let onSelectLocal: (Bool) -> Void
    @AppStorage("myssh.localFontSize") private var localFontSize = 13.0""")
        text = replace_once(text, "case servers, terminal, shortcuts", "case servers, terminal, local")
        text = replace_once(text, 'Label("终端", systemImage: "terminal")', 'Label("远程", systemImage: "terminal")')
        text = replace_once(text, 'NavigationStack { shortcutPage }.tabItem { Label("快捷命令", systemImage: "bolt") }.tag(Page.shortcuts)', '''VStack(spacing: 0) {
                HStack {
                    Button("服务器", systemImage: "chevron.backward") { page = .servers }
                    Spacer()
                    Menu {
                        Button("复制当前屏幕") { copyLocalText(false) }
                        Button("复制全部终端历史") { copyLocalText(true) }
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("复制本地终端")
                    Button("收起键盘", systemImage: "keyboard.chevron.compact.down", action: dismissLocalKeyboard)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                localTerminal
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .clipped()
            }
                .tabItem { Label("本地", systemImage: "iphone") }.tag(Page.local)''')
        text = replace_once(text, ".preferredColorScheme(appearance", """.onChange(of: page) { _, current in
            onSelectLocal(current == .local)
            if current == .local { setLocalFontSize(localFontSize) }
        }
        .onChange(of: localFontSize) { _, size in setLocalFontSize(size) }
        .preferredColorScheme(appearance""")
        text = replace_once(text, '.navigationTitle("终端").navigationBarTitleDisplayMode(.inline)', '.navigationTitle("远程").navigationBarTitleDisplayMode(.inline)')
        text = replace_once(text, 'Section("终端字号")', 'Section("远程终端字号")')
        text = replace_once(text, 'Section("安全")', r'''Section("本地终端字号") {
                Slider(value: $localFontSize, in: 10...24, step: 1)
                Text("\(Int(localFontSize)) pt")
            }
            Section("本地文件") {
                if ProcessInfo.processInfo.environment["GROUP"] == nil {
                    Text("当前签名未启用 App Group，快捷指令无法共享文件。")
                }
                if FileManager.default.ubiquityIdentityToken == nil {
                    Text("iCloud 当前不可用。本地文件保存在此设备。")
                }
            }
            Section("安全")''')
        text = replace_once(text, r'''                    Button("复制全部终端内容", systemImage: "doc.on.clipboard") {''', r'''                    Button("复制最近一次命令", systemImage: "doc.on.doc") {
                        if let record = session.records.last { UIPasteboard.general.string = record.command }
                    }.disabled(session.records.isEmpty)
                    Button("复制最近一次完整记录", systemImage: "doc.on.doc") {
                        if let record = session.records.last { UIPasteboard.general.string = completeRecordText(record) }
                    }.disabled(session.records.isEmpty)
                    Button("复制全部终端内容", systemImage: "doc.on.clipboard") {''')
        text = replace_once(text, r'''                    Button("复制结果") { UIPasteboard.general.string = record.copyText }''', r'''                    Button("复制结果") { UIPasteboard.general.string = record.copyText }
                    Button("复制完整记录") { UIPasteboard.general.string = completeRecordText(record) }''')
        text = replace_once(text, r'''    private func recordView(''', r'''    private func completeRecordText(_ record: CommandRecord) -> String {
        let duration = record.elapsed.map { String(format: " · %.2fs", $0) } ?? ""
        return ["$ " + record.command, record.copyText, record.status + duration]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func recordView(''')
        # Old tab is no longer reachable; delete its view, leave shared catalog
        # and remote editor paths intact. No automatic local execution of remote shortcuts.
        start = text.index("    // Transitional legacy tab")
        end = text.index("    private func addShortcut(", start)
        text = text[:start] + text[end:]
        if "Page.shortcuts" in text:
            raise RuntimeError("Legacy shortcut tab reference remains")
        path_name = "MySSHRootView.swift"
    else:
        path_name = path.name
    (dest / path_name).write_text(text)

# Reuse the exact existing local terminal view instance and the original
# SceneDelegate initialization; do not instantiate a second shell controller.
subprocess.run(["git", "apply", str(source / "Integration/embedded-terminal.patch")], cwd=upstream, check=True)
host = upstream / "a-Shell/ContentView.swift"
text = host.read_text()
text = replace_once(text, "UIHostingController<ContentView>", "UIHostingController<MySSHRootView>")
host.write_text(text)
scene = upstream / "a-Shell/SceneDelegate.swift"
text = scene.read_text()
text = replace_once(text, "window.rootViewController = TerminalHostingController(rootView: contentView!)", """let localView = contentView!
            window.rootViewController = TerminalHostingController(rootView: MySSHRootView(
                localTerminal: AnyView(localView),
                dismissLocalKeyboard: { [weak self] in
                    self?.hideKeyboard()
                    _ = localView.webview.webView.resignFirstResponder()
                },
                copyLocalText: { all in
                    let view = localView.terminalview.view
                    guard view.window != nil else { return }
                    let terminal = view.getTerminal()
                    let dims = terminal.getDims()
                    let first = all ? 0 : max(0, terminal.getTopVisibleRow())
                    guard dims.rows > 0, dims.cols > 0,
                          terminal.bufferLine(atRow: first) != nil else { return }
                    var last = first
                    if all {
                        while terminal.bufferLine(atRow: last + 1) != nil { last += 1 }
                    } else {
                        while last - first + 1 < dims.rows,
                              terminal.bufferLine(atRow: last + 1) != nil { last += 1 }
                    }
                    let copied = terminal.getText(start: SwiftTerm.Position(col: 0, row: first),
                                                 end: SwiftTerm.Position(col: dims.cols, row: last))
                    UIPasteboard.general.string = copied
                },
                setLocalFontSize: { [weak self] size in
                    self?.configWindow(fontSize: Float(size), fontName: nil, backgroundColor: nil, foregroundColor: nil,
                                       cursorColor: nil, cursorShape: nil, fontLigature: nil)
                },
                onSelectLocal: { selected in
                    (localView.terminalview.view as? ConfirmingTerminalView)?.localTabIsSelected = selected
                    if !selected {
                        _ = localView.terminalview.view.resignFirstResponder()
                        _ = localView.webview.webView.resignFirstResponder()
                    }
                }
            ))""")
# Never summon the local keyboard on the initial server-management tab.
text = replace_once(text, "if showKeyboardAtStartup, window?.rootViewController?.presentedViewController == nil {", "if showKeyboardAtStartup, terminalView?.window != nil, window?.rootViewController?.presentedViewController == nil {")
scene.write_text(text)

# Preserve source/license attribution without importing a second application.
shutil.copyfile(upstream / "LICENSE", dest / "a-Shell-LICENSE.txt")
print("Staged hybrid Swift sources:", len(list(dest.glob("*.swift"))))
