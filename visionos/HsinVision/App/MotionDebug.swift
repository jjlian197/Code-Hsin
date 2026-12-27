import Foundation
@preconcurrency import Network
import RealityKit

struct MotionDebugCommand: Codable {
    let type: String
    var token: String?
    var name: String?
    var sourceSHA256: String?
    var jointNames: [String]?
    /// Complete local joint transforms: x,y,z,qx,qy,qz,qw, in meters.
    var transforms: [[Float]]?
    /// Clip playback: frameTimes are seconds from clip start; framesBinary is base64 of
    /// little-endian per-joint records (3×Float32 position meters, 4×Int16 quaternion / 32767).
    var frameTimes: [Double]?
    var framesBinary: String?
    var loops: Bool?
    var contactJointNames: [String]?
    var cycleDistanceMeters: Double?
    var travelDistances: [Double]?
    var turnProgress: [Double]?
    var gaitJointNames: [String]?
}

enum MotionDebugError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
}

/// 内置动作库条目：build_vision_motion_library 生成的 Library/index.json。
/// 文件本体是与 Mac 发送一致的 clip／pose 命令 JSON，点播走同一条验证与渲染路径。
struct MotionLibraryEntry: Identifiable, Decodable {
    let name: String
    let category: String
    let frames: Int
    let durationSeconds: Double
    let loops: Bool
    let label: String
    var id: String { name }
    var title: String { name.replacingOccurrences(of: "_", with: " ") }
}

/// One newline-delimited JSON request per TCP connection; replies acknowledge main-thread writes.
@MainActor
final class MotionDebugServer {
    static let port: UInt16 = 18767
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var deadlines: [UUID: DispatchWorkItem] = [:]
    private let maximumBytes = 2 * 1024 * 1024
    var onState: ((String) -> Void)?
    var onCommand: ((MotionDebugCommand) throws -> [String: Any])?
    private(set) var pairingCode = ""

    func start() throws {
        stop()
        pairingCode = UUID().uuidString.lowercased()
        let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.port)!)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready: self?.onState?("动作调试已开启 · 端口 \(Self.port)")
                case .failed(let error): self?.stop(); self?.onState?("动作调试连接失败：\(error.localizedDescription)")
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.start(queue: .main)
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel(); listener = nil
        for deadline in deadlines.values { deadline.cancel() }
        deadlines.removeAll()
        for connection in connections.values { connection.cancel() }
        connections.removeAll(); pairingCode = ""
    }

    private func close(_ identity: UUID) {
        deadlines.removeValue(forKey: identity)?.cancel()
        connections.removeValue(forKey: identity)?.cancel()
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < 4 else { connection.cancel(); return }
        let identity = UUID()
        connections[identity] = connection
        let deadline = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.close(identity) } }
        deadlines[identity] = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: deadline)
        connection.start(queue: .main)
        receive(connection, identity: identity, buffered: Data())
    }

    private func receive(_ connection: NWConnection, identity: UUID, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] bytes, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, self.connections[identity] != nil else { return }
                var accumulated = buffered
                if let bytes { accumulated.append(bytes) }
                guard accumulated.count <= self.maximumBytes else { self.close(identity); return }
                if let newline = accumulated.firstIndex(of: 10) {
                    var response: [String: Any]
                    do {
                        let command = try JSONDecoder().decode(MotionDebugCommand.self, from: accumulated[..<newline])
                        guard command.token == self.pairingCode else { throw MotionDebugError.invalid("配对码错误") }
                        guard let handler = self.onCommand else { throw MotionDebugError.invalid("模型尚未就绪") }
                        response = try handler(command); response["ok"] = true
                    } catch { response = ["ok": false, "error": error.localizedDescription] }
                    guard var reply = try? JSONSerialization.data(withJSONObject: response) else { self.close(identity); return }
                    reply.append(10)
                    connection.send(content: reply, completion: .contentProcessed { [weak self] _ in
                        MainActor.assumeIsolated { self?.close(identity) }
                    })
                } else if complete || error != nil { self.close(identity) }
                else { self.receive(connection, identity: identity, buffered: accumulated) }
            }
        }
    }
}

