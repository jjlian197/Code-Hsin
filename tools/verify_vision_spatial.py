"""Run first-form spatial checks in a visionOS simulator, without audio or private services."""
from __future__ import annotations

import argparse
import json
import subprocess
import time
from pathlib import Path
from typing import Any


def simulator_command(device: str, *arguments: str, check: bool = True) -> str:
    completed = subprocess.run(['xcrun', 'simctl', arguments[0], device, *arguments[1:]],
                               check=check, capture_output=True, text=True)
    return completed.stdout.strip()


def verify(device: str, application: Path, output: Path, *, room_only: bool = False) -> dict[str, Any]:
    application_id = 'com.hsin.spatial'
    simulator_command(device, 'terminate', application_id, check=False)
    simulator_command(device, 'install', str(application.resolve()))
    started = time.time()
    check_arguments = ['--spatial-room-only'] if room_only else ['--spatial-route-check']
    simulator_command(device, 'launch', application_id, '--character-hsin', '--form-first',
                      '--immersive-check', '--spatial-room-check',
                      '--spatial-room-table-preview', *check_arguments)
    container = Path(simulator_command(device, 'get_app_container', application_id, 'data'))
    documents = container / 'Documents'
    samples: list[dict[str, Any]] = []
    previous_phase = ''
    captured_clips: set[str] = set()
    gait_names = {'locomotion_start', 'locomotion_walk', 'locomotion_stop'}
    turn_names = {'locomotion_turn_left', 'locomotion_turn_right'}
    output.mkdir(parents=True, exist_ok=True)
    for _ in range(180):
        probe_path = documents / 'SpatialProbe.json'
        if probe_path.exists() and probe_path.stat().st_mtime >= started:
            try:
                snapshot = json.loads(probe_path.read_text())
                samples.append(snapshot)
                clip_name = snapshot.get('locomotion', {}).get('clip', {}).get('clip')
                if clip_name in gait_names | turn_names and clip_name not in captured_clips:
                    simulator_command(device, 'io', 'screenshot', str((output / (clip_name + '.png')).resolve()))
                    captured_clips.add(clip_name)
                phase = snapshot.get('locomotion', {}).get('phase', '')
                if phase != previous_phase:
                    print(f'Native movement phase: {phase}', flush=True)
                    previous_phase = phase
            except (OSError, ValueError):
                pass
        route_path, room_path = documents / 'SpatialRouteCheck.json', documents / 'SpatialRoomCheck.json'
        required_receipts = [room_path] if room_only else [route_path, room_path]
        if all(path.exists() and path.stat().st_mtime >= started for path in required_receipts):
            break
        time.sleep(1)
    else:
        raise RuntimeError('Native spatial checks did not produce fresh completion receipts')
    route = None if room_only else json.loads(route_path.read_text())
    room = json.loads(room_path.read_text())
    # Keep raw observations even when a later assertion fails, so a failure can be diagnosed.
    (output / 'native-observations.json').write_text(json.dumps({'route': route, 'room': room, 'samples': samples}, indent=2), encoding='utf-8')
    checks = ['interruptedUpdateRefused', 'resumeNeedsFreshSurface', 'stalePlacementRefused',
              'recoveredNeedsFreshSupport', 'undersizedTableRefused', 'floorAnchored', 'trackingLost',
              'refusedWhileAnchored', 'recovered', 'failedReplacementRestored', 'selectionRecovered', 'deniedRetained', 'releaseRetainedDenial', 'tableAnchored', 'anchorReleased', 'stopped', 'reopened']
    assert all(room[key] for key in checks), room
    assert room['role'] == 'hsin' and room['form'] == 'first'
    assert not room['listening'] and all(not row['listening'] for row in samples)
    assert abs(room['tableHeight'] - 0.75) < 1e-5
    table_snapshot = room['tableSnapshot']
    assert abs(table_snapshot['worldPosition'][1] - 0.75) < 1e-5 and table_snapshot['parentAttached']
    assert room['simulatedPlanes'] and room['nativeCapabilityPhase'] == 'unsupported'
    if room_only:
        assert room['restChecked'] is False, 'Room-only run unexpectedly repeated rest checks'
        receipt = {'room': room, 'samples': samples, 'verifiedChecks': checks,
                   'scope': 'Hsin first form; M3 simulator fixtures only; route/rest not run; no real ARKit sensing'}
        (output / 'native-spatial-validation.json').write_text(json.dumps(receipt, indent=2), encoding='utf-8')
        # The completion receipt precedes the optional table-preview placement.
        # Wait for a fresh rendered probe instead of taking a searching-state screenshot.
        for _ in range(30):
            preview = json.loads((documents / 'SpatialProbe.json').read_text())
            if (preview['roomTracking']['phase'] == 'anchored'
                    and abs(preview['worldPosition'][1] - 0.75) < 1e-5 and preview['parentAttached']):
                break
            time.sleep(0.1)
        else:
            raise RuntimeError('Table preview did not reach the rendered scene')
        simulator_command(device, 'io', 'screenshot', str((output / 'table-preview.png').resolve()))
        print('PASS: M3 room-only checks; Hsin first form; simulated planes; microphone off; route/rest skipped', flush=True)
        return receipt
    assert route is not None
    assert room['restChecked'] and room['restArrived'] and room['refusedWhileLying'], room
    assert route['returned'] and route['stopHeld'] and abs(route['resetZ'] + 4) < 0.02, route
    assert route['role'] == 'hsin' and route['form'] == 'first' and not route['listening']
    moving = [row for row in samples if row.get('locomotion', {}).get('phase') == 'moving']
    assert moving and all(row['worldScale'] == 1 for row in moving)
    navigation_positions = [row['worldPosition'] for row in moving if row['fullEnvironment']]
    assert any(abs(position[0]) > 0.5 for position in navigation_positions), 'Furniture detour not observed'
    walking = [row['locomotion']['clip'] for row in moving if row['locomotion'].get('clip', {}).get('clip') == 'locomotion_walk']
    played = {row.get('locomotion', {}).get('clip', {}).get('clip') for row in samples}
    assert {'locomotion_start', 'locomotion_walk', 'locomotion_stop'} <= played, 'Native start/walk/stop sequence not observed'
    assert turn_names <= played, 'Both native turn directions not observed'
    turns = [row for row in samples if row.get('locomotion', {}).get('clip', {}).get('clip') in turn_names]
    assert all(0 < row['locomotion']['turnGain'] <= 1 for row in turns)
    # The first 0.18 s intentionally blend the previous idle/walk pose into the
    # stripped turn pose; its inherited heading is not the template's root yaw.
    stable_turns = [row['locomotion']['clip'] for row in turns if row['locomotion']['clip'].get('blendProgress', 0) >= 1]
    assert {clip['clip'] for clip in stable_turns} == turn_names
    assert all(abs(clip.get('localHeading', 99)) < 0.02 for clip in stable_turns), 'Steady turn heading applied twice'
    assert all(abs(row['locomotion']['clip'].get('localHeading', 99)) < 0.35 for row in turns), 'Excessive initial turn blend heading'
    assert all(clip['entryPoseErrorRadians'] <= clip['firstPoseErrorRadians'] + 1e-6 for clip in walking)
    assert any(clip['entryTimeSeconds'] > 0 for clip in walking), 'Nonzero gait phase entry not observed'
    assert walking and all(row.get('cycleDistanceMeters', 0) > 0 for row in walking)
    assert max(row['physics']['steps'] for row in moving) > 0
    residuals = {
        name: max(row['locomotion']['clip'].get('stanceSlip', 0) for row in samples
                  if row.get('locomotion', {}).get('clip', {}).get('clip') == name)
        for name in captured_clips & gait_names
    }
    assert all(value < 0.05 for value in residuals.values()), residuals
    receipt = {'route': route, 'room': room, 'samples': samples,
               'maximumStanceSlip': max(residuals.values()), 'stanceResidualByClip': residuals,
               'maximumStableTurnHeading': max(abs(clip['localHeading']) for clip in stable_turns),
               'maximumInitialTurnHeading': max(abs(row['locomotion']['clip']['localHeading']) for row in turns),
               'scope': 'Hsin first form only; simulator fixtures are not real ARKit sensing'}
    (output / 'native-spatial-validation.json').write_text(json.dumps(receipt, indent=2), encoding='utf-8')
    simulator_command(device, 'io', 'screenshot', str((output / 'table-preview.png').resolve()))
    print('PASS: native route/stop/reset, furniture detour/rest, world scale, cloth stepping, floor/table fixtures and loss/recovery; microphone off', flush=True)
    print(f"Maximum bounded stance residual: {receipt['maximumStanceSlip']:.4f} metres", flush=True)
    return receipt


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--room-only', action='store_true', help='Only M3 room fixtures; skip route/rest and gait inspection')
    arguments = parser.parse_args()
    verify(arguments.device, arguments.app, arguments.output, room_only=arguments.room_only)


if __name__ == '__main__':
    main()
