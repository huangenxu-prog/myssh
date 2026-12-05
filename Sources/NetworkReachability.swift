import Foundation
import Network
import Combine

// Retain the monitor for the lifetime of the app; publish only actual path changes.
@MainActor
final class NetworkReachability: ObservableObject {
    @Published private(set) var revision = 0
    @Published private(set) var reachable = true
    private let monitor = NWPathMonitor()
    private var signature: String?
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let signature = "\(available):" + path.availableInterfaces
                .filter { path.usesInterfaceType($0.type) }
                .map { "\($0.type):\($0.name)" }.sorted().joined(separator: ",")
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = self.signature != nil && self.signature != signature
                self.signature = signature
                self.reachable = available
                if changed { self.revision += 1 }
            }
        }
        monitor.start(queue: DispatchQueue(label: "myssh.network"))
    }
    deinit { monitor.cancel() }
}
