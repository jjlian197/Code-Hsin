import SwiftUI

@main
struct HsinVisionApp: App {
    @StateObject private var companion = CompanionStore()

    init() { SpatialPanelHandleComponent.registerComponent(); RoomSurfaceTargetComponent.registerComponent() }

    var body: some Scene {
        // visionOS initially requests an application window role, even for a volume companion.
        WindowGroup(id: "launcher") {
            LauncherView().environmentObject(companion)
                .onOpenURL { url in companion.applyPairingURI(url.absoluteString, autoPair: true) }
        }
        .defaultSize(width: 360, height: 240)

        WindowGroup(id: "companion") {
            CompanionView().environmentObject(companion)
                .onOpenURL { url in companion.applyPairingURI(url.absoluteString, autoPair: true) }
        }
        .windowStyle(.volumetric)
        .defaultSize(width: 0.95, height: 1.15, depth: 0.8, in: .meters)

        ImmersiveSpace(id: "hsin-immersive") {
            ImmersiveCompanionView().environmentObject(companion)
        }
        .immersionStyle(selection: $companion.immersionStyle, in: .mixed, .full)
    }
}

private struct LauncherView: View {
    @EnvironmentObject private var companion: CompanionStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var opening = false

    var body: some View {
        VStack(spacing: 12) {
            Text("心 · 空间伙伴").font(.title)
            if companion.isSpatial {
                Button("召回控制面板", systemImage: "arrow.uturn.backward") { companion.recallSpatialPanel() }
                Button("恢复默认界面布局") { companion.resetSpatialPanel() }
                SpatialModeButton()
            } else { Button("打开空间伙伴") { openCompanion() } }
        }
        .task { if !companion.isSpatial { openCompanion() } }
    }

    private func openCompanion() {
        guard !opening else { return }
        opening = true
        openWindow(id: "companion")
        // Wait until the volume owns a scene before dismissing the launch window.
        Task {
            try? await Task.sleep(for: .seconds(1))
            dismissWindow(id: "launcher")
        }
    }
}
