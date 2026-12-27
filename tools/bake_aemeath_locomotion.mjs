// Retarget private Hsin gait samples to the calibrated GLB's deforming skeleton.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import * as THREE from '../src/assets/pmx_viewer/lib/three/three.module.js';
import {spatialHsinIdentity} from './spatial_hsin_identity.mjs';
import {makeRig, channel, apply, worldPosition, aemeathBodyMapping, retargetWorldFrame,
  readSkinSamples, skinnedMinimumY, skinnedWorldPoints} from './spatial_world_retarget.mjs';

const [modelPath, desktopPath, sourcePath, sourceRoot, physicsPath, outputRoot] = process.argv.slice(2);
if (!outputRoot) throw new Error('Usage: bake_aemeath_locomotion.mjs model.glb desktop.json hsin-samples.json gait-root physics.json output-root');
for (const original of [modelPath, desktopPath, sourcePath, sourceRoot, physicsPath]) {
  const relative = path.relative(path.resolve(original), path.resolve(outputRoot));
  if (!relative || (!relative.startsWith('..' + path.sep) && relative !== '..' && !path.isAbsolute(relative))) {
    throw new Error('Output must be separate from original resources');
  }
}
const raw = fs.readFileSync(modelPath);
const digest = crypto.createHash('sha256').update(raw).digest('hex');
if (digest !== '9fad847916728e0b293c78998173fb96ad3fd00ed66ea923a3886acd032420ed') throw new Error('Uncalibrated Aemeath GLB');
const model = JSON.parse(raw.toString('utf8', 20, 20 + raw.readUInt32LE(12)));
const binary = raw.subarray(28 + raw.readUInt32LE(12));
const desktop = JSON.parse(fs.readFileSync(desktopPath));
const source = JSON.parse(fs.readFileSync(sourcePath));
const physics = JSON.parse(fs.readFileSync(physicsPath));
if (physics.sourceSHA256 !== digest || spatialHsinIdentity(source.sha256).form !== 'first') throw new Error('Mismatched model calibration');
const parents = new Map(model.nodes.flatMap((node, index) => (node.children ?? []).map(child => [child, index])));
const target = makeRig(model.nodes.map((node, index) => ({...node, parent: parents.get(index) ?? -1})));
const origin = makeRig(source.bones);
apply(target, desktop.motions.find(motion => motion.name === 'idle').frames[0]);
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
const {skin, inverse, vertices} = readSkinSamples(model, binary);
const physicalVertices = vertices.filter(vertex => [12, 13, 15].includes(vertex.primitiveIndex));
const standingFloor = skinnedMinimumY(target, skin, inverse, physicalVertices);
if (!Number.isFinite(heightRatio) || Math.abs(standingFloor - physics.floor) > 0.001) throw new Error('Standing support does not match installed physics');
const jointIndices = physics.joints.map(joint => {
  const index = Number(/j(\d+)$/.exec(joint.name)?.[1]);
  if (!Number.isInteger(index) || model.nodes[index]?.name !== joint.bone) throw new Error('Physics joint path mismatch');
  return index;
});
if (jointIndices.length !== skin.joints.length || jointIndices.some(index => !skin.joints.includes(index))) throw new Error('Incomplete rendered skeleton');
const rootBone = target.nodes[target.names.get('全ての親')];
const deformingLegIndices = ['足D.L', 'ひざD.L', '足首D.L', '足先EX.L', '足D.R', 'ひざD.R', '足首D.R', '足先EX.R']
  .map(name => target.names.get(name));
if (deformingLegIndices.some(index => !mapping.has(index))) throw new Error('Missing deforming leg mapping');
const legVertices = physicalVertices.filter(vertex => vertex.weights.some((weight, slot) => weight > 0 && deformingLegIndices.includes(skin.joints[vertex.joints[slot]])));
if (!legVertices.length) throw new Error('No visible vertices weighted to deforming legs');
const meshProbe = legVertices.filter((_, index) => index % Math.max(1, Math.floor(legVertices.length / 32)) === 0);
const standingBounds = new THREE.Box3().setFromPoints(skinnedWorldPoints(target, skin, inverse, vertices));
const audit = {modelSHA256: digest, sourceSHA256: source.sha256, mappedJoints: mapping.size,
  heightRatio, standingFloor, modelHeight: standingBounds.max.y - standingBounds.min.y,
  legWeightedVertices: legVertices.length, clips: {}, renderedAcceptance: false};
