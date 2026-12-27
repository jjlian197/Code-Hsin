import {makeRig, channel, apply, worldPosition, aemeathBodyMapping, retargetWorldFrame, readSkinSamples, skinnedMinimumY as minimumSkinY} from './spatial_world_retarget.mjs';
import {clothBone, spatialClothConfig} from './spatial_cloth_config.mjs';
import {spatialHsinIdentity} from './spatial_hsin_identity.mjs';
// Retarget calibrated body poses in world space; Aemeath's local GLB axes differ from PMX.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import * as THREE from '../src/assets/pmx_viewer/lib/three/three.module.js';

const [modelPath, desktopPath, sourcePath, outputPath] = process.argv.slice(2);
if (!outputPath) throw new Error('Usage: bake_aemeath_interactions.mjs aemeath.glb desktop.json hsin-interactions.json output.json');
const raw = fs.readFileSync(modelPath);
const digest = crypto.createHash('sha256').update(raw).digest('hex');
if (digest !== '9fad847916728e0b293c78998173fb96ad3fd00ed66ea923a3886acd032420ed') throw new Error('Uncalibrated Aemeath GLB');
const destination = fs.existsSync(outputPath) ? fs.realpathSync(outputPath) : path.resolve(outputPath);
if ([modelPath, desktopPath, sourcePath].some(source => fs.realpathSync(source) === destination)) throw new Error('Output cannot overwrite source');
const model = JSON.parse(raw.toString('utf8', 20, 20 + raw.readUInt32LE(12)));
const binary = raw.subarray(28 + raw.readUInt32LE(12));
const desktop = JSON.parse(fs.readFileSync(desktopPath));
const source = JSON.parse(fs.readFileSync(sourcePath));
if (spatialHsinIdentity(source.sha256).form !== 'first') throw new Error('Uncalibrated source pose');
const parents = new Map(model.nodes.flatMap((node, index) => (node.children ?? []).map(child => [child, index])));
const target = makeRig(model.nodes.map((node, index) => ({...node, parent: parents.get(index) ?? -1})));
const origin = makeRig(source.bones);
const targetRest = channel(target);
const idlePartial = desktop.motions.find(motion => motion.name === 'idle').frames[0];
apply(target, idlePartial);
const targetIdle = channel(target);
const sourceIdle = source.motions.find(motion => motion.name === 'idle').frames[0];
apply(origin, sourceIdle);
const originalWorld = origin.nodes.map(bone => bone.getWorldQuaternion(new THREE.Quaternion()));
const targetWorld = target.nodes.map(bone => bone.getWorldQuaternion(new THREE.Quaternion()));
const heightRatio = worldPosition(target, '頭').y / worldPosition(origin, '頭').y;
const mapping = aemeathBodyMapping(target.names, origin.names);
const sourceParents = source.bones.map(bone => bone.parent);
const ordered = [];
const visit = bone => { if (bone !== target.root) ordered.push(target.nodes.indexOf(bone)); bone.children.forEach(visit); };
visit(target.root);
const blend = (frame, pose, weight) => frame.map((values, index) => [index,
  ...new THREE.Vector3().fromArray(values, 1).lerp(new THREE.Vector3().fromArray(pose[index], 1), weight).toArray(),
  ...new THREE.Quaternion().fromArray(values, 4).slerp(new THREE.Quaternion().fromArray(pose[index], 4), weight).toArray()]);
