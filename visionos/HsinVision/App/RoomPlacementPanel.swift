import SwiftUI

struct RoomPlacementPanel: View {
    @ObservedObject var companion: CompanionStore
    @ObservedObject var tracking: SpatialTrackingController
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("房间摆放").font(.headline)
            Text(tracking.message).font(.caption).foregroundStyle(.secondary)
            if companion.fullEnvironment {
                Button("切回真实空间") { companion.fullEnvironment = false }
                Text("在真实空间中识别地面或桌面，才能把角色固定在房间里。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("怎么固定位置？") {
                Text("① 点“识别地面与桌面”，允许房间感知后环顾四周。\n② 等下方出现地面或桌面，站立时点击一项，将角色放上去并固定。\n③ 回到互动面板，可在已确认的支撑范围内行走；跟随、巡游建议先识别房间与物体遮挡。\n④ 要调整大小、朝向或手动位置，先解除位置锚定，再重新摆放。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("识别地面与桌面") { Task { await companion.startRoomTracking() } }
                Button("关闭识别") { companion.stopRoomTracking() }
            }.disabled(companion.fullEnvironment)
            Button("识别房间与物体遮挡") { Task { await companion.startRoomTracking(reconstruct: true) } }
                .disabled(companion.fullEnvironment)
            Text(tracking.reconstructionMessage).font(.caption)
            Toggle("显示房间轮廓", isOn: $tracking.showRoomMesh)
            if tracking.state.canPlace {
                Text(tracking.state.surfaceSummary).font(.caption).foregroundStyle(.secondary)
                if !tracking.surfaces.isEmpty && !tracking.surfaces.contains(where: { $0.supports(radius: companion.spatialBodyRadius) }) {
                    Text("已识别平面，但支撑面积不足；请继续扫描更大范围，或解除锚定后缩小角色。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(tracking.surfaces) { surface in
                let fits = surface.supports(radius: companion.spatialBodyRadius)
                Button {
                    Task { await companion.placeOnRoomSurface(surface.id) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(surface.kind == .floor ? "地面" : "桌面") · \(surface.extent.x * 100, specifier: "%.0f") × \(surface.extent.y * 100, specifier: "%.0f") cm")
                        if !fits { Text("支撑面积不足，请扫描更大范围或缩小角色").font(.caption2) }
                    }
                }.disabled(!fits || !companion.modelReady || companion.posture.phase != .standing || tracking.anchorMutation.busy || !tracking.state.canPlace)
            }
            if tracking.state.anchorID != nil {
                Button("解除位置锚定") { Task { await tracking.releaseAnchor() } }.disabled(tracking.anchorMutation.busy)
                Text("已固定在选定平面，可在有效支撑内行走；调节大小、朝向或手动位置前先解除。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            #if DEBUG && targetEnvironment(simulator)
            Button("载入测试平面") { companion.loadRoomFixtures() }
            Button("载入测试遮挡网格") { Task { await tracking.loadRoomMeshFixtures() } }
            Text("模拟器测试平面不代表真实房间识别。").font(.caption2).foregroundStyle(.secondary)
            #endif
        }
    }
}