/// Imported clips can expose a named pose while rendering the ModelEntity default palette.
@MainActor
func findRenderedSkeleton(_ character: Entity, jointNames: [String],
                          jointCount: Int) -> (Entity, SkeletalPose)? {
    if let component = character.components[SkeletalPosesComponent.self] {
        for candidate in component.poses where candidate.jointNames == jointNames && candidate.jointTransforms.count == jointCount {
            return (character, candidate)
        }
    }
    for child in character.children {
        if let found = findRenderedSkeleton(child, jointNames: jointNames, jointCount: jointCount) { return found }
    }
    return nil
}

@MainActor
func writeRenderedSkeletalPose(_ pose: SkeletalPose, to rig: Entity,
                              writeModelPalette: Bool, synchronizeComponent: Bool = false) {
    if let model = rig as? ModelEntity, writeModelPalette {
        model.jointTransforms = Array(pose.jointTransforms)
        if !synchronizeComponent { return }
    }
    if var component = rig.components[SkeletalPosesComponent.self] {
        component.poses.set(pose); rig.components.set(component)
    }
}

/// External render override held across scene frames so animation/physics cannot overwrite it.
/// Single poses ignore the timestamp; clips sample their timeline with it.
@MainActor
protocol HeldExternalPose: AnyObject {
    var name: String { get }
    func write(at uptime: Double)
    var snapshot: [String: Any] { get }
}

/// Hold a neutral external pose every scene frame so animation/physics cannot overwrite it.
@MainActor
final class RuntimeMotionPose: HeldExternalPose {
    private let rig: Entity
    private var pose: SkeletalPose
    let name: String

    init(character: Entity, command: MotionDebugCommand, expectedHash: String) throws {
        guard (command.name ?? "external_pose").count <= 128 else { throw MotionDebugError.invalid("姿势名称过长") }
        guard command.sourceSHA256 == expectedHash else { throw MotionDebugError.invalid("姿势与当前模型指纹不匹配") }
        guard let names = command.jointNames, let channels = command.transforms,
              !names.isEmpty, names.count <= 2048, names.count == channels.count, Set(names).count == names.count,
              channels.allSatisfy({ values in
                  guard values.count == 7, values.allSatisfy(\.isFinite), values.prefix(3).allSatisfy({ abs($0) <= 10 }) else { return false }
                  let norm = values.suffix(4).reduce(Float(0)) { $0 + $1 * $1 }
                  return abs(norm - 1) < 0.01
              }) else { throw MotionDebugError.invalid("姿势骨骼或变换无效") }
        guard let (entity, matched) = findRenderedSkeleton(character, jointNames: names, jointCount: channels.count) else {
            throw MotionDebugError.invalid("渲染骨架与姿势不匹配")
        }
        rig = entity; pose = matched; name = command.name ?? "external_pose"
        for index in channels.indices {
            let values = channels[index]
            pose.jointTransforms[index] = Transform(scale: matched.jointTransforms[index].scale,
                rotation: simd_quatf(vector: SIMD4(values[3], values[4], values[5], values[6])).normalized,
                translation: SIMD3(values[0], values[1], values[2]))
        }
    }

    func write(at uptime: Double) {
        writeRenderedSkeletalPose(pose, to: rig, writeModelPalette: true, synchronizeComponent: true)
    }

    var snapshot: [String: Any] {
        let rendered = (rig as? ModelEntity)?.jointTransforms ?? Array(pose.jointTransforms)
        let error = zip(rendered, pose.jointTransforms).map {
            max(simd_distance($0.translation, $1.translation), min(simd_length($0.rotation.vector - $1.rotation.vector), simd_length($0.rotation.vector + $1.rotation.vector)))
        }.max() ?? 0
        return ["pose": name, "joints": rendered.count, "renderReadbackMaximumError": error,
                "renderPaletteVerified": rig is ModelEntity]
    }
}

