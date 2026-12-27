"""Run first-form native execution against the configured real gateway; never start an Agent."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import time
from typing import Any

from tools.verify_vision_spatial import simulator_command


def verify(device: str, application: Path, output: Path, unavailable: bool,
           gateway_url: str, token_file: Path | None = None) -> dict[str, Any]:
    application_id = 'com.hsin.spatial'
    simulator_command(device, 'terminate', application_id, check=False)
    simulator_command(device, 'install', str(application.resolve()))
    documents = Path(simulator_command(device, 'get_app_container', application_id, 'data')) / 'Documents'
    if token_file is not None:
        token = token_file.read_text().strip()
        if len(token) < 32 or any(character.isspace() for character in token):
            raise ValueError('Invalid private installer credential')
        documents.mkdir(parents=True, exist_ok=True)
        # Use the existing installer-to-Keychain path; never put secrets in argv/logs.
        descriptor = os.open(documents / 'HsinConnection.json', os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, 'w') as stream:
            json.dump(dict(bridgeURL='https://bridge.oieasklja.icu', gatewayURL=gateway_url, token=token), stream)
    started = time.time()
    simulator_command(device, 'launch', application_id, '--character-hsin', '--form-first',
                      '--immersive-check', '--spatial-live-intent-check')
    receipt_path = documents / 'SpatialLiveIntentCheck.json'
    output.mkdir(parents=True, exist_ok=True)
    captured = False
    for _ in range(840):
        if receipt_path.exists() and receipt_path.stat().st_mtime >= started:
            receipt = json.loads(receipt_path.read_text())
            break
        probe = documents / 'SpatialProbe.json'
        if not captured and probe.exists() and probe.stat().st_mtime >= started:
            snapshot = json.loads(probe.read_text())
            if snapshot.get('locomotion', {}).get('phase') == 'moving':
                simulator_command(device, 'io', 'screenshot', str((output / 'live-motion.png').resolve()))
                captured = True
        time.sleep(.25)
    else:
        raise RuntimeError('Live native receipt did not arrive')
    (output / 'native-live-intent.json').write_text(json.dumps(receipt, indent=2))
    assert receipt['role'] == 'hsin' and receipt['form'] == 'first'
    assert receipt['realGateway'] and receipt['simulatedRoom'] and receipt['simulatedUser']
    assert receipt['gatewayURL'].rstrip('/') == gateway_url.rstrip('/')
    assert receipt['connectionReady'] and receipt['turnSubmitted'] and receipt['spatialContextSubmitted'], 'Native connection/context was not submitted'
    assert not receipt['listening'] and not receipt['audioPlayed']
    events = receipt['final']['events']
    if unavailable:
        assert receipt['turnErrorObserved'] and receipt['motionUnchanged']
        assert receipt['final']['status'] == '对话后端出错，AI 动作已取消'
        assert not receipt['actualArrival'] and not any(event['status'] in ('accepted', 'completed') for event in events)
        print('PASS: native real gateway request/context sent; backend error observed; first-form model stayed still; no false acceptance/completion; mic and playback off')
    else:
        assert receipt['actualArrival'] and receipt['completionAcknowledged'] and not receipt['motionUnchanged'] and not receipt['turnErrorObserved']
        assert any(event['status'] == 'accepted' for event in events)
        assert any(event['status'] == 'completed' for event in events)
        print('PASS: real role-default Agent intent reached native executor and actual first-form target; mic and playback off')
    return receipt


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--gateway-url', default='http://192.168.50.189:18767')
    parser.add_argument('--expect-unavailable', action='store_true')
    parser.add_argument('--seed-token-file', type=Path, help='Optional existing shared installer credential, consumed into simulator Keychain')
    options = parser.parse_args()
    verify(options.device, options.app, options.output, options.expect_unavailable, options.gateway_url, options.seed_token_file)


if __name__ == '__main__':
    main()
