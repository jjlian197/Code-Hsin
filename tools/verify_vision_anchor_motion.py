"""Verify rendered anchored motion in first-form Hsin with explicit simulator planes."""
from __future__ import annotations

import argparse
import json
import math
import shutil
import tempfile
import time
from pathlib import Path
from typing import Any

from tools.verify_vision_spatial import simulator_command


def distance(first: list[float], second: list[float]) -> float:
    return math.sqrt(sum((left - right) ** 2 for left, right in zip(first, second)))


def verify(device: str, application: Path, output: Path) -> dict[str, Any]:
    application_id = 'com.hsin.spatial'
    simulator_command(device, 'terminate', application_id, check=False)
    simulator_command(device, 'install', str(application.resolve()))
    started = time.time()
    simulator_command(device, 'launch', application_id, '--character-hsin', '--form-first',
                      '--immersive-check', '--spatial-anchor-motion-check')
    documents = Path(simulator_command(device, 'get_app_container', application_id, 'data')) / 'Documents'
    receipt_path = documents / 'SpatialAnchorMotionCheck.json'
    for _ in range(360):
        if receipt_path.exists() and receipt_path.stat().st_mtime >= started:
            receipt = json.loads(receipt_path.read_text())
            break
        time.sleep(.25)
    else:
        raise RuntimeError('Anchored motion receipt did not arrive')
    output.mkdir(parents=True, exist_ok=True)
    (output / 'native-anchor-motion.json').write_text(json.dumps(receipt, indent=2), encoding='utf-8')
    assert receipt['role'] == 'hsin' and receipt['form'] == 'first' and receipt['fixtureInput']
    assert receipt['started'] and receipt['refusedLost'] and receipt['tableEdgeRefused'], receipt
    assert receipt['smallTableRefused'] and receipt['largeTableAnchored'], receipt
    assert receipt['table']['anchorID'] and abs(receipt['table']['world'][1] - 0.75) < .001
    stages = [receipt[name] for name in ['initial', 'moved', 'interrupted', 'held', 'recovered', 'released', 'table']]
    assert all(not stage['listening'] and stage['referenceParent'] for stage in stages)
    assert all(stage['modelCapability']['ready'] and stage['modelCapability']['clips'] == 5 for stage in stages)
    initial, moved = receipt['initial'], receipt['moved']
    assert initial['anchorID'] and moved['anchorID'] == initial['anchorID']
    assert distance(initial['world'], moved['world']) > .3, receipt
    assert distance(initial['local'], moved['local']) > .3, receipt
    assert not receipt['interrupted']['active'] and not receipt['held']['active']
    assert distance(receipt['interrupted']['world'], receipt['held']['world']) < .001
    assert distance(moved['world'], receipt['recovered']['world']) < .001
    assert not receipt['released']['anchorID']
    assert distance(receipt['recovered']['world'], receipt['released']['world']) < .001
    assert moved['frameTiming']['movingFrames'] > 0
    for phase in ('movement', 'gait', 'physics'):
        phase_timing = moved['frameTiming']['cpuPhases'][phase]
        assert phase_timing['samples'] > 0, (phase, phase_timing)
        assert math.isfinite(phase_timing['meanMilliseconds']) and phase_timing['meanMilliseconds'] >= 0
        assert math.isfinite(phase_timing['maximumMilliseconds']) and phase_timing['maximumMilliseconds'] >= phase_timing['meanMilliseconds']
    # Simulator services may lack access to the external worktree volume.
    with tempfile.TemporaryDirectory(prefix='hsin-anchor-check-', dir='/tmp') as capture_directory:
        capture_path = Path(capture_directory) / 'anchored-table.png'
        simulator_command(device, 'io', 'screenshot', str(capture_path))
        shutil.copy2(capture_path, output / capture_path.name)
    print('PASS: rendered anchored travel, stable anchor ID, tracking loss freeze/refusal, recovery, release continuity, table-edge refusal; Hsin first form; microphone off')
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