/// Interpolate an uploaded clip every scene frame so the Mac can disconnect after one upload.
/// Records are little-endian; the sending Mac and visionOS devices are both little-endian.
@MainActor
final class RuntimeMotionClip: HeldExternalPose {
    private static let recordBytes = 20
    private static let quaternionScale: Float = 32767
    private let rig: Entity
    private var sampledPose: SkeletalPose
    private let frames: [[Transform]]
    private let frameTimes: [Double]
    private let sourceDurationSeconds: Double
    private var loopLegSeamRadians = 0.0
    private let loops: Bool
    private let startedAt: Double
    private(set) var lastFrameIndex = 0
    private var sampledSeconds = 0.0
    private var blendProgress: Float = 1
    private(set) var entryTimeSeconds: Double = 0
    private(set) var entryTravelDistance: Double = 0
    private(set) var firstPoseErrorRadians: Double = 0
    private(set) var entryPoseErrorRadians: Double = 0
    private let startingTransforms: [Transform]
    private let jointNames: [String]
    private let contactIndices: [Int]
    private let rootIndex: Int?
    private var stanceLock = SpatialStanceLock()
    private(set) var stanceSlip: Float = 0
    let cycleDistanceMeters: Double
    private let travelDistances: [Double]
    var travelDistance: Double { travelDistances.last ?? 0 }
    let name: String

    var durationSeconds: Double { frameTimes.last ?? 0 }

