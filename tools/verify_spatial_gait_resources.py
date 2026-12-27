"""Inspect packaged USD skeletons and gait records without launching other characters."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import math
from pathlib import Path
from typing import Any

from pxr import Usd, UsdSkel

from src.core.motion_link import QUATERNION_SCALE, RECORD_STRUCT
from tools.prepare_spatial_capability import CLIPS
from tools.prepare_spatial_locomotion import locomotion_bone_paths


def verify(model: Path, motions: Path, character: str, form: str) -> dict[str, Any]:
    physics = json.loads((motions / 'physics.json').read_text())
    capability = json.loads((motions / 'spatial_capability.json').read_text())
    if (capability['characterID'], capability['formID'], capability['sourceSHA256']) != (character, form, physics['sourceSHA256']):
        raise ValueError('Capability identity mismatch')
    envelope = capability.get('envelopeMeasurement')
    if not envelope or envelope['modelFileSHA256'] != hashlib.sha256(model.read_bytes()).hexdigest() or envelope['physicsFileSHA256'] != hashlib.sha256((motions / 'physics.json').read_bytes()).hexdigest():
        raise ValueError('Missing or stale model envelope measurement')
    minimum_radius = envelope['bodyColliderRadiusMeters'] + envelope['stanceMarginMeters'] + envelope['navigationMarginMeters']
    if not math.isfinite(minimum_radius) or not minimum_radius <= capability['bodyRadius'] <= 1 or not capability['modelHeight'] <= capability['clearanceHeight'] <= 4:
        raise ValueError('Capability envelope is smaller than measured body and motion margins')
    stage = Usd.Stage.Open(str(model))
    skeletons = [UsdSkel.Skeleton(prim) for prim in stage.Traverse() if prim.IsA(UsdSkel.Skeleton)]
    if len(skeletons) != 1:
        raise ValueError('Expected exactly one character skeleton')
    rendered_joints = list(skeletons[0].GetJointsAttr().Get())
    if rendered_joints != [joint['name'] for joint in physics['joints']]:
        raise ValueError('Physics order differs from USD skeleton')
    paths = locomotion_bone_paths(physics)
    expected_feet = [paths['左足首'], paths['右足首']]
    expected_legs = [paths[name] for name in ['左足', '左ひざ', '左足首', '右足', '右ひざ', '右足首']]
    summary: dict[str, Any] = dict(character=character, form=form, joints=len(rendered_joints),
                                   sourceSHA256=physics['sourceSHA256'], clips={}, renderedAcceptance=False,
                                   bodyRadius=capability['bodyRadius'], clearanceHeight=capability['clearanceHeight'])
    for phase in CLIPS:
        name = 'locomotion_' + phase
        clip = json.loads((motions / (name + '.json')).read_text())
        if envelope['clips'][phase]['clipSHA256'] != hashlib.sha256((motions / (name + '.json')).read_bytes()).hexdigest():
            raise ValueError('Stale gait envelope measurement: ' + name)
        times = clip['frameTimes']
        if (clip['sourceSHA256'] != physics['sourceSHA256'] or clip['jointNames'] != rendered_joints or
                clip['name'] != name or clip['loops'] != (phase == 'walk') or
                clip['contactJointNames'] != expected_feet):
            raise ValueError('Clip identity, render skeleton or deforming feet mismatch: ' + name)
        if (len(times) < 2 or times[0] != 0 or not all(math.isfinite(value) for value in times) or
                any(after <= before for before, after in zip(times, times[1:]))):
            raise ValueError('Invalid timeline: ' + name)
        records = base64.b64decode(clip['framesBinary'], validate=True)
        if len(records) != len(times) * len(rendered_joints) * RECORD_STRUCT.size:
            raise ValueError('Record length mismatch: ' + name)
        maximum_quaternion_error = 0.0
        for record in RECORD_STRUCT.iter_unpack(records):
            if not all(math.isfinite(value) for value in record[:3]):
                raise ValueError('Non-finite translation: ' + name)
            error = abs(math.sqrt(sum((component / QUATERNION_SCALE) ** 2 for component in record[3:])) - 1)
            maximum_quaternion_error = max(maximum_quaternion_error, error)
        if maximum_quaternion_error >= 0.01:
            raise ValueError('Non-unit quantized rotations: ' + name)
        if phase in ('walk', 'stop') and clip['gaitJointNames'] != expected_legs:
            raise ValueError('Gait phase matcher uses wrong leg chain')
        if phase == 'walk':
            if not 0.1 < clip['cycleDistanceMeters'] < 3:
                raise ValueError('Invalid measured stride')
        else:
            curve = clip['turnProgress'] if phase.startswith('turn') else clip['travelDistances']
            if (len(curve) != len(times) or curve[0] != 0 or curve[-1] <= 0 or
                    not all(math.isfinite(value) for value in curve) or
                    any(after < before for before, after in zip(curve, curve[1:])) or
                    (phase.startswith('turn') and curve[-1] != 1)):
                raise ValueError('Invalid calibrated movement curve: ' + name)
        summary['clips'][phase] = dict(frames=len(times), maximumQuaternionError=maximum_quaternion_error)
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--resources', type=Path, default=Path('visionos/HsinVision/Resources'))
    parser.add_argument('--output', type=Path, required=True)
    options = parser.parse_args()
    summary = []
    for directory, model_name, character, form in [
        ('Characters/HsinFirst', 'Hsin', 'hsin', 'first'),
        ('Characters/HsinSecond', 'Hsin', 'hsin', 'second'),
        ('', 'Aemeath', 'aemeath', 'first'),
    ]:
        base = options.resources / directory
        summary.append(verify(base / (model_name + '.usdz'), base / 'Motions', character, form))
    options.output.parent.mkdir(parents=True, exist_ok=True)
    options.output.write_text(json.dumps(summary, indent=2) + '\n')
    print('PASS: three model USD skeletons, 15 gait clips, deforming feet, binary transforms and calibrated curves; no rendering acceptance claimed')


if __name__ == '__main__':
    main()
