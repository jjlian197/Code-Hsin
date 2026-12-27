// 把源 FBX 循环动作逐帧重定向到心 PMX，输出 18767 协议姿势包序列。
// 机制沿用 bake_ue4_reference_pose.mjs 的关节对方向拟合（已按 A/T 姿势验证），
// 默认沿用 UE5 命名；可选 Mixamo 映射及原地步行／转身预览，保留骨盆摆动。
// 仅限心模型验证；不承诺适配任意 PMX／FBX。
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import * as THREE from 'three';
import {FBXLoader} from 'three/addons/loaders/FBXLoader.js';
import {MMDAnimationHelper} from 'three/addons/animation/MMDAnimationHelper.js';
import {Parser} from '../src/assets/pmx_viewer/lib/three/addons/libs/mmdparser.module.js';
import {createSpatialMesh} from './spatial_sampling.mjs';

const [sourcePath, modelPath, outputDir, poseName] = process.argv.slice(2);
if (!poseName) throw new Error('Usage: node --loader ./tools/node_three_loader.mjs bake_motion_frames.mjs <motion.fbx> <model.pmx> <output-dir> <pose-name> [--stride=N] [--source-rig=mixamo] [--in-place] [--stationary-turn]');
const mixamo = process.argv.includes('--source-rig=mixamo');
const inPlace = process.argv.includes('--in-place');
const stationaryTurn = process.argv.includes('--stationary-turn');
const stride = Math.max(1, Number(process.argv.find(argument => argument.startsWith('--stride='))?.split('=')[1] ?? 5));
if ([sourcePath, modelPath].some(input => path.resolve(input) === path.resolve(outputDir))) throw new Error('Output directory cannot overwrite input');

const readBuffer = filename => {
  const bytes = fs.readFileSync(filename);
  return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
};

const source = new FBXLoader().parse(readBuffer(sourcePath), '');
// Canonicalise both hierarchy and track bindings together: renaming only nodes
// leaves AnimationMixer targeting the old names, which silently produces a static pose.
if (mixamo) {
  const aliases = new Map([['Hips', 'Hips'], ['Spine', 'Spine'], ['Spine1', 'Chest'],
    ['Spine2', 'UpperChest'], ['Neck', 'Neck'], ['Head', 'Head']]);
  for (const side of ['Left', 'Right']) {
    for (const [original, canonical] of [['Shoulder', 'Shoulder'], ['Arm', 'UpperArm'],
      ['ForeArm', 'LowerArm'], ['Hand', 'Hand'], ['UpLeg', 'UpperLeg'],
      ['Leg', 'LowerLeg'], ['Foot', 'Foot'], ['ToeBase', 'Toes']])
      aliases.set(side + original, side + '_' + canonical);
    for (const finger of ['Thumb', 'Index', 'Middle', 'Ring', 'Pinky'])
      for (const [index, segment] of [[1, 'Proximal'], [2, 'Intermediate'], [3, 'Distal']])
        aliases.set(side + 'Hand' + finger + index, side + '_' + finger + segment);
  }
  const canonicalName = name => name.startsWith('mixamorig') ?
    (aliases.get(name.slice('mixamorig'.length)) ?? name) : name;
  source.traverse(node => { node.name = canonicalName(node.name); });
  for (const clip of source.animations) for (const track of clip.tracks) {
    const property = track.name.lastIndexOf('.');
    track.name = canonicalName(track.name.slice(0, property)) + track.name.slice(property);
  }
  source.name = 'PlayerArmature';
}
const animation = source.animations.find(clip => clip.tracks.length);
if (!animation) throw new Error('源 FBX 不含动画轨道');
const frameRate = 60;
const frameCount = Math.round(animation.duration * frameRate) + 1;
const sampledIndices = [];
for (let frame = 0; frame < frameCount; frame += stride) sampledIndices.push(frame);
// 循环闭合帧必须保留，否则接收端在 0.5s 末尾缺少回位依据。
if (sampledIndices[sampledIndices.length - 1] !== frameCount - 1) sampledIndices.push(frameCount - 1);

