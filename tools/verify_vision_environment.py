"""Verify first-form room navigation and interruption using explicitly simulated meshes."""
from __future__ import annotations
import argparse
import json
import time
from pathlib import Path
from typing import Any
from tools.verify_vision_spatial import simulator_command


def verify(device: str, application: Path, output: Path) -> dict[str, Any]:
    application_id = 'com.hsin.spatial'
    simulator_command(device, 'terminate', application_id, check=False)
    simulator_command(device, 'install', str(application.resolve()))
    started = time.time()
    simulator_command(device, 'launch', application_id, '--character-hsin', '--form-first', '--immersive-check', '--spatial-environment-check')
    documents = Path(simulator_command(device, 'get_app_container', application_id, 'data')) / 'Documents'
    output.mkdir(parents=True, exist_ok=True)
    samples: list[dict[str, Any]] = []
    captured = False
    receipt_path = documents / 'SpatialEnvironmentCheck.json'
    for _ in range(600):
        probe_path = documents / 'SpatialProbe.json'
        if probe_path.exists() and probe_path.stat().st_mtime >= started:
            snapshot = json.loads(probe_path.read_text())
            samples.append(snapshot)
            if abs(snapshot['worldPosition'][0]) > .8 and not captured:
                simulator_command(device, 'io', 'screenshot', str((output / 'mesh-detour.png').resolve()))
                captured = True
        if receipt_path.exists() and receipt_path.stat().st_mtime >= started:
            receipt = json.loads(receipt_path.read_text())
            break
        time.sleep(.25)
    else:
        raise RuntimeError('Room navigation check did not finish')
    observations = {'receipt': receipt, 'samples': samples, 'scope': 'Hsin first form; simulated room meshes, not real ARKit scanning'}
    (output / 'native-environment.json').write_text(json.dumps(observations, indent=2), encoding='utf-8')
    checks = ['overlappingFloorsAnchored', 'overlappingRouteStarted', 'arrived', 'updateInterruptedMotion', 'updateStopped', 'updateHeld', 'replanned', 'lostStopped', 'lostHeld',
              'lostRefused', 'noFreshMeshRefused', 'freshMeshAllowsMove', 'deniedRefused']
    assert all(receipt[key] for key in checks), receipt
    assert receipt['role'] == 'hsin' and receipt['form'] == 'first' and receipt['fixtureInput'] and not receipt['listening']
    assert receipt['maximumX'] > .7 and captured
    assert all(not sample['listening'] and sample['worldScale'] == 1 for sample in samples)
    moving = [sample for sample in samples if sample.get('locomotion', {}).get('phase') == 'moving']
    assert moving and all(sample['roomReconstruction']['canNavigate'] for sample in moving)
    assert max(sample['physics']['steps'] for sample in moving) > 0
    print('PASS: native mesh detour/arrival, changed obstacle cancels/holds, replan, tracking loss/fresh recovery/denial, scale/cloth; microphone off')
    return observations


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--app', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    arguments = parser.parse_args()
    verify(arguments.device, arguments.app, arguments.output)


if __name__ == '__main__':
    main()