for (const phase of ['walk', 'start', 'stop', 'left_turn', 'right_turn']) {
  const directory = path.join(sourceRoot, phase);
  const manifest = JSON.parse(fs.readFileSync(path.join(directory, 'manifest.json')));
  const files = fs.readdirSync(directory).filter(name => /^frame_\d+\.json$/.test(name)).sort();
  if (files.length !== manifest.sampledTimes.length) throw new Error('Incomplete source frames');
  const output = path.join(outputRoot, phase);
  fs.mkdirSync(output, {recursive: true});
  const groundErrors = [];
  let referenceMeshPoints;
  let maximumLegMeshDisplacement = 0;
  for (const filename of files) {
    const packet = JSON.parse(fs.readFileSync(path.join(directory, filename)));
    if (packet.sourceSHA256 !== source.sha256 || packet.jointNames.length !== source.bones.length) throw new Error('Source gait identity mismatch');
    const sourceFrame = packet.jointNames.map((joint, index) => [Number(/j(\d+)$/.exec(joint)[1]), ...packet.transforms[index]]);
    retargetWorldFrame({origin, target, sourceFrame, sourceIdle, targetIdle, originalWorld, targetWorld,
      ordered, mapping, sourceParents, targetParents: parents, heightRatio});
    // Use actual boot/leg/torso skin support, not the ankle landmark or hair tips.
    const correction = standingFloor - skinnedMinimumY(target, skin, inverse, physicalVertices);
    rootBone.position.add(new THREE.Vector3(0, correction, 0)
      .applyQuaternion(rootBone.parent.getWorldQuaternion(new THREE.Quaternion()).invert()));
    target.root.updateMatrixWorld(true);
    // Remove whole-body translation/turning: this proves the weighted leg mesh
    // itself changes shape, rather than merely riding on a moving scene root.
    const rootInverse = rootBone.matrixWorld.clone().invert();
    const meshPoints = skinnedWorldPoints(target, skin, inverse, meshProbe).map(point => point.applyMatrix4(rootInverse));
    referenceMeshPoints ??= meshPoints.map(point => point.clone());
    meshPoints.forEach((point, index) => { maximumLegMeshDisplacement = Math.max(maximumLegMeshDisplacement, point.distanceTo(referenceMeshPoints[index])); });
    groundErrors.push(Math.abs(skinnedMinimumY(target, skin, inverse, physicalVertices) - standingFloor));
    // The GLB's rest rotations contain float rounding; normalize before Int16 encoding.
    const transforms = jointIndices.map(index => [...target.nodes[index].position.toArray(), ...target.nodes[index].quaternion.clone().normalize().toArray()]);
    if (transforms.some(values => values.some(value => !Number.isFinite(value)))) throw new Error('Non-finite retargeted pose');
    const posePacket = {...packet, sourceSHA256: digest, jointNames: physics.joints.map(joint => joint.name), transforms};
    fs.writeFileSync(path.join(output, filename), JSON.stringify(posePacket));
  }
  fs.writeFileSync(path.join(output, 'manifest.json'), JSON.stringify({...manifest,
    retargetModelSHA256: digest, retargetSourceSHA256: source.sha256, heightRatio}));
  if (maximumLegMeshDisplacement < 0.01) throw new Error('Leg mesh remained static: ' + phase);
  audit.clips[phase] = {frames: files.length, maximumSkinSupportError: Math.max(...groundErrors), maximumLegMeshDisplacement};
}
fs.writeFileSync(path.join(outputRoot, 'retarget-audit.json'), JSON.stringify(audit, null, 2));
console.log(JSON.stringify(audit));