const names = {heart: 'finger_heart', cross: 'crossed_arms', idle: 'idle_breathing'};
const motions = desktop.motions.map(motion => {
  const frames = motion.frames.map((frame, index) => {
    apply(target, targetIdle); apply(target, frame);
    let completed = channel(target);
    if (!motion.looping) {
      const seconds = index / 30;
      completed = blend(completed, targetIdle, 1 - THREE.MathUtils.smoothstep(seconds, 0, .3));
      completed = blend(completed, targetIdle, THREE.MathUtils.smoothstep(seconds, motion.duration - .35, motion.duration));
    }
    return completed;
  });
  return {...motion, name: names[motion.name] ?? motion.name, frames};
});
motions.push({name: 'idle', duration: 6, looping: true, frames: Array.from({length: 181}, () => structuredClone(targetIdle))});
const setWorldRotation = (bone, desired) => {
  bone.quaternion.copy(bone.parent.getWorldQuaternion(new THREE.Quaternion()).invert().multiply(desired));
  target.root.updateMatrixWorld(true);
};
const aimArm = (suffix, goal, strength) => {
  const wrist = target.nodes[target.names.get('手首' + suffix)];
  const destination = wrist.getWorldPosition(new THREE.Vector3()).lerp(goal, strength);
  // CCD uses the target bone lengths and parent world frames, never PMX local angles.
  for (let iteration = 0; iteration < 8; iteration++) {
    for (const name of ['ひじ', '腕', '肩']) {
      const bone = target.nodes[target.names.get(name + suffix)];
      const pivot = bone.getWorldPosition(new THREE.Vector3());
      const current = wrist.getWorldPosition(new THREE.Vector3()).sub(pivot);
      const desired = destination.clone().sub(pivot);
      if (current.lengthSq() > 1e-8 && desired.lengthSq() > 1e-8) {
        const delta = new THREE.Quaternion().setFromUnitVectors(current.normalize(), desired.normalize());
        setWorldRotation(bone, delta.multiply(bone.getWorldQuaternion(new THREE.Quaternion())));
      }
    }
  }
};
const palmFrame = (rig, wristName, middleName, indexName, littleName) => {
  const up = worldPosition(rig, middleName).sub(worldPosition(rig, wristName)).normalize();
  const across = worldPosition(rig, indexName).sub(worldPosition(rig, littleName)).normalize();
  const normal = new THREE.Vector3().crossVectors(across, up).normalize();
  const side = new THREE.Vector3().crossVectors(up, normal).normalize();
  return new THREE.Quaternion().setFromRotationMatrix(new THREE.Matrix4().makeBasis(side, up, normal));
};
const retarget = (sourceFrame, support) => {
  retargetWorldFrame({origin, target, sourceFrame, sourceIdle, targetIdle, originalWorld, targetWorld,
    ordered, mapping, sourceParents, targetParents: parents, heightRatio});
  if (support > 0) {
    for (const [suffix, prefix] of [['.L', '左'], ['.R', '右']]) {
      const goal = worldPosition(origin, prefix + '手首').sub(worldPosition(origin, '頭')).multiplyScalar(heightRatio).add(worldPosition(target, '頭'));
      aimArm(suffix, goal, support);
      const wrist = target.nodes[target.names.get('手首' + suffix)];
      const desiredFrame = palmFrame(origin, prefix + '手首', prefix + '中指２', prefix + '人指１', prefix + '小指１');
      const currentFrame = palmFrame(target, '手首' + suffix, '中指２' + suffix, '人指１' + suffix, '小指１' + suffix);
      const correction = new THREE.Quaternion().slerp(desiredFrame.multiply(currentFrame.invert()), support);
      setWorldRotation(wrist, correction.multiply(wrist.getWorldQuaternion(new THREE.Quaternion())));
    }
  }
  return channel(target);
};
// Sample real linear-skinned vertices for fixed all-motion bounds, using this GLB's inverse binds.
const {skin, inverse, vertices} = readSkinSamples(model, binary);
const physicalVertices = vertices.filter(vertex => [12, 13, 15].includes(vertex.primitiveIndex));
const skinnedMinimumY = frame => {
  apply(target, frame);
  return minimumSkinY(target, skin, inverse, physicalVertices);
};
const standingFloor = skinnedMinimumY(targetIdle);
const groundFrame = (frame, planted) => {
  const minimum = skinnedMinimumY(frame);
  const correction = planted ? standingFloor - minimum : Math.max(0, standingFloor - minimum);
  // Solve in world Y on the skeleton root, leaving the scene's position/scale and floor fixed.
  // Hair and ribbons are excluded from support; their ground collision belongs to later physics.
  const root = target.nodes[target.names.get('全ての親')];
  root.position.add(new THREE.Vector3(0, correction, 0).applyQuaternion(root.parent.getWorldQuaternion(new THREE.Quaternion()).invert()));
  target.root.updateMatrixWorld(true);
  return channel(target);
};
let lying;
for (const name of ['side_lying', 'lie_down', 'get_up', 'treadmill_running']) {
  const motion = source.motions.find(candidate => candidate.name === name);
  const frames = motion.frames.map((frame, index) => {
    const seconds = index / 30;
    const support = name === 'side_lying' ? 1 : name === 'lie_down' ? THREE.MathUtils.smoothstep(seconds, 2.5, 6) : name === 'get_up' ? 1 - THREE.MathUtils.smoothstep(seconds, 1, 4) : 0;
    let captured = groundFrame(retarget(frame, support), name !== 'treadmill_running');
    if (name === 'side_lying') return captured;
    const beginning = name === 'get_up' ? lying : targetIdle;
    const ending = name === 'lie_down' ? lying : targetIdle;
    captured = blend(captured, beginning, 1 - THREE.MathUtils.smoothstep(seconds, 0, .35));
    return blend(captured, ending, THREE.MathUtils.smoothstep(seconds, motion.duration - .6, motion.duration));
  });
  if (name === 'side_lying') lying = frames[0];
  motions.push({...motion, frames});
}
const regions = [{name: 'head', bone: '頭', radius: .1}, {name: 'left_hand', bone: '手首.L', radius: .065},
  {name: 'right_hand', bone: '手首.R', radius: .065}, {name: 'chest', bone: '上半身2', radius: .12}, {name: 'body', bone: '下半身', radius: .14}];
