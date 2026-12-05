#!/usr/bin/env python3
"""Stage a disposable upstream-based hybrid, preserving the full shell lifecycle."""
import pathlib
import shutil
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
    let onSelectLocal: (Bool) -> Void""")
        text = replace_once(text, "case servers, terminal, shortcuts", "case servers, terminal, local")
        text = replace_once(text, 'Label("终端", systemImage: "terminal")', 'Label("远程", systemImage: "terminal")')
        text = replace_once(text, 'NavigationStack { shortcutPage }.tabItem { Label("快捷命令", systemImage: "bolt") }.tag(Page.shortcuts)', '''localTerminal
                .tabItem { Label("本地", systemImage: "iphone") }.tag(Page.local)''')
        text = replace_once(text, ".preferredColorScheme(appearance", """.onChange(of: page) { _, current in onSelectLocal(current == .local) }
        .preferredColorScheme(appearance""")
        text = replace_once(text, '.navigationTitle("终端").navigationBarTitleDisplayMode(.inline)', '.navigationTitle("远程").navigationBarTitleDisplayMode(.inline)')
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
host = upstream / "a-Shell/ContentView.swift"
text = host.read_text()
text = replace_once(text, "UIHostingController<ContentView>", "UIHostingController<MySSHRootView>")
host.write_text(text)
scene = upstream / "a-Shell/SceneDelegate.swift"
text = scene.read_text()
text = replace_once(text, "window.rootViewController = TerminalHostingController(rootView: contentView!)", """let localView = contentView!
            window.rootViewController = TerminalHostingController(rootView: MySSHRootView(
                localTerminal: AnyView(localView),
                onSelectLocal: { selected in
                    if selected {
                        _ = localView.terminalview.view.becomeFirstResponder()
                    } else {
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
