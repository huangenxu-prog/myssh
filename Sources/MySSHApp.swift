import SwiftUI

@main
struct MySSHApp: App {
    init() { OutputCapture.purgeAbandonedFiles() }
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
