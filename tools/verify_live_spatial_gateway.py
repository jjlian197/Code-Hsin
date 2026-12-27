"""Explicit live Agent/TTS smoke check; proposes stop, discards audio and never executes motion."""
from __future__ import annotations

import argparse
import asyncio
import base64
import io
import json
from pathlib import Path
import time
from typing import Any
import uuid
import wave

import aiohttp


async def verify(url: str, token_file: Path, role: str, output: Path) -> dict[str, Any]:
    started = time.monotonic()
    report: dict[str, Any] = dict(role=role, agent='PC Hermes default' if role == 'hsin' else 'configured OpenClaw',
                                  microphone=False, motionExecuted=False, audioPlayed=False,
                                  audioChunks=0, intentObserved=False, turnCompleted=False)
    token = token_file.read_text().strip()
    identity = uuid.uuid4().hex
    try:
        async with aiohttp.ClientSession(headers={'Authorization': 'Bearer ' + token},
                                          timeout=aiohttp.ClientTimeout(total=180)) as client:
            async with client.ws_connect(url.rstrip('/') + '/ws', max_msg_size=24 * 1024 * 1024) as socket:
                welcome = await socket.receive_json(timeout=10)
                if welcome.get('spatial_protocol') != 1:
                    raise ValueError('Gateway does not advertise spatial protocol')
                await socket.send_json(dict(type='user_text', turn_id=identity, character_id=role, language='zh',
                    text='这是一次空间协议测试。不要调用工具、发送消息或修改文件。请仅回复“收到”，并按本轮附加的空间协议提出停止动作。',
                    spatial_control=dict(protocol=1, session_id=uuid.uuid4().hex, epoch=1,
                                         character_id=role, form_id='first', targets=[], actions=['stop'])))
                async with asyncio.timeout(150):
                    while True:
                        event = await socket.receive_json(timeout=120)
                        kind = event.get('type')
                        if kind == 'spatial_intent':
                            intent = event['intent']
                            if intent['action'] != 'stop' or intent['character_id'] != role or intent['turn_id'] != identity:
                                raise ValueError('Unexpected live intent identity or action')
                            report['intentObserved'] = True
                        elif kind == 'sentence_audio':
                            audio = base64.b64decode(event['audio_base64'], validate=True)
                            with wave.open(io.BytesIO(audio), 'rb') as recording:
                                if recording.getnframes() <= 0:
                                    raise ValueError('Empty live TTS audio')
                            report['audioChunks'] += 1
                            await socket.send_json(dict(type='audio_discarded', turn_id=identity, index=event['index']))
                        elif kind in ('reply_delta', 'reply_sentence'):
                            if '<hsin_spatial>' in event.get('text', ''):
                                raise ValueError('Control marker leaked into visible reply')
                        elif kind in ('turn_error', 'spatial_intent_error', 'protocol_error'):
                            report['failureEvent'] = kind
                            raise ValueError('Live gateway returned ' + str(kind))
                        elif kind == 'turn_done':
                            report['turnCompleted'] = True
                            break
                if not report['intentObserved'] or not report['audioChunks']:
                    raise ValueError('Missing live Agent proposal or TTS audio')
        report['passed'] = True
    except Exception as error:
        report['passed'] = False
        report['failureType'] = type(error).__name__
        raise
    finally:
        report['seconds'] = round(time.monotonic() - started, 3)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, indent=2) + '\n')
        print(json.dumps(report), flush=True)
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--url', default='http://192.168.50.189:18767')
    parser.add_argument('--token-file', type=Path, default=Path.home() / 'Library/Application Support/Hsin/bridge-token')
    parser.add_argument('--role', choices=('hsin', 'aemeath'), required=True)
    parser.add_argument('--output', type=Path, required=True)
    options = parser.parse_args()
    asyncio.run(verify(options.url, options.token_file, options.role, options.output))


if __name__ == '__main__':
    main()
