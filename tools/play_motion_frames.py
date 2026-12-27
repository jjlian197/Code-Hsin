"""Play a baked frame sequence on the visionOS motion-debug receiver in a loop.

默认逐帧模式：每帧一次 TCP 连接（接收端协议约束），发送节奏按帧间隔控制并统计回执耗时。
--clip 模式：把整段序列量化打包为单个 clip 命令上传，由头显本地按时间轴插值循环，
Mac 断开后播放继续，不受逐帧往返耗时限制。

协议与动作库读取实现在 src/core/motion_link.py；本模块只保留发送节奏等命令行编排。
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import statistics
import time

from src.core.motion_link import (MOTION_RECEIVER_PORT, encode_clip_command,
                                  load_baked_motion, send_motion_command as send_command)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--host', required=True)
    parser.add_argument('--port', type=int, default=MOTION_RECEIVER_PORT)
    parser.add_argument('--token-file', type=Path, help='Private file containing the pairing code')
    parser.add_argument('--frames-dir', type=Path, required=True)
    parser.add_argument('--interval', type=float, default=0.1,
                        help='Seconds between frames; 0.1 replays the source 10 Hz sampling')
    parser.add_argument('--loops', type=int, default=2,
                        help='Loop count in frame mode; 0 keeps looping until interrupted')
    parser.add_argument('--clip', action='store_true',
                        help='Upload the whole sequence as one timeline clip instead of per-frame poses')
    parser.add_argument('--reset', action='store_true', default=None,
                        help='Restore idle afterwards; frame mode defaults on, clip mode defaults off')
    parser.add_argument('--no-reset', dest='reset', action='store_false')
    parser.add_argument('--dry-run', action='store_true', help='Print the plan without sending')
    options = parser.parse_args()
    pairing_code = (options.token_file.read_text().strip() if options.token_file
                    else os.environ.get('HSIN_MOTION_CODE', '').strip())
    if not pairing_code and not options.dry_run:
        parser.error('Provide --token-file or HSIN_MOTION_CODE')

    motion = load_baked_motion(options.frames_dir)
    if options.clip:
        command = encode_clip_command(motion)
        plan = {'mode': 'clip', 'name': command['name'], 'frames': len(command['frameTimes']),
                'durationSeconds': command['frameTimes'][-1], 'packetKB': len(json.dumps(command)) // 1024}
        print(json.dumps(plan, ensure_ascii=False))
        if options.dry_run:
            return
        response = send_command(options.host, options.port, pairing_code, command)
        print(json.dumps(response, ensure_ascii=False))
        if options.reset:
            send_command(options.host, options.port, pairing_code, {'type': 'reset'})
            print(json.dumps({'reset': True}, ensure_ascii=False))
        return

    # 逐帧模式是 clip 之前的旧通道：把加载的骨架序列还原为逐帧姿势包再发送。
    packets = [{'type': 'pose', 'name': f"{motion['name']}_{round(time_seconds * 60):03d}",
                'sourceSHA256': motion['sourceSHA256'], 'jointNames': motion['jointNames'],
                'transforms': transforms}
               for time_seconds, transforms in zip(motion['frameTimes'], motion['transforms'])]
    plan = {'mode': 'frames', 'frames': len(packets), 'loops': options.loops,
            'intervalSeconds': options.interval, 'firstFrame': packets[0]['name']}
    print(json.dumps(plan, ensure_ascii=False))
    if options.dry_run:
        return

    roundtrip_seconds: list[float] = []
    interrupted = False
    try:
        for loop in range(options.loops if options.loops else 10 ** 9):
            for packet in packets:
                started = time.monotonic()
                response = send_command(options.host, options.port, pairing_code, packet)
                elapsed = time.monotonic() - started
                roundtrip_seconds.append(elapsed)
                print(json.dumps({'loop': loop, 'frame': packet['name'],
                                  'roundtripSeconds': round(elapsed, 3),
                                  'joints': response.get('joints', response.get('boneCount'))},
                                 ensure_ascii=False))
                # 帧间隔从回执后起算：接收端处理慢时自动放慢，避免请求积压。
                remaining = options.interval - elapsed
                if remaining > 0:
                    time.sleep(remaining)
    except KeyboardInterrupt:
        interrupted = True

    if roundtrip_seconds:
        print(json.dumps({'roundtripMin': round(min(roundtrip_seconds), 3),
                          'roundtripMedian': round(statistics.median(roundtrip_seconds), 3),
                          'roundtripMax': round(max(roundtrip_seconds), 3),
                          'sent': len(roundtrip_seconds), 'interrupted': interrupted}, ensure_ascii=False))
        slowest = max(roundtrip_seconds)
        if slowest > options.interval:
            print(f'提示：最慢回执 {slowest:.3f}s 超过帧间隔 {options.interval}s，'
                  '接收端无法维持该帧率，建议增大 --interval。')
    # 帧循环模式未显式给出 --reset/--no-reset 时默认恢复待机；clip 模式已在上方返回。
    if options.reset is not False:
        send_command(options.host, options.port, pairing_code, {'type': 'reset'})
        print(json.dumps({'reset': True}, ensure_ascii=False))


if __name__ == '__main__':
    main()
