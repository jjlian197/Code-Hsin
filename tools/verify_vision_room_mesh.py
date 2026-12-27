"""Inspect first-form M4 room-mesh rendering with explicitly simulated geometry."""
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
                      '--immersive-check', '--spatial-mesh-check')
    documents = Path(simulator_command(device, 'get_app_container', application_id, 'data')) / 'Documents'
    output.mkdir(parents=True, exist_ok=True)
    captured: dict[str, Any] = {}
    for _ in range(360):
        receipt_path = documents / 'SpatialMeshCheck.json'
        render_path = documents / 'SpatialMeshRender.json'
        if receipt_path.exists() and receipt_path.stat().st_mtime >= started and render_path.exists():
            receipt = json.loads(receipt_path.read_text())
            render = json.loads(render_path.read_text())
            stage = receipt['stages'][-1]['stage']
            if stage in {'occlusion', 'debug', 'removed'} and stage not in captured:
                captured[stage] = render
                simulator_command(device, 'io', 'screenshot', str((output / (stage + '.png')).resolve()))
            if stage == 'stopped':
                break
        time.sleep(.25)
    else:
        raise RuntimeError('M4 mesh fixture check did not finish')
    observations = {'receipt': receipt, 'renderByStage': captured,
                    'scope': 'Hsin first form; simulated mesh only; navigation not yet tested'}
    (output / 'native-room-mesh.json').write_text(json.dumps(observations, indent=2), encoding='utf-8')
    assert receipt['role'] == 'hsin' and receipt['form'] == 'first' and not receipt['listening']
    assert not receipt['nativeSupported'], 'Capability expectation needs review on a different simulator SDK'
    stages = {stage['stage']: stage for stage in receipt['stages']}
    assert stages['occlusion']['phase'] == 'ready' and stages['debug']['debug']
    assert stages['removed']['meshCount'] == 0 and stages['removed']['phase'] == 'searching'
    assert stages['lost']['phase'] == 'lost'
    assert stages['resumedNeedsFreshMesh']['phase'] == 'searching' and stages['resumedNeedsFreshMesh']['meshCount'] == 0
    assert stages['stopped']['phase'] == 'stopped'
    assert receipt['fixtureInput'] and all(stage['simulated'] for stage in receipt['stages'] if stage['stage'] != 'stopped')
    assert set(captured) == {'occlusion', 'debug', 'removed'}
    assert captured['occlusion']['enabled'] and captured['occlusion']['count'] == 1 and captured['occlusion']['occlusionMaterials'] == 1
    assert captured['debug']['enabled'] and captured['debug']['occlusionMaterials'] == 0
    assert not captured['removed']['enabled'] and captured['removed']['count'] == 0
    assert all(render['inputTargets'] == 0 for render in captured.values())
    print('PASS: native mesh rendering/material, removal, lost/fresh recovery, stop; Hsin first, microphone off')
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
