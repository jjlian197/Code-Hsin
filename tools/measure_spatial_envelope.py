"""Measure packaged gait skin geometry without rendering or modifying private assets."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import math
from pathlib import Path
from typing import Any

import numpy as np
from pxr import Gf, Usd, UsdGeom, UsdSkel, Vt

from src.core.motion_link import RECORD_STRUCT
from tools.prepare_spatial_capability import CLIPS


def measure(model: Path, motions: Path) -> dict[str, Any]:
    model_digest = hashlib.sha256(model.read_bytes()).hexdigest()
    input_digests = {model: model_digest}
    stage = Usd.Stage.Open(str(model))
    skeletons = [UsdSkel.Skeleton(prim) for prim in stage.Traverse() if prim.IsA(UsdSkel.Skeleton)]
    if len(skeletons) != 1 or UsdGeom.GetStageUpAxis(stage) != UsdGeom.Tokens.y:
        raise ValueError('Expected one skeleton and Y-up geometry')
    skeleton = skeletons[0]
    if UsdGeom.XformCache().GetLocalToWorldTransform(skeleton.GetPrim()) != Gf.Matrix4d(1):
        raise ValueError('Nonidentity skeleton placement needs explicit coordinate conversion')
    names = list(skeleton.GetJointsAttr().Get())
    topology = UsdSkel.Topology(names)
    rest = skeleton.GetRestTransformsAttr().Get()
    bind = skeleton.GetBindTransformsAttr().Get()
    if len(rest) != len(names) or len(bind) != len(names):
        raise ValueError('Incomplete rest/bind skeleton')
    scales = [Gf.Transform(transform).GetScale() for transform in rest]
    inverse_bind = [transform.GetInverse() for transform in bind]
    cache = UsdSkel.Cache()
    for prim in stage.Traverse():
        if prim.IsA(UsdSkel.Root):
            cache.Populate(UsdSkel.Root(prim), Usd.PrimDefaultPredicate)
    meshes = []
    for prim in stage.Traverse():
        if not prim.IsA(UsdGeom.Mesh) or UsdGeom.Imageable(prim).ComputeVisibility() == UsdGeom.Tokens.invisible:
            continue
        query = cache.GetSkinningQuery(prim)
        points = UsdGeom.Mesh(prim).GetPointsAttr().Get()
        if not query or not points:
            raise ValueError('Visible geometry lacks a usable skin binding: ' + str(prim.GetPath()))
        meshes.append((query, points))
    if not meshes:
        raise ValueError('No visible skinned geometry')
    physics_path = motions / 'physics.json'
    physics_bytes = physics_path.read_bytes()
    input_digests[physics_path] = hashlib.sha256(physics_bytes).hexdigest()
    physics = json.loads(physics_bytes)
    if [joint['name'] for joint in physics['joints']] != names:
        raise ValueError('Physics collider joint order differs from the rendered skeleton')
    colliders = physics['colliders']
    if not colliders or any(not 0 < collider['radius'] < 1 or
                            not all(isinstance(collider[key], int) and 0 <= collider[key] < len(names) for key in ('a', 'b'))
                            for collider in colliders):
        raise ValueError('Invalid body collider configuration')
    source_hash = physics['sourceSHA256']
    meters = UsdGeom.GetStageMetersPerUnit(stage)
    floor = float(physics['floor'])
    if not math.isfinite(meters) or meters <= 0 or not math.isfinite(floor):
        raise ValueError('Invalid support floor or stage units')
    maximum_radius = 0.0
    body_radius, body_height = 0.0, 0.0
    minimum_y, maximum_y = math.inf, -math.inf
    summaries = {}
    for phase in CLIPS:
        clip_path = motions / ('locomotion_' + phase + '.json')
        clip_bytes = clip_path.read_bytes()
        input_digests[clip_path] = hashlib.sha256(clip_bytes).hexdigest()
        clip = json.loads(clip_bytes)
        if clip['sourceSHA256'] != source_hash or clip['jointNames'] != names:
            raise ValueError('Clip model identity or ordered joints mismatch')
        records = base64.b64decode(clip['framesBinary'], validate=True)
        times = clip['frameTimes']
        if len(times) < 2 or times[0] != 0 or not all(math.isfinite(value) for value in times) or any(
                after <= before for before, after in zip(times, times[1:])):
            raise ValueError('Invalid clip timeline')
        if len(records) != len(names) * len(times) * RECORD_STRUCT.size:
            raise ValueError('Clip record length mismatch')
        phase_radius, phase_height = 0.0, 0.0
        for frame_index in range(len(times)):
            start = frame_index * len(names) * RECORD_STRUCT.size
            local = []
            for joint_index, channel in enumerate(RECORD_STRUCT.iter_unpack(records[start:start + len(names) * RECORD_STRUCT.size])):
                rotation = np.asarray(channel[3:], dtype=float)
                length = float(np.linalg.norm(rotation))
                if not all(math.isfinite(value) for value in channel[:3]) or abs(length / 32767 - 1) >= 0.01:
                    raise ValueError('Invalid joint transform')
                rotation /= length
                quaternion = Gf.Quatd(float(rotation[3]), Gf.Vec3d(*rotation[:3]))
                transform = Gf.Transform()
                transform.SetScale(scales[joint_index])
                transform.SetRotation(Gf.Rotation(quaternion))
                transform.SetTranslation(Gf.Vec3d(*channel[:3]))
                local.append(transform.GetMatrix())
            global_joints = UsdSkel.ConcatJointTransforms(topology, Vt.Matrix4dArray(local))
            for collider in colliders:
                for endpoint in ('a', 'b'):
                    center = global_joints[collider[endpoint]].ExtractTranslation() * meters
                    radius = collider['radius'] * meters
                    body_radius = max(body_radius, math.hypot(center[0], center[2]) + radius)
                    body_height = max(body_height, center[1] + radius - floor)
            skin = Vt.Matrix4dArray([inverse * joint for inverse, joint in zip(inverse_bind, global_joints)])
            for query, source_points in meshes:
                points = Vt.Vec3fArray(source_points)
                # USD performs binding/remapping and LBS in native code. No stage edits.
                # https://openusd.org/release/api/class_usd_skel_skinning_query.html
                if not query.ComputeSkinnedPoints(skin, points):
                    raise ValueError('USD skinning failed')
                positions = np.asarray(points, dtype=float) * meters
                if not np.isfinite(positions).all():
                    raise ValueError('Non-finite skinned vertices')
                radius = float(np.sqrt(positions[:, 0] ** 2 + positions[:, 2] ** 2).max())
                lowest, highest = float(positions[:, 1].min()), float(positions[:, 1].max())
                maximum_radius = max(maximum_radius, radius)
                minimum_y, maximum_y = min(minimum_y, lowest), max(maximum_y, highest)
                phase_radius, phase_height = max(phase_radius, radius), max(phase_height, highest - floor)
        summaries[phase] = dict(frames=len(times), radiusMeters=phase_radius, heightAboveSupportMeters=phase_height,
                                clipSHA256=input_digests[clip_path])
    if any(hashlib.sha256(path.read_bytes()).hexdigest() != digest for path, digest in input_digests.items()):
        raise RuntimeError('Input assets changed during measurement')
    return dict(sourceSHA256=source_hash, modelFileSHA256=model_digest, meshes=len(meshes),
                vertices=sum(len(points) for _, points in meshes), sourceUnchanged=True,
                physicsFileSHA256=input_digests[physics_path],
                method='USD native skinning, every packaged locomotion frame, all visible mesh vertices',
                radiusMeters=maximum_radius, minimumYMeters=minimum_y, maximumYMeters=maximum_y,
                heightAboveSupportMeters=maximum_y-floor, supportFloor=floor, clips=summaries,
                bodyColliderRadiusMeters=body_radius, bodyColliderHeightMeters=body_height,
                realtimePhysicsIncluded=False, renderedAcceptance=False)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--model', type=Path, required=True)
    parser.add_argument('--motions', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    options = parser.parse_args()
    measurement = measure(options.model, options.motions)
    options.output.parent.mkdir(parents=True, exist_ok=True)
    options.output.write_text(json.dumps(measurement, indent=2) + '\n')
    print(json.dumps({key: measurement[key] for key in ('meshes', 'vertices', 'radiusMeters', 'heightAboveSupportMeters', 'sourceUnchanged')}))


if __name__ == '__main__':
    main()
