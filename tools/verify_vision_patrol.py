"""Observe selected-region patrol, dwell, cancellation and unknown-support refusal."""
from __future__ import annotations

import argparse
import json
import math
import time
from pathlib import Path
from typing import Any

from tools.verify_vision_spatial import simulator_command


def separation(first: list[float], second: list[float]) -> float:
    return math.sqrt(sum((left - right) ** 2 for left, right in zip(first, second)))


def verify(device: str, application: Path, output: Path) -> dict[str, Any]:
    application_id = 'com.hsin.spatial'
    simulator_command(device, 'terminate', application_id, check=False)
    simulator_command(device, 'install', str(application.resolve()))
    started = time.time()
    simulator_command(device, 'launch', application_id, '--character-hsin', '--form-first',
                      '--immersive-check', '--spatial-patrol-check')
    documents = Path(simulator_command(device, 'get_app_container', application_id, 'data')) / 'Documents'
    receipt_path = documents / 'SpatialPatrolCheck.json'
    output.mkdir(parents=True, exist_ok=True)
    captured = False
    previews: list[dict[str, Any]] = []
    for _ in range(400):
        probe_path = documents / 'SpatialProbe.json'
        if not captured and probe_path.exists() and probe_path.stat().st_mtime >= started:
            snapshot = json.loads(probe_path.read_text())
            if snapshot['worldPosition'][0] < -.8 and snapshot.get('locomotion', {}).get('phase') == 'moving':
                simulator_command(device, 'io', 'screenshot', str((output / 'patrol-moving.png').resolve()))
                captured = True
        preview_path = documents / 'ActivityPreviewCheck.json'
        if preview_path.exists() and preview_path.stat().st_mtime >= started:
            preview = json.loads(preview_path.read_text())
            if not previews or preview != previews[-1]:
                previews.append(preview)
        if receipt_path.exists() and receipt_path.stat().st_mtime >= started:
            receipt = json.loads(receipt_path.read_text())
            break
        time.sleep(.25)
    else:
        raise RuntimeError('Patrol receipt did not arrive')
    receipt['renderedPreviews'] = previews
    (output / 'native-patrol.json').write_text(json.dumps(receipt, indent=2), encoding='utf-8')
    checks = ['recorded', 'started', 'closePaused', 'noAutomaticResume', 'movingBeforeUpdate', 'updateStopped',
              'activeBeforeStop', 'manualStopHeld', 'resized', 'autoSelected', 'unknownRefused']
    assert all(receipt[name] for name in checks), {name: receipt[name] for name in checks}
    assert receipt['role'] == 'hsin' and receipt['form'] == 'first' and receipt['fixtureInput']
    assert len(receipt['arrivals']) >= 2 and receipt['observedDwell'] >= 1.85, receipt['observedDwell']
    assert separation(receipt['arrivals'][0]['world'], [-1.3, 0, -3.8]) < .06
    assert separation(receipt['arrivals'][1]['world'], [-1.3, 0, -1.6]) < .06
    assert all(not sample['listening'] for sample in receipt['samples'])
    assert captured and any(preview['enabled'] and preview['stops'] == 2 and preview['children'] == 6 for preview in previews)
    assert all(preview['inputTargets'] == 0 for preview in previews)
    for sample in receipt['samples']:
        region = sample['activity']
        if sample['companion']['mode'] == 'patrol':
            assert region['lower'][0] <= sample['world'][0] < region['upper'][0]
            assert region['lower'][1] <= sample['world'][2] < region['upper'][1]
            assert abs(sample['world'][1]) < .001
    print('PASS: rendered patrol arrivals/dwell, selected region/markers, near-user pause, explicit resume, changed-map cancellation, manual stop, resize continuity, bounded auto selection and unknown-support refusal; Hsin first form; microphone off')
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
