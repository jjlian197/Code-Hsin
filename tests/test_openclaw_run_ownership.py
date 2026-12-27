from __future__ import annotations

import asyncio
import json
import os
from typing import Any
import unittest
from unittest.mock import patch

import websockets

from src.core.chat_backends import OpenClawBridge


class OpenClawOwnershipTests(unittest.IsolatedAsyncioTestCase):
    async def exercise(self, cancel: bool) -> tuple[str | None, list[str], list[dict[str, Any]]]:
        requests: list[dict[str, Any]] = []
        chunks: list[str] = []
        started = asyncio.Event()
        aborted = asyncio.Event()
        session = 'agent:main:main'

        async def handler(socket: Any) -> None:
            await socket.send(json.dumps(dict(type='event', event='connect.challenge')))
            try:
                async for encoded in socket:
                    request = json.loads(encoded)
                    requests.append(request)
                    method = request['method']
                    if method == 'chat.abort':
                        aborted.set()
                    payload = {}
                    if method == 'chat.send':
                        payload = dict(runId=request['params']['idempotencyKey'])
                    await socket.send(json.dumps(dict(type='res', id=request['id'], ok=True, payload=payload)))
                    if method == 'chat.send':
                        run = request['params']['idempotencyKey']
                        await socket.send(json.dumps(dict(type='event', event='chat', payload=dict(
                            sessionKey=session, runId='another-client-run', state='final',
                            message=dict(content=[dict(text='foreign spatial proposal')])))))
                        if not cancel:
                            await socket.send(json.dumps(dict(type='event', event='agent', payload=dict(
                                sessionKey=session, runId=run, stream='assistant', data=dict(text='own reply')))))
                            await socket.send(json.dumps(dict(type='event', event='chat', payload=dict(
                                sessionKey=session, runId=run, state='final', message=dict(content=[dict(text='own reply')])))))
                        started.set()
            except websockets.ConnectionClosed:
                pass

        async def delta(text: str) -> None:
            chunks.append(text)

        async with websockets.serve(handler, '127.0.0.1', 0) as server:
            port = server.sockets[0].getsockname()[1]
            backend = OpenClawBridge(dict(url=f'ws://127.0.0.1:{port}', token='synthetic', session=session))
            with patch.dict(os.environ, {'OPENCLAW_GATEWAY_TOKEN': 'synthetic'}):
                task = asyncio.create_task(backend.chat('test', 'zh', delta))
                await asyncio.wait_for(started.wait(), 3)
                if cancel:
                    task.cancel()
                    with self.assertRaises(asyncio.CancelledError):
                        await task
                    await asyncio.wait_for(aborted.wait(), 3)
                    reply = None
                else:
                    reply = await asyncio.wait_for(task, 3)
        return reply, chunks, requests

    async def test_same_session_foreign_run_is_not_a_reply(self) -> None:
        reply, chunks, requests = await self.exercise(cancel=False)
        self.assertEqual(reply, 'own reply')
        self.assertEqual(chunks, ['own reply'])
        self.assertFalse(any(request['method'] == 'chat.abort' for request in requests))

    async def test_cancellation_aborts_only_the_submitted_run(self) -> None:
        _, chunks, requests = await self.exercise(cancel=True)
        sent = next(request for request in requests if request['method'] == 'chat.send')
        abort = next(request for request in requests if request['method'] == 'chat.abort')
        self.assertEqual(abort['params'], dict(sessionKey='agent:main:main', runId=sent['params']['idempotencyKey']))
        self.assertEqual(chunks, [])


if __name__ == '__main__':
    unittest.main()
