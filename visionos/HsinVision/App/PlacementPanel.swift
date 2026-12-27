import SwiftUI

struct PlacementPanel: View {
    @ObservedObject var companion: CompanionStore
    @State private var adjustHeight = false

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(spacing: 8) {
                Text("朝向").font(.headline)
                DirectionDial(angle: $companion.placement.yaw).disabled(companion.roomTracking.state.anchorID != nil)
                Button("朝向正面") { companion.placement.yaw = 0 }.disabled(companion.roomTracking.state.anchorID != nil)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("摆放 · " + companion.characterName).font(.headline)
                Text("大小 \(Int(companion.placement.scale * 100))%")
                Slider(value: $companion.placement.scale, in: 0.5...1.5).disabled(companion.roomTracking.state.anchorID != nil)
                positionSlider("左右", value: $companion.placement.x, range: companion.isSpatial ? -3...3 : -0.25...0.25)
                positionSlider("前后", value: $companion.placement.z, range: companion.isSpatial ? -6 ... -1 : -0.2...0.2)
                Toggle("调节高度", isOn: $adjustHeight)
                if adjustHeight { positionSlider("高度", value: $companion.placement.y, range: companion.isSpatial ? 0...1.5 : -0.2...0.2) }
                HStack {
                    Button("位置回中") { companion.placement.x = 0; companion.placement.z = companion.isSpatial ? -2.5 : 0 }
                    Button("全部重置") { companion.placement = ModelPlacement(z: companion.isSpatial ? -2.5 : 0); adjustHeight = false }
                }.disabled(companion.roomTracking.state.anchorID != nil)
                if companion.isSpatial {
                    RoomPlacementPanel(companion: companion, tracking: companion.roomTracking)
                }
                Text(companion.isSpatial ? "手动摆放以进入空间的原点为参考；房间摆放可选择已识别的地面或桌面。摆放时暂停触摸。" : "摆放时暂停触摸反馈。超出窗口边界可能裁切，可重置恢复。")
                    .font(.caption2).foregroundStyle(.secondary)
            }.frame(width: 260)
        }.padding(8)
    }

    private func positionSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(title) \(Int((value.wrappedValue * 100).rounded())) cm").font(.caption)
            Slider(value: value, in: range).disabled(companion.roomTracking.state.anchorID != nil)
        }
    }
}

/// A circular hit area is forgiving for gaze-and-pinch; centre drags keep the last angle.
private struct DirectionDial: View {
    @Binding var angle: Double
    private let diameter: CGFloat = 176

    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.5), lineWidth: 3)
            ForEach(0..<12) { tick in
                Capsule().fill(.secondary).frame(width: 2, height: tick % 3 == 0 ? 12 : 6)
                    .offset(y: -78).rotationEffect(.degrees(Double(tick) * 30))
            }
            Capsule().fill(.tint).frame(width: 4, height: 58)
                .offset(y: -36).rotationEffect(.degrees(angle))
            Circle().fill(.tint).frame(width: 20, height: 20)
                .offset(y: -72).rotationEffect(.degrees(angle))
            Text("\(Int(ModelPlacement.normalizedAngle(angle).rounded()) % 360)°")
                .monospacedDigit().font(.title3).padding(6).background(.regularMaterial, in: Capsule())
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            if let selected = ModelPlacement.dialAngle(x: drag.location.x, y: drag.location.y, centre: diameter / 2) {
                angle = selected
            }
        })
        .accessibilityLabel("角色朝向轮盘")
        .accessibilityValue("\(Int(angle.rounded())) 度")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: angle = ModelPlacement.normalizedAngle(angle + 5)
            case .decrement: angle = ModelPlacement.normalizedAngle(angle - 5)
            @unknown default: break
            }
        }
    }
}
