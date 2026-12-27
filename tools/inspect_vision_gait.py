"""Record first-form native gait with furniture meshes hidden and collisions retained."""
from __future__ import annotations

import argparse
import json
import signal
import subprocess
import time
from pathlib import Path
from typing import Any

from tools.verify_vision_spatial import simulator_command


def inspect(device: str, application: Path, output: Path) -> dict[str, Any]:
    output.mkdir(parents=True, exist_ok=True)
    application_id = 'com.hsin.spatial'
    simulator_command(device, 'terminate', application_id, check=False)
    simulator_command(device, 'install', str(application.resolve()))
    samples: list[dict[str, Any]] = []
    started = time.time()
    with (output / 'recording.log').open('w') as recording_log:
        recording = subprocess.Popen(['xcrun', 'simctl', 'io', device, 'recordVideo', '--codec=h264',
                                      str((output / 'gait.mp4').resolve())],
                                     stdout=recording_log, stderr=recording_log)
        try:
            simulator_command(device, 'launch', application_id, '--character-hsin', '--form-first',
                              '--immersive-check', '--spatial-gait-inspection')
            container = Path(simulator_command(device, 'get_app_container', application_id, 'data')) / 'Documents'
            for _ in range(480):
                probe_path = container / 'SpatialProbe.json'
                if probe_path.exists() and probe_path.stat().st_mtime >= started:
                    try:
                        samples.append({'observedSeconds': time.time() - started,
                                        'scene': json.loads(probe_path.read_text())})
                    except (OSError, ValueError):
                        pass
                receipt_path = container / 'GaitInspectionCheck.json'
                if receipt_path.exists() and receipt_path.stat().st_mtime >= started:
                    break
                if recording.poll() is not None:
                    raise RuntimeError('Native video recorder exited before inspection completed')
                time.sleep(0.25)
            else:
                raise RuntimeError('No fresh native inspection receipt')
        finally:
            if recording.poll() is None:
                recording.send_signal(signal.SIGINT)
            recording.wait(timeout=20)
    receipt = json.loads(receipt_path.read_text())
    furniture = json.loads((container / 'GaitInspectionScene.json').read_text())
    observations = {'receipt': receipt, 'furniture': furniture, 'samples': samples}
    (output / 'observations.json').write_text(json.dumps(observations, indent=2), encoding='utf-8')
    assert receipt['role'] == 'hsin' and receipt['form'] == 'first'
    assert receipt['legsCompleted'] == [True, True, True]
    assert furniture['count'] == 2 and furniture['modelsHidden'] and furniture['collisionsRetained']
    assert samples and not receipt['listening'] and all(not row['scene']['listening'] for row in samples)
    moving = [row['scene'] for row in samples if row['scene']['locomotion']['phase'] == 'moving']
    assert moving and all(row['worldScale'] == 1 and row['fullEnvironment'] for row in moving)
    clips = {row['scene']['locomotion'].get('clip', {}).get('clip') for row in samples}
    assert {'locomotion_start', 'locomotion_walk', 'locomotion_stop'} <= clips
    contacts = [row['locomotion']['clip'] for row in moving
                if row['locomotion'].get('clip', {}).get('stanceSwitches', 0) > 0]
    assert contacts, 'No actual support-foot switches were observed'
    assert all(contact['maximumStanceSwitchJumpMeters'] < 1e-5 for contact in contacts), contacts
    walking = [row['scene']['locomotion']['clip'] for row in samples
               if row['scene']['locomotion'].get('clip', {}).get('clip') == 'locomotion_walk']
    assert walking and all(clip['loopClosureSeconds'] > 0 and clip['loopLegSeamRadians'] < .001 for clip in walking)
    for previous, current in zip(samples, samples[1:]):
        before = previous['scene']['locomotion'].get('clip', {})
        after = current['scene']['locomotion'].get('clip', {})
        if before.get('clip') == after.get('clip') and after.get('clip') in ('locomotion_start', 'locomotion_stop'):
            elapsed = current['observedSeconds'] - previous['observedSeconds']
            advance = after['sampledSeconds'] - before['sampledSeconds']
            assert -.0001 <= advance <= elapsed * 1.2 + .05, (before, after, elapsed)
    assert recording.returncode == 0 and (output / 'gait.mp4').stat().st_size > 100_000
    print('PASS: Hsin first-form video, start/walk/stop, three native legs, scale, hidden meshes with collision bodies retained; microphone off')
    return observations


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    arguments = parser.parse_args()
    inspect(arguments.device, arguments.app, arguments.output)


if __name__ == '__main__':
    main()