const vector = () => new THREE.Vector3();
const forwardAcross = (leftName, rightName, lookup) => {
  // 前向 = up × (左→右连线)：大腿连线对脚部内外八与站位姿势不敏感，
  // 已用 T-pose preview 的前臂法与踝线法交叉验证目标前向；脚尖锚会带入内外八偏角，弃用。
  const across = new THREE.Vector3().subVectors(lookup(rightName), lookup(leftName)).setY(0);
  if (across.lengthSq() < 1e-8) throw new Error('左右前向锚点重合：' + leftName);
  return new THREE.Vector3(across.z, 0, -across.x).normalize();
};

// 绑定姿势基准：mixer 启动前抓取。UE5 骨架绑定即 T-pose 站立，
// 朝向锚与根位移基准都取这里，与动作第 0 帧姿势无关（四足动作的首帧下沉因此自动成立）。
source.updateMatrixWorld(true);
const hipsBindPosition = source.getObjectByName('Hips').getWorldPosition(vector()).clone();
const sourceForward = forwardAcross('Left_UpperLeg', 'Right_UpperLeg',
  name => source.getObjectByName(name).getWorldPosition(vector()));
const mixer = new THREE.AnimationMixer(source);
const action = mixer.clipAction(animation);
if (mixamo) { action.setLoop(THREE.LoopOnce, 1); action.clampWhenFinished = true; }
action.play();
mixer.setTime(0);
source.updateMatrixWorld(true);

const model = new Parser().parsePmx(readBuffer(modelPath), true);
const mesh = createSpatialMesh(model), bones = mesh.skeleton.bones;
const target = new Map(bones.map(bone => [bone.name, bone]));
const targetForward = forwardAcross('左足', '右足', name => target.get(name).getWorldPosition(vector()));
const signedYaw = (from, to) => Math.atan2(from.x * to.z - from.z * to.x, from.x * to.x + from.z * to.z);
const yaw = signedYaw(sourceForward, targetForward);
console.log('前向对齐: 源', sourceForward.toArray().map(value => +value.toFixed(3)),
  '目标', targetForward.toArray().map(value => +value.toFixed(3)),
  'yaw(°)', +THREE.MathUtils.radToDeg(yaw).toFixed(2));
// 个别源文件（Resting 系列）没有 PlayerArmature 根节点；回退到场景根等价旋转全部关节。
(source.getObjectByName('PlayerArmature') ?? source).quaternion
  .premultiply(new THREE.Quaternion().setFromAxisAngle(new THREE.Vector3(0, 1, 0), yaw));
source.updateMatrixWorld(true);
let hipsBindRotation;
if (mixamo) {
  action.stop(); source.updateMatrixWorld(true);
  hipsBindRotation = source.getObjectByName('Hips').getWorldQuaternion(new THREE.Quaternion());
  action.reset().play(); mixer.setTime(0); source.updateMatrixWorld(true);
}

// 关节对：源 UE5 命名 → 心 PMX 日文骨名。手指采用 UE5 Proximal/Intermediate/Distal 三节命名。
const pairs = [
  ['Spine', 'Chest', '上半身', '上半身1'],
  ['Chest', 'UpperChest', '上半身1', '上半身2'],
  ['UpperChest', 'Neck', '上半身2', '首'],
  ['Neck', 'Head', '首', '頭'],
];
for (const [side, sideJP] of [['Left_', '左'], ['Right_', '右']]) {
  pairs.push(...[
    ['Shoulder', 'UpperArm', '肩', '腕'], ['UpperArm', 'LowerArm', '腕', 'ひじ'],
    ['LowerArm', 'Hand', 'ひじ', '手首'], ['UpperLeg', 'LowerLeg', '足', 'ひざ'],
    ['LowerLeg', 'Foot', 'ひざ', '足首'], ['Foot', 'Toes', '足首', 'つま先'],
  ].map(([from, to, joint, child]) => [side + from, side + to, sideJP + joint, sideJP + child]));
  pairs.push([side + 'Hand', side + 'IndexProximal', sideJP + '手首', sideJP + '中指１']);
  const fingerJoints = ['Proximal', 'Intermediate', 'Distal'];
  for (const [finger, japanese, digits] of [['Thumb', '親', ['０', '１', '２']], ['Index', '人', ['１', '２', '３']],
    ['Middle', '中', ['１', '２', '３']], ['Ring', '薬', ['１', '２', '３']], ['Pinky', '小', ['１', '２', '３']]]) {
    for (let joint = 0; joint < 2; joint++)
      // 源手指为连写命名（ThumbProximal、IndexIntermediate），与主链的下划线风格不同。
      pairs.push([`${side}${finger}${fingerJoints[joint]}`, `${side}${finger}${fingerJoints[joint + 1]}`,
        sideJP + japanese + '指' + digits[joint], sideJP + japanese + '指' + digits[joint + 1]]);
  }
}

