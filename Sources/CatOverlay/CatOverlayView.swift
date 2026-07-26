import SceneKit
import SwiftUI

// MARK: - Kill switch

enum CatOverlaySettings {
    /// Set from launch arguments by the app entry point before any UI is built.
    /// When true the overlay never builds a scene and renders nothing at all.
    static var disabled = false
}

// MARK: - Merge hook

enum CatOverlay {
    /// Weak so a dismissed overlay deallocates normally; a nil controller is a no-op.
    @MainActor private static weak var controller: CatSceneController?

    @MainActor static func register(_ controller: CatSceneController) {
        CatOverlay.controller = controller
    }

    @MainActor static func unregister(_ controller: CatSceneController) {
        if CatOverlay.controller === controller { CatOverlay.controller = nil }
    }

    /// Called by the UI on every merge — the cat does a small delighted hop.
    @MainActor static func notifyMerge() {
        controller?.hop()
    }
}

// MARK: - Overlay

/// A transparent, non-interactive SceneKit layer with one tiny cat wandering
/// across the whole screen.
///
/// Everything about it is optional: if `CatOverlaySettings.disabled` is set, or
/// if the scene fails to build for any reason, the body is `EmptyView` and the
/// rest of the app is untouched.
struct CatOverlayView: View {
    /// Set by the host while the overlay is faded out (dialog up, or a
    /// non-game page): the scene freezes so an invisible SCNView stops
    /// rendering a full-screen MSAA pass nobody can see.
    var isHidden: Bool = false

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var host = CatOverlayHost()

    private var shouldPause: Bool { isHidden || scenePhase != .active }

    var body: some View {
        if !CatOverlaySettings.disabled, let controller = host.controller {
            GeometryReader { proxy in
                CatSceneRepresentable(controller: controller, size: proxy.size)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                CatOverlay.register(controller)
                controller.start()
                controller.setPaused(shouldPause)
            }
            .onDisappear {
                CatOverlay.unregister(controller)
                controller.stop()
            }
            .onChange(of: shouldPause) { _, paused in
                // Freeze every action while backgrounded, transitioning,
                // or faded out behind a dialog / another page.
                controller.setPaused(paused)
            }
        } else {
            EmptyView()
        }
    }
}

// MARK: - Scene ownership

/// Builds the scene exactly once for the lifetime of the overlay. `controller`
/// is nil whenever the cat must not exist (disabled, or setup failed).
private final class CatOverlayHost: ObservableObject {
    let controller: CatSceneController?

    init() {
        controller = CatOverlaySettings.disabled ? nil : CatSceneController.make()
    }
}

// MARK: - UIKit bridge

private struct CatSceneRepresentable: UIViewRepresentable {
    let controller: CatSceneController
    let size: CGSize

    func makeUIView(context: Context) -> SCNView {
        let view = controller.makeView()
        controller.update(size: size)
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        controller.update(size: size)
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator: ()) {
        uiView.isPlaying = false
        uiView.scene = nil
    }
}
