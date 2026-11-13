import SwiftUI

@main
struct FastScreenApp: App {
    @State private var store = ComputerStore()
    @State private var lock = AppLock()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .lockScreen(for: lock)
                .environment(store)
                .environment(lock)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        lock.lock()
                    }
                }
        }
    }
}
