"""Validate one private gait bundle and write its model-bound capability descriptor."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
from typing import Any

CLIPS = ('start', 'walk', 'stop', 'turn_left', 'turn_right')


def prepare(directory: Path, character: str, form: str, model_height: float = 1.65,
            measurement_path: Path | None = None, model_path: Path | None = None) -> dict[str, Any]:
    if character not in ('hsin', 'aemeath') or form not in ('first', 'second') or (character == 'aemeath' and form != 'first'):
        raise ValueError('Unsupported character/form identity')
    if not math.isfinite(model_height) or not 0.3 <= model_height <= 3:
        raise ValueError('Unsupported model height')
    physics = json.loads((directory / 'physics.json').read_text())
    expected_joints = {joint['name'] for joint in physics['joints']}
    clip_names = ['locomotion_' + phase for phase in CLIPS]
    for name in clip_names:
        command = json.loads((directory / (name + '.json')).read_text())
        if (command['sourceSHA256'] != physics['sourceSHA256'] or
                set(command['jointNames']) != expected_joints or command['name'] != name or
                len(command['jointNames']) != len(expected_joints) or
                len(set(command.get('contactJointNames', []))) != 2 or
                not set(command.get('contactJointNames', [])).issubset(expected_joints)):
            raise ValueError('Gait identity, full joint set or feet mismatch: ' + name)
    # Hsin geometry is normalized to 1.65m; GLB callers supply measured skin height.
    # Preserve the existing conservative margin, rather than claim exact collision.
    capability = dict(version=1, characterID=character, formID=form,
                      sourceSHA256=physics['sourceSHA256'], modelHeight=model_height,
                      bodyRadius=0.32, clearanceHeight=max(2.3, model_height + 0.2), supportFloor=physics['floor'],
                      clipNames=clip_names)
    if measurement_path is not None:
        measurement = json.loads(measurement_path.read_text())
        if model_path is None or not measurement.get('sourceUnchanged') or measurement['sourceSHA256'] != physics['sourceSHA256']:
            raise ValueError('Envelope measurement identity or source verification missing')
        if measurement['modelFileSHA256'] != hashlib.sha256(model_path.read_bytes()).hexdigest() or measurement['physicsFileSHA256'] != hashlib.sha256((directory / 'physics.json').read_bytes()).hexdigest():
            raise ValueError('Envelope model or physics measurement is stale')
        for phase in CLIPS:
            if measurement['clips'][phase]['clipSHA256'] != hashlib.sha256((directory / ('locomotion_' + phase + '.json')).read_bytes()).hexdigest():
                raise ValueError('Envelope gait measurement is stale: ' + phase)
        measured_radius = float(measurement['bodyColliderRadiusMeters'])
        measured_height = float(measurement['heightAboveSupportMeters'])
        if not math.isfinite(measured_radius) or not 0 < measured_radius < 1 or not math.isfinite(measured_height) or not 0.3 <= measured_height <= 3:
            raise ValueError('Invalid measured dimensions')
        # Match RuntimeMotionClip's maximum horizontal stance correction, plus a
        # separate navigation margin. Do not treat flexible garments as rigid walls.
        stance_margin, navigation_margin = 0.08, 0.05
        radius = math.ceil((measured_radius + stance_margin + navigation_margin) * 100) / 100
        if radius > 1:
            raise ValueError('Measured envelope exceeds supported navigation radius')
        capability.update(modelHeight=max(model_height, measured_height), bodyRadius=radius,
                          clearanceHeight=max(2.3, measured_height + 0.2),
                          envelopeMeasurement=dict(modelFileSHA256=measurement['modelFileSHA256'],
                              physicsFileSHA256=measurement['physicsFileSHA256'], clips=measurement['clips'],
                              bodyColliderRadiusMeters=measured_radius, stanceMarginMeters=stance_margin,
                              navigationMarginMeters=navigation_margin, realtimePhysicsIncluded=False))
    (directory / 'spatial_capability.json').write_text(json.dumps(capability, indent=2) + '\n')
    return capability


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--motions', type=Path, required=True)
    parser.add_argument('--character', choices=('hsin', 'aemeath'), required=True)
    parser.add_argument('--form', choices=('first', 'second'), required=True)
    parser.add_argument('--model-height', type=float, default=1.65)
    parser.add_argument('--measurement', type=Path)
    parser.add_argument('--model', type=Path)
    options = parser.parse_args()
    capability = prepare(options.motions, options.character, options.form, options.model_height,
                         options.measurement, options.model)
    print(f"Validated {options.character}/{options.form}: {len(capability['clipNames'])} model-bound clips")


if __name__ == '__main__':
    main()