const quaternion = () => new THREE.Quaternion();
const sourcePosition = name => {
  const bone = source.getObjectByName(name);
  if (!bone) throw new Error('缺少源关节 ' + name);
  return bone.getWorldPosition(vector());
};
const targetPosition = name => {
  const bone = target.get(name);
  if (!bone) throw new Error('缺少目标关节 ' + name);
  return bone.getWorldPosition(vector());
};
const grants = new MMDAnimationHelper().createGrantSolver(mesh);
function evaluateGrants() {
  // 每轮先清零再烘焙 Grant 继承，累积会导致皮肤二次旋转（沿用参考姿势工具的注释）。
  for (const grant of mesh.geometry.userData.MMD.grants) bones[grant.index].quaternion.identity();
  grants.update(); mesh.updateMatrixWorld(true); mesh.skeleton.update();
}
function aim([from, to, joint, child]) {
  const desired = sourcePosition(to).sub(sourcePosition(from)).normalize();
  const current = targetPosition(child).sub(targetPosition(joint)).normalize();
  const bone = target.get(joint);
  const world = quaternion().setFromUnitVectors(current, desired).multiply(bone.getWorldQuaternion(quaternion()));
  bone.quaternion.copy(bone.parent.getWorldQuaternion(quaternion()).invert().multiply(world)).normalize();
  mesh.updateMatrixWorld(true);
}

// 根位移：Hips 世界位置相对绑定姿势（T-pose 站立）的差，按 1.65m 归一换算成米。
// 基准用绑定姿势而非动画第 0 帧：站立循环 delta≈0，俯身／四足动作首帧自动下沉。
// yaw 旋转已把源水平系对齐目标前向，三维差值可直接写入 センター 位置通道；
// 顶胯类动作（Doggy）的骨盆摆动在水平 Z 向，Y-only 映射会丢失动作韵律。
const sourceHeights = [];
source.traverse(node => { if (node.name) sourceHeights.push(node.getWorldPosition(vector()).y); });
const sourceHeightUnits = Math.max(...sourceHeights) - Math.min(...sourceHeights);
const metersPerUnit = 1.65 / sourceHeightUnits;
const footNames = ['左足首', '左つま先', '右足首', '右つま先'];
const restingFootHeight = Math.min(...footNames.map(name => target.get(name).getWorldPosition(vector()).y));
const centerBone = bones.find(bone => ['センター', '全ての親'].includes(bone.name));
if (!centerBone) throw new Error('PMX 缺少 センター／全ての親 根骨，无法写入垂直位移');

const scale = 1.65 / (Math.max(...model.vertices.map(vertex => vertex.position[1])) - Math.min(...model.vertices.map(vertex => vertex.position[1])));
const jointPaths = new Map();
function jointPath(index) {
  if (!jointPaths.has(index)) {
    const parent = model.bones[index].parentIndex;
    jointPaths.set(index, (parent >= 0 ? jointPath(parent) + '/' : '') + 'j' + index);
  }
  return jointPaths.get(index);
}
const order = bones.map((_, index) => index).sort((left, right) =>
  jointPath(left).split('/').length - jointPath(right).split('/').length ||
  (jointPath(left) < jointPath(right) ? -1 : jointPath(left) > jointPath(right) ? 1 : 0));
const packetBase = {
  type: 'pose', name: poseName,
  sourceSHA256: crypto.createHash('sha256').update(fs.readFileSync(modelPath)).digest('hex'),
  jointNames: order.map(jointPath),
};

fs.mkdirSync(outputDir, {recursive: true});
const manifest = {poseName, sourcePath: path.resolve(sourcePath), stride, sampledTimes: [], yawRadians: yaw,
  metersPerUnit, sourceRig: mixamo ? "mixamo" : "ue", inPlace, stationaryTurn, frameErrors: [], centerBone: centerBone.name};
