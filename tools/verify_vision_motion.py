"""Verify real visionOS motion-debug writes and rejection without disturbing a valid pose."""
from __future__ import annotations

import argparse
import copy
import json
from pathlib import Path
import time
from typing import Any

from src.core.motion_link import send_motion_command as send_command


def verify(host: str, port: int, pairing_code: str, pose_directory: Path) -> dict[str, Any]:
    def send(command: dict[str, Any], code: str = pairing_code) -> dict[str, Any]:
        return send_command(host, port, code, command)

    receipts: list[dict[str, Any]] = []
    initial = send({'type': 'status'})
    assert initial['ready'], 'Model is not ready'
    try:
        for pose_name in ('t_pose', 'a_pose'):
            packet: dict[str, Any] = json.loads((pose_directory / (pose_name + '.json')).read_text())
            receipt = send(packet)
            assert receipt['renderPaletteVerified'], 'No rendered ModelEntity palette verified'
            assert receipt['renderReadbackMaximumError'] < 1e-5
            time.sleep(1)
            held = send({'type': 'status'})['externalPose']
            assert held['pose'] == pose_name and held['renderReadbackMaximumError'] < 1e-5
            receipts.append({'pose': pose_name, 'write': receipt, 'held': held})
        rejected: list[str] = []
        malformed_packets = {
            'wrong model': dict(packet, sourceSHA256='0' * 64),
            'wrong joints': dict(packet, jointNames=['unknown'] * len(packet['jointNames'])),
            'short transform': copy.deepcopy(packet),
            'invalid quaternion': copy.deepcopy(packet),
        }
        malformed_packets['short transform']['transforms'][0] = [0]
        malformed_packets['invalid quaternion']['transforms'][0][3:] = [0, 0, 0, 0]
        for label, malformed in malformed_packets.items():
            try:
                send(malformed)
            except ValueError:
                rejected.append(label)
            else:
                raise AssertionError('Accepted ' + label)
            assert send({'type': 'status'})['externalPose']['pose'] == 'a_pose'
        try:
            send({'type': 'reset'}, 'incorrect-pairing-code')
        except ValueError:
            rejected.append('wrong pairing code')
        else:
            raise AssertionError('Accepted incorrect pairing code')
        motion = send({'type': 'motion', 'name': 'wave'})
        assert motion['activeMotion'] == 'wave'
        assert not send({'type': 'status'})['externalPose']
        return {'initial': initial, 'poses': receipts, 'rejected': rejected, 'motion': motion}
    finally:
        send({'type': 'reset'})
        restored = send({'type': 'status'})
        assert restored['activeMotion'] in ('idle', 'idle_breathing') and not restored['externalPose']


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--host', required=True)
    parser.add_argument('--port', type=int, default=18767)
    parser.add_argument('--token-file', type=Path, required=True)
    parser.add_argument('--poses', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    options = parser.parse_args()
    receipt = verify(options.host, options.port, options.token_file.read_text().strip(), options.poses)
    options.report.parent.mkdir(parents=True, exist_ok=True)
    options.report.write_text(json.dumps(receipt, ensure_ascii=False, indent=2))
    print('Motion receiver verified; report: ' + str(options.report))


if __name__ == '__main__':
    main()