    init(character: Entity, command: MotionDebugCommand, expectedHash: String, uptime: Double) throws {
        guard (command.name ?? "external_clip").count <= 128 else { throw MotionDebugError.invalid("片段名称过长") }
        guard command.sourceSHA256 == expectedHash else { throw MotionDebugError.invalid("片段与当前模型指纹不匹配") }
        guard let names = command.jointNames, let times = command.frameTimes, let binaryBase64 = command.framesBinary,
              !names.isEmpty, names.count <= 2048, Set(names).count == names.count,
              times.count >= 2, times.count <= 1024, times.allSatisfy(\.isFinite), abs(times[0]) < 1e-9,
              zip(times, times.dropFirst()).allSatisfy({ $0.1 > $0.0 }) else {
            throw MotionDebugError.invalid("片段骨架或时间轴无效")
        }
        guard let records = Data(base64Encoded: binaryBase64),
              records.count == names.count * times.count * Self.recordBytes else {
            throw MotionDebugError.invalid("片段数据长度与骨架不匹配")
        }
        guard let (entity, matched) = findRenderedSkeleton(character, jointNames: names, jointCount: names.count) else {
            throw MotionDebugError.invalid("渲染骨架与片段不匹配")
        }
        rig = entity
        name = command.name ?? "external_clip"
        sourceDurationSeconds = times.last ?? 0
        loops = command.loops ?? true
        startedAt = uptime
        sampledPose = matched
        jointNames = names
        let rendered = (entity as? ModelEntity)?.jointTransforms ?? []
        startingTransforms = rendered.count == names.count ? rendered : Array(matched.jointTransforms)
        let contactNames = command.contactJointNames ?? []
        contactIndices = contactNames.compactMap { names.firstIndex(of: $0) }
        rootIndex = contactNames.first.flatMap { names.firstIndex(of: String($0.split(separator: "/")[0])) }
        cycleDistanceMeters = command.cycleDistanceMeters ?? 0
        travelDistances = command.travelDistances ?? []
        guard travelDistances.isEmpty || SpatialTravelCurve(distances: travelDistances, times: times).valid else {
            throw MotionDebugError.invalid("起停位移曲线无效")
        }
        var decoded: [[Transform]] = []
        decoded.reserveCapacity(times.count)
        try records.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for frameIndex in times.indices {
                // 每帧从匹配姿势出发，仅替换旋转与平移：保持渲染骨架的初始缩放。
                var transforms = Array(matched.jointTransforms)
                for joint in names.indices {
                    let record = (frameIndex * names.count + joint) * Self.recordBytes
                    let translation = SIMD3<Float>(
                        Float(bitPattern: buffer.loadUnaligned(fromByteOffset: record, as: UInt32.self)),
                        Float(bitPattern: buffer.loadUnaligned(fromByteOffset: record + 4, as: UInt32.self)),
                        Float(bitPattern: buffer.loadUnaligned(fromByteOffset: record + 8, as: UInt32.self)))
                    let vector = SIMD4<Float>(
                        Float(Int16(bitPattern: buffer.loadUnaligned(fromByteOffset: record + 12, as: UInt16.self))) / Self.quaternionScale,
                        Float(Int16(bitPattern: buffer.loadUnaligned(fromByteOffset: record + 14, as: UInt16.self))) / Self.quaternionScale,
                        Float(Int16(bitPattern: buffer.loadUnaligned(fromByteOffset: record + 16, as: UInt16.self))) / Self.quaternionScale,
                        Float(Int16(bitPattern: buffer.loadUnaligned(fromByteOffset: record + 18, as: UInt16.self))) / Self.quaternionScale)
                    // 量化四元数的模长偏差由 int16 精度决定；沿用姿势包验证的 0.01 阈值。
                    guard translation.x.isFinite, translation.y.isFinite, translation.z.isFinite,
                          abs(simd_length(vector) - 1) < 0.01 else {
                        throw MotionDebugError.invalid("片段第 \(frameIndex) 帧变换无效")
                    }
                    transforms[joint] = Transform(scale: matched.jointTransforms[joint].scale,
                        rotation: simd_quatf(vector: vector).normalized, translation: translation)
                }
                decoded.append(transforms)
            }
        }
        var playbackTimes = times
        if command.name == "locomotion_walk", command.loops == true, let first = decoded.first {
            // Preserve the authored last pose, then interpolate back to the first
            // over one source interval instead of snapping across the loop boundary.
            let closingInterval = times[times.count - 1] - times[times.count - 2]
            playbackTimes.append((times.last ?? 0) + closingInterval)
            decoded.append(first)
        }
        frameTimes = playbackTimes
        frames = decoded
        if name == "locomotion_walk" || name == "locomotion_stop" {
            let matchingNames = command.gaitJointNames ?? []
            let matchingIndices = matchingNames.compactMap { names.firstIndex(of: $0) }
            guard matchingIndices.count == 6, Set(matchingIndices).count == 6 else {
                throw MotionDebugError.invalid("步态相位关节缺失")
            }
            let reference = matchingIndices.map { startingTransforms[$0].rotation.vector }
            if name == "locomotion_walk", let first = frames.first, let last = frames.last {
                loopLegSeamRadians = sqrt(SpatialGaitPoseMatcher.meanSquaredAngle(
                    matchingIndices.map { first[$0].rotation.vector }, matchingIndices.map { last[$0].rotation.vector }))
            }
            let candidates = frameTimes.indices.filter { name == "locomotion_walk" ? $0 < frameTimes.count - 1 : frameTimes[$0] <= 0.2 }
            func error(_ index: Int) -> Double {
                SpatialGaitPoseMatcher.meanSquaredAngle(reference, matchingIndices.map { frames[index][$0].rotation.vector })
            }
            let selected = candidates.min { error($0) < error($1) } ?? 0
            entryTimeSeconds = frameTimes[selected]
            entryTravelDistance = travelDistances.isEmpty ? 0 : travelDistances[selected]
            firstPoseErrorRadians = sqrt(error(0)); entryPoseErrorRadians = sqrt(error(selected))
        }
    }

    func write(at uptime: Double) { write(at: uptime, poseGain: 1) }

    func write(at uptime: Double, poseGain: Float, blendElapsed: Double? = nil) {
        var elapsed = max(0, uptime - startedAt)
        if loops, durationSeconds > 0 { elapsed.formTruncatingRemainder(dividingBy: durationSeconds) }
        else { elapsed = min(elapsed, durationSeconds) }
        // One-shot start/stop/turn clips hold their final pose, never extrapolate beyond it.
        sampledSeconds = elapsed
        var upper = 1
        while upper < frameTimes.count - 1 && frameTimes[upper] <= elapsed { upper += 1 }
        lastFrameIndex = upper
        let lower = upper - 1
        let span = frameTimes[upper] - frameTimes[lower]
        let alpha = span > 0 ? Float((elapsed - frameTimes[lower]) / span) : 0
        for joint in sampledPose.jointTransforms.indices {
            let from = frames[lower][joint], to = frames[upper][joint]
            sampledPose.jointTransforms[joint] = Transform(
                scale: from.scale,
                rotation: simd_slerp(from.rotation, to.rotation, alpha),
                translation: from.translation + (to.translation - from.translation) * alpha)
        }
        if name.hasPrefix("locomotion_turn_") && poseGain < 1 {
            for joint in sampledPose.jointTransforms.indices {
                let base = frames[0][joint], target = sampledPose.jointTransforms[joint]
                sampledPose.jointTransforms[joint] = Transform(scale: target.scale,
                    rotation: simd_slerp(base.rotation, target.rotation, max(0, poseGain)),
                    translation: base.translation + (target.translation - base.translation) * max(0, poseGain))
            }
        }
        if name.hasPrefix("locomotion_") {
            let blend = min(1, Float(max(0, blendElapsed ?? (uptime - startedAt)) / 0.18))
            blendProgress = blend
            if blend < 1 {
                for joint in sampledPose.jointTransforms.indices {
                    let start = startingTransforms[joint], target = sampledPose.jointTransforms[joint]
                    sampledPose.jointTransforms[joint] = Transform(scale: target.scale,
                        rotation: simd_slerp(start.rotation, target.rotation, blend),
                        translation: start.translation + (target.translation - start.translation) * blend)
                }
            } else if !name.hasPrefix("locomotion_turn_") { lockStanceFoot() }
        }
        writeRenderedSkeletalPose(sampledPose, to: rig, writeModelPalette: true, synchronizeComponent: true)
    }

    private func lockStanceFoot() {
        guard contactIndices.count == 2, let rootIndex else { return }
        var cached: [Int: simd_float4x4] = [:]
        func jointMatrix(_ index: Int) -> simd_float4x4 {
            if let matrix = cached[index] { return matrix }
            var matrix = sampledPose.jointTransforms[index].matrix
            if let separator = jointNames[index].lastIndex(of: "/"),
               let parent = jointNames.firstIndex(of: String(jointNames[index][..<separator])) {
                matrix = jointMatrix(parent) * matrix
            }
            cached[index] = matrix
            return matrix
        }
        let world = rig.transformMatrix(relativeTo: nil)
        let feet = contactIndices.map { index -> SIMD3<Float> in
            let point = world * jointMatrix(index).columns.3
            return SIMD3<Float>(point.x, point.y, point.z)
        }
        let correction = stanceLock.update(feet: feet, at: ProcessInfo.processInfo.systemUptime)
        let local = simd_inverse(world) * SIMD4<Float>(correction, 0)
        sampledPose.jointTransforms[rootIndex].translation += SIMD3<Float>(local.x, local.y, local.z)
        stanceSlip = stanceLock.slip
    }

    var snapshot: [String: Any] {
        let rendered = (rig as? ModelEntity)?.jointTransforms ?? Array(sampledPose.jointTransforms)
        let error = zip(rendered, sampledPose.jointTransforms).map {
            max(simd_distance($0.translation, $1.translation), min(simd_length($0.rotation.vector - $1.rotation.vector), simd_length($0.rotation.vector + $1.rotation.vector)))
        }.max() ?? 0
        let heading = rootIndex.map { rendered[$0].rotation.vector } ?? SIMD4<Float>(0, 0, 0, 1)
        let localHeading = atan2(2 * (heading.w * heading.y + heading.x * heading.z), 1 - 2 * (heading.y * heading.y + heading.z * heading.z))
        return ["blendProgress": blendProgress, "entryTimeSeconds": entryTimeSeconds, "entryPoseErrorRadians": entryPoseErrorRadians,
                "firstPoseErrorRadians": firstPoseErrorRadians, "localHeading": localHeading, "clip": name, "frames": frameTimes.count, "durationSeconds": durationSeconds,
                "loop": loops, "frameIndex": lastFrameIndex, "joints": rendered.count,
                "loopClosureSeconds": durationSeconds - sourceDurationSeconds, "loopLegSeamRadians": loopLegSeamRadians,
                "sampledSeconds": sampledSeconds, "stanceSlip": stanceSlip, "cycleDistanceMeters": cycleDistanceMeters,
                "stanceSwitches": stanceLock.switches, "maximumStanceSwitchJumpMeters": stanceLock.maximumSwitchJump,
                "rootTransform": rendered.first.map { [$0.translation.x, $0.translation.y, $0.translation.z,
                    $0.rotation.vector.x, $0.rotation.vector.y, $0.rotation.vector.z, $0.rotation.vector.w] } ?? [],
                "renderReadbackMaximumError": error, "renderPaletteVerified": rig is ModelEntity]
    }
}