const touchFrames = Object.fromEntries(motions.map(motion => [motion.name, motion.frames.map(frame => {
  apply(target, frame); return regions.map(region => worldPosition(target, region.bone).toArray());
})]));
const bounds = new THREE.Box3();
for (const motion of motions) {
  for (let index = 0; index < motion.frames.length; index += 15) {
    apply(target, motion.frames[index]);
    const matrices = skin.joints.map((joint, slot) => target.nodes[joint].matrixWorld.clone().multiply(inverse[slot]));
    for (const vertex of vertices) {
      const point = new THREE.Vector3();
      for (let slot = 0; slot < 4; slot++) if (vertex.weights[slot] > 0) point.add(new THREE.Vector3().fromArray(vertex.position).applyMatrix4(matrices[vertex.joints[slot]]).multiplyScalar(vertex.weights[slot]));
      bounds.expandByPoint(point);
    }
  }
}
const expressions = {normal: {}, happy: {happy: .65}, sad: {sad: .7}, angry: {angry: .7}, surprised: {surprised: .65, o: .2},
  wink: {wink: 1}, sleepy: {blink: .7}, relaxed: {relaxed: .3, happy: .3}, blush: {blush: .65, happy: .25},
  content: {smile: .8, happy: .55}, star_eyes: {star_eye: 1}, heart_eyes: {heart_eye: 1}};
// Keep one complete set of animated channels across clips; invariant joints stay in USD rest transforms.
const animatedJoints = new Set([...mapping.keys(), ...desktop.motions.flatMap(motion => motion.frames[0].map(values => values[0])), ...targetIdle.filter((values, index) => values.some((value, axis) => Math.abs(value - targetRest[index][axis]) > 1e-7)).map(values => values[0])].filter(index => skin.joints.includes(index)));
const realtimeCloth = process.argv.includes('--realtime-cloth');
const clothIndices = skin.joints.filter(index => clothBone(model.nodes[index].name ?? ''));
// Animation must reset each simulated joint every frame, so physics never feeds back into its target.
if (realtimeCloth) for (const index of clothIndices) animatedJoints.add(index);
for (const motion of motions) motion.frames = motion.frames.map(frame => frame.filter(values => animatedJoints.has(values[0])));
const payload = {frameRate: 30, motions, behavior: {expressions, touchRegions: regions, touchFrames},
  posture: {floor: standingFloor, bounds: {min: bounds.min.toArray(), max: bounds.max.toArray()}},
  calibration: {model_sha256: digest, source_model_sha256: source.sha256, mappedJoints: mapping.size, heightRatio, standingFloor, sideSupportY: skinnedMinimumY(lying),
    legSkinning: 'D chain and foot EX world retarget',
    deformingLegJoints: Object.fromEntries(['足D.L', '足D.R', 'ひざD.L', 'ひざD.R', '足首D.L', '足首D.R', '足先EX.L', '足先EX.R'].map(name => [name, target.names.get(name)])), groundSupport: 'Skinned leg/torso/boot minimum Y, fixed standing floor',
    method: 'World quaternion deltas from model-specific idle, target-parent local conversion, CCD hand support and palm frames',
    limitations: ['Body support calibrated; no realtime cloth or hair ground collision; AVP contact requires acceptance']}};
if (realtimeCloth) payload.physics = spatialClothConfig(model.nodes.map((bone, index) => ({name: bone.name ?? '', parent: parents.get(index) ?? -1})), skin.joints, clothIndices, [], standingFloor, digest);
fs.mkdirSync(path.dirname(outputPath), {recursive: true});
fs.writeFileSync(outputPath, JSON.stringify(payload));
console.log(JSON.stringify({motions: motions.map(motion => motion.name), calibration: payload.calibration, bounds: payload.posture.bounds}));
