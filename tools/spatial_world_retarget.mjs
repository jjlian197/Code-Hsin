import * as THREE from '../src/assets/pmx_viewer/lib/three/three.module.js';

export function makeRig(definitions) {
  const nodes = definitions.map(definition => {
    const bone = new THREE.Object3D(); bone.name = definition.name ?? '';
    bone.position.fromArray(definition.translation ?? definition.position ?? [0, 0, 0]);
    bone.quaternion.fromArray(definition.rotation ?? [0, 0, 0, 1]);
    bone.scale.fromArray(definition.scale ?? [1, 1, 1]);
    return bone;
  });
  const root = new THREE.Object3D();
  definitions.forEach((definition, index) => {
    if (definition.parent >= 0) nodes[definition.parent].add(nodes[index]); else root.add(nodes[index]);
  });
  root.updateMatrixWorld(true);
  return {nodes, root, names: new Map(nodes.map((bone, index) => [bone.name, index]))};
}

export const channel = rig => rig.nodes.map((bone, index) => [index, ...bone.position.toArray(), ...bone.quaternion.toArray()]);
export function apply(rig, frame) {
  frame.forEach(values => {
    rig.nodes[values[0]].position.fromArray(values, 1);
    rig.nodes[values[0]].quaternion.fromArray(values, 4);
  });
  rig.root.updateMatrixWorld(true);
}
export const worldPosition = (rig, name) => rig.nodes[rig.names.get(name)].getWorldPosition(new THREE.Vector3());

export function aemeathBodyMapping(targetNames, sourceNames) {
  const mapping = new Map();
  for (const name of ['全ての親', 'センター', 'グルーブ', '腰', '下半身', '上半身', '上半身2', '首', '頭']) {
    if (targetNames.has(name) && sourceNames.has(name)) mapping.set(targetNames.get(name), sourceNames.get(name));
  }
  for (const [suffix, prefix] of [['.L', '左'], ['.R', '右']]) {
    for (const name of ['肩', '腕', 'ひじ', '手首', '足', 'ひざ', '足首', 'つま先']) {
      if (targetNames.has(name + suffix) && sourceNames.has(prefix + name)) mapping.set(targetNames.get(name + suffix), sourceNames.get(prefix + name));
    }
    // The visible GLB legs use the D chain; controls alone do not deform the mesh.
    for (const [targetName, sourceName] of [['足D', '足'], ['ひざD', 'ひざ'], ['足首D', '足首'], ['足先EX', 'つま先']]) {
      if (targetNames.has(targetName + suffix) && sourceNames.has(prefix + sourceName)) mapping.set(targetNames.get(targetName + suffix), sourceNames.get(prefix + sourceName));
    }
    for (const [name, targetIndex] of targetNames) {
      if (name.endsWith(suffix) && /指/.test(name)) {
        const original = sourceNames.get(prefix + name.slice(0, -2));
        if (original !== undefined) mapping.set(targetIndex, original);
      }
    }
  }
  return mapping;
}

export function retargetWorldFrame({origin, target, sourceFrame, sourceIdle, targetIdle,
  originalWorld, targetWorld, ordered, mapping, sourceParents, targetParents, heightRatio}) {
  apply(origin, sourceFrame); apply(target, targetIdle);
  for (const targetIndex of ordered) {
    const originalIndex = mapping.get(targetIndex);
    if (originalIndex === undefined) continue;
    const bone = target.nodes[targetIndex], originalBone = origin.nodes[originalIndex];
    const desired = originalBone.getWorldQuaternion(new THREE.Quaternion())
      .multiply(originalWorld[originalIndex].clone().invert()).multiply(targetWorld[targetIndex]);
    bone.quaternion.copy(bone.parent.getWorldQuaternion(new THREE.Quaternion()).invert().multiply(desired));
    target.root.updateMatrixWorld(true);
    const displacement = originalBone.position.clone().sub(new THREE.Vector3().fromArray(sourceIdle[originalIndex], 1));
    const originalParent = sourceParents[originalIndex];
    if (originalParent >= 0) displacement.applyQuaternion(originalWorld[originalParent]);
    const targetParent = targetParents.get(targetIndex);
    if (targetParent !== undefined) displacement.applyQuaternion(targetWorld[targetParent].clone().invert());
    bone.position.fromArray(targetIdle[targetIndex], 1).add(displacement.multiplyScalar(heightRatio));
    target.root.updateMatrixWorld(true);
  }
  return channel(target);
}

export function readSkinSamples(model, binary) {
  const accessor = index => {
    const attribute = model.accessors[index], view = model.bufferViews[attribute.bufferView];
    const widths = {SCALAR: 1, VEC3: 3, VEC4: 4, MAT4: 16};
    const bytes = {5121: 1, 5123: 2, 5125: 4, 5126: 4}[attribute.componentType];
    const method = {5121: 'getUint8', 5123: 'getUint16', 5125: 'getUint32', 5126: 'getFloat32'}[attribute.componentType];
    const width = widths[attribute.type], stride = view.byteStride ?? width * bytes;
    const buffer = new DataView(binary.buffer, binary.byteOffset, binary.byteLength);
    return Array.from({length: attribute.count}, (_, row) => Array.from({length: width}, (_, column) =>
      buffer[method]((view.byteOffset ?? 0) + (attribute.byteOffset ?? 0) + row * stride + column * bytes, true)));
  };
  const skin = model.skins[0];
  const inverse = accessor(skin.inverseBindMatrices).map(values => new THREE.Matrix4().fromArray(values));
  const vertices = model.meshes[0].primitives.flatMap((primitive, primitiveIndex) => {
    if (primitiveIndex === 11) return []; // Same unattached overlay omitted by the exporter.
    const positions = accessor(primitive.attributes.POSITION);
    const joints = accessor(primitive.attributes.JOINTS_0), weights = accessor(primitive.attributes.WEIGHTS_0);
    return positions.map((position, index) => ({position, joints: joints[index], weights: weights[index], primitiveIndex}));
  });
  return {skin, inverse, vertices};
}

export function skinnedWorldPoints(rig, skin, inverse, vertices) {
  const matrices = skin.joints.map((joint, slot) => rig.nodes[joint].matrixWorld.clone().multiply(inverse[slot]));
  return vertices.map(vertex => {
    const point = new THREE.Vector3();
    for (let slot = 0; slot < 4; slot++) if (vertex.weights[slot] > 0) {
      point.add(new THREE.Vector3().fromArray(vertex.position).applyMatrix4(matrices[vertex.joints[slot]]).multiplyScalar(vertex.weights[slot]));
    }
    return point;
  });
}

export function skinnedMinimumY(rig, skin, inverse, vertices) {
  return skinnedWorldPoints(rig, skin, inverse, vertices).reduce((lowest, point) => Math.min(lowest, point.y), Infinity);
}
