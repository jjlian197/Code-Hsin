"""Verify first-form viewer-relative UI using simulated head poses and real panel entities."""
from __future__ import annotations

import argparse
import json
import shutil
import tempfile
import time
from pathlib import Path
from typing import Any

from tools.verify_vision_spatial import simulator_command


def verify(device: str, application: Path, output: Path) -> dict[str, Any]:
    application_id = 'com.hsin.spatial'
    output.mkdir(parents=True, exist_ok=True)
    simulator_command(device, 'terminate', application_id, check=False)
    simulator_command(device, 'install', str(application.resolve()))
    started = time.time()
    simulator_command(device, 'launch', application_id, '--character-hsin', '--form-first',
                      '--immersive-check', '--spatial-panel-follow-check')
    documents = Path(simulator_command(device, 'get_app_container', application_id, 'data')) / 'Documents'
    receipt_path = documents / 'SpatialPanelFollowCheck.json'
    captured: set[str] = set()
    try:
        for _ in range(360):
            if receipt_path.exists() and receipt_path.stat().st_mtime >= started:
                try:
                    receipt = json.loads(receipt_path.read_text())
                except (OSError, ValueError):
                    time.sleep(.25)
                    continue
                stage = receipt['stage']
                if stage in {'walking', 'turned', 'completed'} and stage not in captured:
                    # CoreSimulator may not have access to the external workspace volume.
                    with tempfile.TemporaryDirectory(prefix='hsin-panel-follow-', dir='/tmp') as capture_directory:
                        capture_path = Path(capture_directory) / (stage + '.png')
                        simulator_command(device, 'io', 'screenshot', str(capture_path))
                        shutil.copy2(capture_path, output / capture_path.name)
                    captured.add(stage)
                if stage == 'completed':
                    break
            time.sleep(.25)
        else:
            raise RuntimeError('Panel follow check did not produce a fresh completion receipt')
        (output / 'native-panel-follow.json').write_text(json.dumps(receipt, indent=2), encoding='utf-8')
        expected = {'initialViewerRelative', 'separateRoot', 'handleInputTarget', 'walkFollowed',
                    'facesViewer', 'upright', 'dragHeld', 'dragOffsetRetained', 'fixedPositionHeld',
                    'lostTrackingHeld', 'recallAtViewer', 'characterUnchanged', 'scalePreserved'}
        assert set(receipt['checks']) == expected and all(receipt['checks'].values()), receipt['checks']
        assert receipt['role'] == 'hsin' and receipt['form'] == 'first' and not receipt['listening']
        assert receipt['fixtureInput'] and not receipt['gestureInputVerified']
        assert 'walking' in captured and 'turned' in captured
        time.sleep(2)  # Let the fixture restore the simulator's saved panel preferences.
        print('PASS: 13 real-panel checks: viewer-relative walking, upright facing, simulated drag hold/offset, fixed mode, tracking freeze, recall, separate handle/size and unchanged character; Hsin first form; microphone off; real pinch not verified')
        return receipt
    finally:
        simulator_command(device, 'terminate', application_id, check=False)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    arguments = parser.parse_args()
    verify(arguments.device, arguments.app, arguments.output)


if __name__ == '__main__':
    main()
