from __future__ import annotations

import asyncio
from pathlib import Path
import tempfile
from typing import Any
import unittest
from unittest.mock import patch

from aiohttp import ClientSession
from aiohttp.test_utils import TestServer
from src.core.vision_gateway import create_app
from test_spatial_intent import context
from test_vision_gateway import Backend, Voice, Recognizer


class SpatialBackend(Backend):
    async def chat(self, text: str, language: str, delta: Any, **settings: Any) -> str:
        self.history.append(text)
        proposal = '{"action":"keep_distance","distance":true}' if text.startswith('bad') else '{"action":"follow"}'
        reply = '收到，我会请求本地检查。<hsin_spatial>' + proposal + '</hsin_spatial>'
        # Deliberately split the marker across backend chunks.
        for chunk in [reply[:19], reply[19:24], reply[24:]]:
            await delta(chunk)
        return reply


class SpatialGatewayTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        Backend.instances = []
        self.directory = tempfile.TemporaryDirectory()
        self.token = 't' * 64
        configuration = {'speech_bridge': {}, 'stt': {}, 'chat': {'hermes': {'transport': 'pc_bridge'},
            'openclaw': {'agent': 'reference-aemeath'}}}
        profiles = {role: {'name': role, 'persona': role + ' persona', 'voice': {'remote_voice': role},
            'chat': {'enabled': True, 'provider': provider}} for role, provider in [('hsin', 'hermes'), ('aemeath', 'openclaw')]}
        self.remote = patch('src.core.vision_gateway.RemoteHermesBridge',
                            lambda configuration: SpatialBackend('hermes', {'profile': 'default'}))
        self.remote.start()
        self.server = TestServer(create_app(configuration, profiles, self.token, Path(self.directory.name),
            backend_factory=SpatialBackend, voice_factory=Voice, recognizer_factory=Recognizer))
        await self.server.start_server()
        self.client = ClientSession()

    async def asyncTearDown(self) -> None:
        await self.client.close()
        await self.server.close()
        self.remote.stop()
        self.directory.cleanup()

    async def connect(self) -> Any:
        socket = await self.client.ws_connect(self.server.make_url('/ws'), headers={'Authorization': 'Bearer ' + self.token})
        self.assertEqual((await socket.receive_json())['spatial_protocol'], 1)
        return socket

    async def turn(self, socket: Any, turn: str, role: str, text: str = 'hello') -> list[dict[str, Any]]:
        await socket.send_json({'type': 'user_text', 'turn_id': turn, 'character_id': role, 'text': text,
            'spatial_control': context(role)})
        events = []
        while True:
            event = await asyncio.wait_for(socket.receive_json(), 2)
            events.append(event)
            if event['type'] in ('turn_done', 'turn_error'):
                return events

    async def test_routes_existing_agents_and_never_speaks_sidecar(self) -> None:
        socket = await self.connect()
        for index, role in enumerate(('hsin', 'aemeath')):
            events = await self.turn(socket, str(index + 1) * 32, role)
            intent = next(event['intent'] for event in events if event['type'] == 'spatial_intent')
            self.assertEqual((intent['character_id'], intent['form_id'], intent['action']), (role, 'first', 'follow'))
            self.assertEqual(intent['control_epoch'], 3)
            self.assertEqual(intent['expires_at'] - intent['issued_at'], 20)
            for event in events:
                if event['type'] in ('reply_delta', 'sentence_audio'):
                    self.assertNotIn('hsin_spatial', event.get('text', ''))
                    self.assertNotIn('"action"', event.get('text', ''))
            self.assertEqual(events[-1]['reply'], '收到，我会请求本地检查。')
        self.assertEqual([backend.provider for backend in Backend.instances], ['hermes', 'openclaw'])
        self.assertEqual(Backend.instances[0].configuration['profile'], 'default')
        self.assertEqual(Backend.instances[1].configuration['agent'], 'reference-aemeath')
        await socket.close()

    async def test_invalid_sidecar_does_not_execute_or_break_normal_reply(self) -> None:
        socket = await self.connect()
        events = await self.turn(socket, '1' * 32, 'hsin', 'bad')
        self.assertNotIn('spatial_intent', [event['type'] for event in events])
        self.assertIn('spatial_intent_error', [event['type'] for event in events])
        self.assertEqual(events[-1]['type'], 'turn_done')
        self.assertEqual(events[-1]['reply'], '收到，我会请求本地检查。')
        await socket.close()

    async def test_receipts_are_acknowledged_and_return_to_same_role_next_turn(self) -> None:
        socket = await self.connect()
        events = await self.turn(socket, '1' * 32, 'hsin')
        intent = next(event['intent'] for event in events if event['type'] == 'spatial_intent')
        for sequence, status in enumerate(('accepted', 'executing', 'completed'), 1):
            receipt = {key: intent[key] for key in ('command_id', 'control_session', 'control_epoch', 'character_id', 'form_id', 'turn_id')}
            receipt.update(status=status, reason='实际状态', phase='completed' if status == 'completed' else 'moving', sequence=sequence, at=100 + sequence)
            await socket.send_json({'type': 'spatial_result', 'result': receipt})
            acknowledgment = await asyncio.wait_for(socket.receive_json(), 2)
            self.assertEqual(acknowledgment['type'], 'spatial_result_ack')
            self.assertEqual(acknowledgment['sequence'], sequence)
        await self.turn(socket, '2' * 32, 'hsin')
        self.assertIn('"status": "completed"', Backend.instances[0].history[-1])
        await self.turn(socket, '3' * 32, 'aemeath')
        self.assertNotIn(intent['command_id'], Backend.instances[1].history[-1])
        await socket.close()

    async def test_spatial_heartbeat_survives_turn_completion(self) -> None:
        with patch('src.core.vision_gateway.SPATIAL_HEARTBEAT_SECONDS', 0.01):
            socket = await self.connect()
            await self.turn(socket, '1' * 32, 'hsin')
            heartbeat = await asyncio.wait_for(socket.receive_json(), 1)
            self.assertEqual(heartbeat['type'], 'spatial_heartbeat')
            self.assertEqual(heartbeat['spatial_protocol'], 1)
            self.assertNotIn('turn_id', heartbeat)
            await socket.close()