let worstError = 0;
const hipsTravelMin = [Infinity, Infinity, Infinity], hipsTravelMax = [-Infinity, -Infinity, -Infinity];
for (const frame of sampledIndices) {
  const timeSeconds = frame / frameRate;
  mixer.setTime(timeSeconds);
  source.updateMatrixWorld(true);
  if (mixamo) {
    const hipsRotation = source.getObjectByName('Hips').getWorldQuaternion(quaternion());
    const worldDelta = hipsRotation.multiply(hipsBindRotation.clone().invert());
    centerBone.quaternion.copy(centerBone.parent.getWorldQuaternion(quaternion()).invert().multiply(worldDelta));
    mesh.updateMatrixWorld(true);
  }
  // 方向拟合避免把 FBX 预旋转带进 PMX 恒等绑定基；Grant 后重拟合与参考姿势工具一致。
  for (let pass = 0; pass < 8; pass++) { for (const pair of pairs) aim(pair); evaluateGrants(); }
  const hipsDeltaMeters = source.getObjectByName('Hips').getWorldPosition(vector())
    .sub(hipsBindPosition).multiplyScalar(metersPerUnit);
  if (inPlace) {
    // Remove travel along forward while retaining the cyclic side sway and vertical bounce.
    hipsDeltaMeters.addScaledVector(targetForward, -hipsDeltaMeters.dot(targetForward));
    if (stationaryTurn) { hipsDeltaMeters.x = 0; hipsDeltaMeters.z = 0; }
  }
  if (mixamo) {
    // A preview keeps the lowest foot landmark at its bind support height. This is
    // not stance-foot locking or a substitute for mesh/sole contact validation.
    const lowestFoot = Math.min(...footNames.map(name => target.get(name).getWorldPosition(vector()).y));
    hipsDeltaMeters.y = (restingFootHeight - lowestFoot) * scale;
  }
  for (let axis = 0; axis < 3; axis++) {
    hipsTravelMin[axis] = Math.min(hipsTravelMin[axis], hipsDeltaMeters.getComponent(axis));
    hipsTravelMax[axis] = Math.max(hipsTravelMax[axis], hipsDeltaMeters.getComponent(axis));
  }
  const centerIndex = bones.indexOf(centerBone);
  const transforms = order.map(index => {
    const bone = bones[index];
    const position = bone.position.toArray().map(value => value * scale);
    if (index === centerIndex) for (let axis = 0; axis < 3; axis++) position[axis] += hipsDeltaMeters.getComponent(axis);
    return [...position, ...bone.quaternion.toArray()];
  });
  if (transforms.some(channel => channel.some(value => !Number.isFinite(value)))) throw new Error('采样出现非有限变换');
  const errors = pairs.map(pair => ({source: pair[0], target: pair[2], degrees:
    THREE.MathUtils.radToDeg(sourcePosition(pair[1]).sub(sourcePosition(pair[0])).angleTo(targetPosition(pair[3]).sub(targetPosition(pair[2]))))}));
  const maximumError = Math.max(...errors.map(entry => entry.degrees));
  worstError = Math.max(worstError, maximumError);
  manifest.sampledTimes.push(+timeSeconds.toFixed(5));
  manifest.frameErrors.push({time: +timeSeconds.toFixed(5), maximumDirectionErrorDegrees: +maximumError.toFixed(4)});
  const packet = {...packetBase, name: `${poseName}_${String(frame).padStart(3, '0')}`, transforms};
  fs.writeFileSync(path.join(outputDir, `frame_${String(frame).padStart(3, '0')}.json`), JSON.stringify(packet));
}
manifest.worstDirectionErrorDegrees = +worstError.toFixed(4);
const roundAxis = bounds => bounds.map(value => +value.toFixed(4));
manifest.hipsTravelMeters = {min: roundAxis(hipsTravelMin), max: roundAxis(hipsTravelMax)};
fs.writeFileSync(path.join(outputDir, 'manifest.json'), JSON.stringify(manifest, null, 2));
console.log(JSON.stringify({frames: sampledIndices.length, stride, yawDegrees: +THREE.MathUtils.radToDeg(yaw).toFixed(2),
  worstDirectionErrorDegrees: manifest.worstDirectionErrorDegrees,
  centerBone: centerBone.name, hipsTravelMeters: manifest.hipsTravelMeters,
  outputDir}, null, 2));
