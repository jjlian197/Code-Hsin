"""Native intent execution against an isolated loopback gateway and simulated room/user."""
from __future__ import annotations

import argparse
import asyncio
import json
from pathlib import Path
import tempfile
import time
from typing import Any
from unittest.mock import patch

from aiohttp import web
from aiohttp.test_utils import TestServer
from src.core.spatial_intent import SpatialCommandLedger
from src.core.vision_gateway import HeadsetSession, SPATIAL_HEARTBEAT_SECONDS, create_app
from tools.verify_vision_spatial import simulator_command

TOKEN = 'hsin-spatial-intent-local-fixture-only'


class FixtureState:
    def __init__(self) -> None:
        self.sessions: list[HeadsetSession] = []
        self.muted = False
        self.unexpected_audio = False
        self.legacy_contexts: list[bool] = []


class UnusedRecognizer:
    def __init__(self, *arguments: Any) -> None: pass
    def transcribe(self, *arguments: Any) -> None: raise AssertionError('Fixture must not record')
    def cancel(self) -> None: pass
    def close(self) -> None: pass


async def verify(device: str, application: Path, output: Path) -> dict[str, Any]:
    state = FixtureState()

    class Session(HeadsetSession):
        def __init__(self, *arguments: Any, **settings: Any) -> None:
            super().__init__(*arguments, **settings)
            state.sessions.append(self)
        async def spatial_heartbeat(self) -> None:
            try:
                while not self.socket.closed:
                    await asyncio.sleep(SPATIAL_HEARTBEAT_SECONDS)
                    if not state.muted:
                        await self.socket.send_json({'type': 'spatial_heartbeat', 'spatial_protocol': 1})
            except (ConnectionError, RuntimeError):
                return

    class Agent:
        def __init__(self, *arguments: Any) -> None: pass
        async def chat(self, text: str, language: str, delta: Any, **settings: Any) -> str:
            if text.startswith('fixture-turn-error'):
                raise RuntimeError('Isolated backend unavailable fixture')
            if text.startswith('fixture-drop'):
                for session in state.sessions:
                    if not session.socket.closed:
                        await session.socket.close()
                return ''
            if text.startswith('fixture-mute'):
                state.muted = True
                return ''
            if text.startswith('fixture-delay'):
                await asyncio.sleep(.6)
                proposal = {'action': 'follow'}
            elif text.startswith('fixture-move'):
                proposal = {'action': 'move_to', 'target_id': 'patrol_stop_1'}
            elif text.startswith('fixture-invalid'):
                proposal = {'action': 'move_to', 'target_id': 'unknown'}
            elif text.startswith('fixture-expired'):
                proposal = {'action': 'keep_distance', 'distance': 1.25}
            elif text.startswith('fixture-distance'):
                proposal = {'action': 'keep_distance', 'distance': 2}
            elif text.startswith('fixture-patrol'):
                proposal = {'action': 'patrol'}
            elif text.startswith('fixture-stop'):
                proposal = {'action': 'stop'}
            else:
                proposal = {'action': 'follow'}
            reply = '<hsin_spatial>' + json.dumps(proposal) + '</hsin_spatial>'
            await delta(reply[:7]); await delta(reply[7:])
            return reply

    class SilentVoice:
        def __init__(self, *arguments: Any) -> None: pass
        def synthesize(self, *arguments: Any) -> None:
            state.unexpected_audio = True
            raise AssertionError('Silent fixture must not synthesize audio')
        def cancel(self) -> None: pass
        def close(self) -> None: pass

    original_issue = SpatialCommandLedger.issue
    def issue(ledger: SpatialCommandLedger, context: dict[str, Any], turn: str, proposal: dict[str, Any], **settings: Any) -> dict[str, Any]:
        intent = original_issue(ledger, context, turn, proposal, **settings)
        if proposal.get('distance') == 1.25:
            intent['issued_at'], intent['expires_at'] = time.time() - 2, time.time() - 1
        return intent

    async def legacy_socket(request: web.Request) -> web.WebSocketResponse:
        if request.headers.get('Authorization') != 'Bearer ' + TOKEN:
            raise web.HTTPUnauthorized()
        socket = web.WebSocketResponse()
        await socket.prepare(request)
        await socket.send_json({'type': 'welcome', 'service': 'hsin-vision-gateway', 'protocol': 1, 'characters': []})
        async for message in socket:
            if message.type != web.WSMsgType.TEXT:
                continue
            command = json.loads(message.data)
            if command.get('type') == 'user_text':
                state.legacy_contexts.append('spatial_control' in command)
                await socket.send_json({'type': 'turn_done', 'turn_id': command['turn_id'], 'reply': '旧版网关测试'})
            elif command.get('type') == 'interrupt':
                await socket.send_json({'type': 'interrupted'})
        return socket

    configuration = {'speech_bridge': {}, 'stt': {}, 'chat': {provider: {} for provider in ['hermes', 'openclaw', 'deepseek', 'ollama']}}
    profiles = {'hsin': {'name': '心', 'persona': 'fixture', 'voice': {'remote_voice': 'hsin'}, 'chat': {'enabled': True, 'provider': 'hermes'}}}
    with tempfile.TemporaryDirectory(prefix='hsin-intent-gateway-') as runtime, patch('src.core.vision_gateway.HeadsetSession', Session), patch.object(SpatialCommandLedger, 'issue', issue):
        gateway = TestServer(create_app(configuration, profiles, TOKEN, Path(runtime), backend_factory=Agent,
            voice_factory=SilentVoice, recognizer_factory=UnusedRecognizer))
        legacy_app = web.Application()
        legacy_app.router.add_get('/ws', legacy_socket)
        legacy = TestServer(legacy_app)
        await gateway.start_server(); await legacy.start_server()
        try:
            application_id = 'com.hsin.spatial'
            await asyncio.to_thread(simulator_command, device, 'terminate', application_id, check=False)
            await asyncio.to_thread(simulator_command, device, 'install', str(application.resolve()))
            started = time.time()
            await asyncio.to_thread(simulator_command, device, 'launch', application_id, '--character-hsin', '--form-first',
                '--immersive-check', f'--spatial-intent-check-port={gateway.port}', f'--spatial-intent-legacy-port={legacy.port}')
            container = Path(await asyncio.to_thread(simulator_command, device, 'get_app_container', application_id, 'data'))
            documents = container / 'Documents'
            receipt_path = documents / 'SpatialIntentCheck.json'
            output.mkdir(parents=True, exist_ok=True)
            captured = False
            for _ in range(640):
                probe_path = documents / 'SpatialProbe.json'
                if not captured and probe_path.exists() and probe_path.stat().st_mtime >= started:
                    snapshot = json.loads(probe_path.read_text())
                    if abs(snapshot['worldPosition'][0]) > .8 and snapshot.get('locomotion', {}).get('phase') == 'moving':
                        await asyncio.to_thread(simulator_command, device, 'io', 'screenshot', str((output / 'intent-moving.png').resolve()))
                        captured = True
                if receipt_path.exists() and receipt_path.stat().st_mtime >= started:
                    receipt = json.loads(receipt_path.read_text())
                    break
                await asyncio.sleep(.25)
            else:
                raise RuntimeError('Native intent receipt missing')
            ledger = [entry for session in state.sessions for entry in session.spatial_commands.commands.values()]
            report = {'native': receipt, 'ledger': ledger, 'legacyContexts': state.legacy_contexts, 'unexpectedAudio': state.unexpected_audio}
            (output / 'native-intent.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
            checks = ['defaultOff', 'backendErrorDisplayed', 'acceptedBeforeArrival', 'actualArrival', 'invalidRefused', 'expiredRefused',
                      'delayedRefused', 'disconnectHeld', 'manualSurvived', 'heartbeatStopped', 'legacyFallback',
                      'agentPatrol', 'agentAutomaticPatrol', 'agentDistance', 'agentStop', 'blockedHeld']
            assert all(receipt[key] for key in checks), {key: receipt[key] for key in checks}
            assert receipt['role'] == 'hsin' and receipt['form'] == 'first' and not receipt['listening'] and captured
            assert any(entry['intent']['action'] == 'move_to' and entry['status'] == 'completed' for entry in ledger)
            assert any(entry['intent']['action'] == 'move_to' and entry['status'] == 'failed' for entry in ledger)
            assert any(entry['intent']['action'] == 'stop' and entry['status'] == 'completed' for entry in ledger)
            assert any(entry['intent']['action'] == 'patrol' and entry['status'] == 'cancelled' for entry in ledger)
            assert any(entry['intent']['action'] == 'keep_distance' and entry['status'] == 'cancelled' for entry in ledger)
            assert any(entry['status'] == 'rejected' for entry in ledger)
            assert not any(state.legacy_contexts) and state.legacy_contexts and not state.unexpected_audio
            print('PASS: real headset websocket to isolated gateway, accepted-before-arrival, rendered target completion/receipts, invalid/expired/stale refusal, disconnect freeze, manual task preserved, heartbeat timeout and old-gateway fallback; Hsin first form; microphone off', flush=True)
            return report
        finally:
            await gateway.close(); await legacy.close()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    arguments = parser.parse_args()
    asyncio.run(verify(arguments.device, arguments.app, arguments.output))


if __name__ == '__main__':
    main()
