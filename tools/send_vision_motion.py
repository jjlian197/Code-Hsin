"""Send a pose or playback command to the visionOS local motion-debug receiver."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path

# 协议实现住在 src/core（打包与桌面桥接共用），本工具只保留命令行入口。
from src.core.motion_link import MOTION_RECEIVER_PORT, send_motion_command as send_command


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--host', required=True)
    parser.add_argument('--port', type=int, default=MOTION_RECEIVER_PORT)
    parser.add_argument('--token-file', type=Path, help='Private file containing the pairing code')
    actions = parser.add_mutually_exclusive_group(required=True)
    actions.add_argument('--pose', type=Path)
    actions.add_argument('--motion')
    actions.add_argument('--reset', action='store_true')
    actions.add_argument('--status', action='store_true')
    options = parser.parse_args()
    pairing_code = (options.token_file.read_text().strip() if options.token_file
                    else os.environ.get('HSIN_MOTION_CODE', '').strip())
    if not pairing_code:
        parser.error('Provide --token-file or HSIN_MOTION_CODE')
    command: dict[str, object]
    if options.pose:
        command = json.loads(options.pose.read_text())
        if command.get('type') != 'pose':
            parser.error('Pose file must contain a pose command')
    elif options.motion:
        command = {'type': 'motion', 'name': options.motion}
    else:
        command = {'type': 'reset' if options.reset else 'status'}
    print(json.dumps(send_command(options.host, options.port, pairing_code, command),
                     ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
