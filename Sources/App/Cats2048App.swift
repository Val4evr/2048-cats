import SwiftUI

@main
struct Cats2048App: App {
    @StateObject private var store: GameStore
    @StateObject private var nav = Nav()

    init() {
        ParchmentSliderStyle.apply()
        let config = LaunchConfig.parse(ProcessInfo.processInfo.arguments)
        if let config {
            if config.resetDefaults {
                UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "dev.valprok.cats2048")
            }
            CatOverlaySettings.disabled = config.disableCatOverlay
            AudioManager.shared.enabled = !config.disableAudio
        }
        _store = StateObject(wrappedValue: GameStore(launchConfig: config))
    }

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(store)
                .environmentObject(nav)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        }
    }
}
