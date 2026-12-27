"""Observe first-form Hsin following simulated head poses through the production navigator."""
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
    simulator_command(device, 'launch', application_id, '--character-hsin', '--form-first',
                      '--immersive-check', '--spatial-follow-check')
    documents = Path(simulator_command(device, 'get_app_container', application_id, 'data')) / 'Documents'
    receipt_path = documents / 'SpatialFollowCheck.json'
    output.mkdir(parents=True, exist_ok=True)
    captured = False
    for _ in range(400):
        probe_path = documents / 'SpatialProbe.json'
        if not captured and probe_path.exists() and probe_path.stat().st_mtime >= started:
            snapshot = json.loads(probe_path.read_text())
            if abs(snapshot['worldPosition'][0]) > .8:
                simulator_command(device, 'io', 'screenshot', str((output / 'following-detour.png').resolve()))
                captured = True
        if receipt_path.exists() and receipt_path.stat().st_mtime >= started:
            receipt = json.loads(receipt_path.read_text())
            break
        time.sleep(.25)
    else:
        raise RuntimeError('Follow receipt did not arrive')
    (output / 'native-follow.json').write_text(json.dumps(receipt, indent=2), encoding='utf-8')
    checks = ['started', 'narrowSupportRefused', 'arrived', 'jitterHeld', 'replanned', 'staleStopped', 'freshDidNotResume',
              'explicitResume', 'closeStopped', 'manualStopHeld', 'outsideRefused']
    assert all(receipt[name] for name in checks), {name: receipt[name] for name in checks}
    assert receipt['role'] == 'hsin' and receipt['form'] == 'first' and receipt['fixtureInput']
    samples = receipt['samples']
    assert captured and max(abs(sample['world'][0]) for sample in samples) > .8
    assert all(not sample['listening'] and abs(sample['world'][1]) < .001 for sample in samples)
    # One refused plan on the narrow support fixture, then one successful detour.
    assert receipt['arrival']['companion']['plans'] == 2, receipt['arrival']
    assert max(sample['frameTiming']['movingFrames'] for sample in samples) > 0
    print('PASS: rendered follow detour/arrival, stable target, jitter, user movement replan, stale pose pause, explicit resume, too-close halt, manual stop and outside-domain refusal; Hsin first form; microphone off')
    return receipt


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    arguments = parser.parse_args()
    verify(arguments.device, arguments.app, arguments.output)


if __name__ == '__main__':
    main()
