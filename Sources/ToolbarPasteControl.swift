import SwiftUI
import UIKit

// Use the system paste authorization, but match the icon-only toolbar.
struct ToolbarPasteControl: UIViewRepresentable {
    let onPaste: (String) -> Void
    func makeUIView(context: Context) -> PasteReceiver {
        let view = PasteReceiver(frame: .zero)
        view.onPaste = onPaste
        return view
    }
    func updateUIView(_ uiView: PasteReceiver, context: Context) {
        uiView.onPaste = onPaste
    }
}

final class PasteReceiver: UIView {
    var onPaste: ((String) -> Void)?
    override init(frame: CGRect) {
        super.init(frame: frame)
        pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
        let configuration = UIPasteControl.Configuration()
        configuration.baseBackgroundColor = .clear
        configuration.baseForegroundColor = .secondaryLabel
        configuration.displayMode = .iconOnly
        let control = UIPasteControl(configuration: configuration)
        control.target = self
        control.accessibilityLabel = "粘贴命令"
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: leadingAnchor),
            control.trailingAnchor.constraint(equalTo: trailingAnchor),
            control.topAnchor.constraint(equalTo: topAnchor),
            control.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func paste(itemProviders: [NSItemProvider]) {
        // Capture the destination at the tap, not after an asynchronous load.
        let destination = onPaste
        Task { @MainActor [weak self] in
            var strings: [String] = []
            for provider in itemProviders {
                guard provider.canLoadObject(ofClass: NSString.self) else { continue }
                let value: String? = await withCheckedContinuation { continuation in
                    provider.loadObject(ofClass: NSString.self) { object, _ in
                        continuation.resume(returning: (object as? NSString).map { $0 as String })
                    }
                }
                if let value { strings.append(value) }
            }
            guard self?.window != nil, !strings.isEmpty else { return }
            destination?(strings.joined(separator: "\n"))
        }
    }
}
