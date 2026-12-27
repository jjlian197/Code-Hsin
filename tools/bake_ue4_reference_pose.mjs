import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import * as THREE from 'three';
import {FBXLoader} from 'three/addons/loaders/FBXLoader.js';
import {MMDAnimationHelper} from 'three/addons/animation/MMDAnimationHelper.js';
import {Parser} from '../src/assets/pmx_viewer/lib/three/addons/libs/mmdparser.module.js';
import {createSpatialMesh} from './spatial_sampling.mjs';

const [sourcePath, modelPath, outputPath, poseName] = process.argv.slice(2);
if (!poseName) throw new Error('Usage: bake_ue4_reference_pose.mjs reference.fbx model.pmx output.json a_pose|t_pose');
if (![ 'a_pose', 't_pose' ].includes(poseName)) throw new Error('Unknown reference pose');
if ([sourcePath, modelPath].some(input => path.resolve(input) === path.resolve(outputPath))) throw new Error('Output cannot overwrite input');
const readBuffer = filename => {
  const bytes = fs.readFileSync(filename);
  return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
};
const source = new FBXLoader().parse(readBuffer(sourcePath), '');
const animation = source.animations.find(clip => clip.tracks.length);
if (!animation) throw new Error('Reference contains no pose');
const mixer = new THREE.AnimationMixer(source);
mixer.clipAction(animation).play(); mixer.update(0); source.updateMatrixWorld(true);
const model = new Parser().parsePmx(readBuffer(modelPath), true);
const mesh = createSpatialMesh(model), bones = mesh.skeleton.bones;
const target = new Map(bones.map(bone => [bone.name, bone]));
const vector = () => new THREE.Vector3(), quaternion = () => new THREE.Quaternion();
const sourcePosition = name => {
  const bone = source.getObjectByName(name);
  if (!bone) throw new Error('Missing UE4 joint ' + name);
  return bone.getWorldPosition(vector());
};
const targetPosition = name => {
  const bone = target.get(name);
  if (!bone) throw new Error('Missing PMX joint ' + name);
  return bone.getWorldPosition(vector());
};
const pairs = [
  ['spine_01','spine_02','上半身','上半身1'],
  ['spine_02','spine_03','上半身1','上半身2'],
  ['spine_03','neck_01','上半身2','首'],
  ['neck_01','head','首','頭'],
];
for (const [suffix, side] of [['l','左'], ['r','右']]) {
  pairs.push(...[
    ['clavicle','upperarm','肩','腕'], ['upperarm','lowerarm','腕','ひじ'],
    ['lowerarm','hand','ひじ','手首'], ['thigh','calf','足','ひざ'],
    ['calf','foot','ひざ','足首'], ['foot','ball','足首','つま先'],
  ].map(([from, to, joint, child]) => [from+'_'+suffix, to+'_'+suffix, side+joint, side+child]));
  pairs.push(['hand_'+suffix, 'middle_01_'+suffix, side+'手首', side+'中指１']);
  for (const [finger, japanese] of [['thumb','親'],['index','人'],['middle','中'],['ring','薬'],['pinky','小']]) {
    const digits = finger === 'thumb' ? ['０','１','２'] : ['１','２','３'];
    for (let joint = 0; joint < 2; joint++) {
      pairs.push([finger+'_0'+(joint+1)+'_'+suffix, finger+'_0'+(joint+2)+'_'+suffix,
        side+japanese+'指'+digits[joint], side+japanese+'指'+digits[joint+1]]);
    }
  }
}
const grants = new MMDAnimationHelper().createGrantSolver(mesh);
function evaluateGrants() {
  // Bake helper inheritance once per pass; accumulating it would rotate skin twice.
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
// Direction fitting avoids importing FBX pre-rotations into the PMX identity bind basis.
// Refit after grants because shoulder cancellation helpers change the evaluated parent frame.
for (let pass = 0; pass < 8; pass++) { for (const pair of pairs) aim(pair); evaluateGrants(); }
const heights = model.vertices.map(vertex => vertex.position[1]);
const scale = 1.65 / (Math.max(...heights) - Math.min(...heights));
const jointPaths = new Map();
function jointPath(index) {
  if (!jointPaths.has(index)) {
    const parent = model.bones[index].parentIndex;
    jointPaths.set(index, (parent >= 0 ? jointPath(parent)+'/' : '')+'j'+index);
  }
  return jointPaths.get(index);
}
const order = bones.map((_,index) => index).sort((left,right) =>
  jointPath(left).split('/').length - jointPath(right).split('/').length ||
  (jointPath(left) < jointPath(right) ? -1 : jointPath(left) > jointPath(right) ? 1 : 0));
const packet = {type:'pose', name:poseName,
  sourceSHA256:crypto.createHash('sha256').update(fs.readFileSync(modelPath)).digest('hex'),
  jointNames:order.map(jointPath),
  transforms:order.map(index => [...bones[index].position.toArray().map(value => value*scale), ...bones[index].quaternion.toArray()])};
if (packet.transforms.some(channel => channel.some(value => !Number.isFinite(value)))) throw new Error('Invalid sampled transform');
const errors = pairs.map(pair => ({source:pair[0],target:pair[2],degrees:
  THREE.MathUtils.radToDeg(sourcePosition(pair[1]).sub(sourcePosition(pair[0])).angleTo(targetPosition(pair[3]).sub(targetPosition(pair[2]))))}));
const maximumError = Math.max(...errors.map(entry=>entry.degrees));
if (maximumError > 2) throw new Error('Reference direction mismatch: '+maximumError);
fs.mkdirSync(path.dirname(outputPath),{recursive:true});
fs.writeFileSync(outputPath,JSON.stringify(packet));
const preview = {name:poseName,vertices:model.vertices.map((_,index)=>mesh.getVertexPosition(index,vector()).multiplyScalar(scale).toArray()),
  faces:model.faces.map(face=>face.indices), joints:pairs.map(pair=>[pair[2],targetPosition(pair[2]).multiplyScalar(scale).toArray()]),
  errors, maximumDirectionErrorDegrees:maximumError};
fs.writeFileSync(outputPath.replace(/\.json$/,'.preview.json'),JSON.stringify(preview));
console.log(JSON.stringify({pose:poseName,joints:bones.length,sha256:packet.sourceSHA256,maximumDirectionErrorDegrees:maximumError,output:outputPath}));
