from __future__ import annotations

import unittest
from typing import Any
from src.core.spatial_intent import CLOSE, OPEN, SpatialCommandLedger, SpatialReplyFilter, parse_reply, validate_context


def context(role: str = 'hsin') -> dict[str, Any]:
    return {'protocol': 1, 'session_id': 'a' * 32, 'epoch': 3, 'character_id': role, 'form_id': 'first',
            'targets': ['patrol_stop_1'], 'actions': ['stop', 'follow', 'patrol', 'move_to', 'keep_distance']}


class SpatialIntentTests(unittest.TestCase):
    def test_every_marker_boundary_is_hidden_from_stream(self) -> None:
        raw = '我会请求本地检查。' + OPEN + '{"action":"follow"}' + CLOSE
        for boundary in range(len(raw) + 1):
            filter = SpatialReplyFilter()
            visible = filter.feed(raw[:boundary]) + filter.feed(raw[boundary:])
            self.assertEqual(visible, '我会请求本地检查。')
        filter = SpatialReplyFilter()
        self.assertEqual(''.join(filter.feed(character) for character in raw), '我会请求本地检查。')
        self.assertEqual(parse_reply(raw, context())[:2], ('我会请求本地检查。', {'action': 'follow'}))

    def test_plain_reply_and_partial_marker_are_preserved_at_finish(self) -> None:
        self.assertEqual(parse_reply('普通对话。', context()), ('普通对话。', None, None))
        raw = '小于号 <h'
        filter = SpatialReplyFilter()
        self.assertEqual(filter.feed(raw), '小于号 ')
        self.assertEqual(parse_reply(raw, context()), (raw, None, None))

    def test_only_supported_strict_arguments_are_accepted(self) -> None:
        valid = ['{"action":"stop"}', '{"action":"patrol"}', '{"action":"move_to","target_id":"patrol_stop_1"}',
                 '{"action":"keep_distance","distance":2.5}']
        for encoded in valid:
            self.assertIsNotNone(parse_reply('正常回复' + OPEN + encoded + CLOSE, context())[1])
        invalid = ['[]', '{"action":"teleport"}', '{"action":"follow","x":4}', '{"action":"follow","distance":2}',
                   '{"action":"keep_distance","distance":true}', '{"action":"keep_distance","distance":NaN}',
                   '{"action":"move_to","target_id":"unknown"}', '{"action":"keep_distance","distance":4}',
                   '{"action":"move_to","target_id":[]}', '{"action":[]}',
                   '{"action":"stop","action":"follow"}', '[' * 1000 + ']' * 1000]
        for encoded in invalid:
            visible, proposal, error = parse_reply('正常回复' + OPEN + encoded + CLOSE, context())
            self.assertEqual(visible, '正常回复')
            self.assertIsNone(proposal, encoded)
            self.assertIsNotNone(error, encoded)
        for malformed in [OPEN + '{}' + CLOSE + 'extra', OPEN + '{}' + OPEN + CLOSE, OPEN + 'x' * 2049 + CLOSE]:
            self.assertIsNotNone(parse_reply(malformed, context())[2])

    def test_context_role_budget_and_bool_rejection(self) -> None:
        self.assertEqual(validate_context(context(), 'hsin'), context())
        for change in [{'epoch': True}, {'protocol': True}, {'session_id': 'invalid'}, {'character_id': 'aemeath'},
                       {'targets': ['patrol_stop_1'] * 2}, {'actions': ['teleport']}, {'form_id': 'third'}, {'extra': 1}]:
            with self.assertRaises(ValueError):
                validate_context({**context(), **change}, 'hsin')

    def test_receipts_correlate_role_order_and_future_agent_context(self) -> None:
        ledger = SpatialCommandLedger()
        command = ledger.issue(context(), 'b' * 32, {'action': 'follow'}, now=100)
        receipt = {key: command[key] for key in ('command_id', 'control_session', 'control_epoch', 'character_id', 'form_id', 'turn_id')}
        receipt.update(status='accepted', reason='本地接受', phase='waiting', sequence=1, at=101)
        ledger.receive(receipt)
        with self.assertRaises(ValueError):
            ledger.receive(receipt)
        with self.assertRaises(ValueError):
            ledger.receive({**receipt, 'sequence': 2, 'character_id': 'aemeath'})
        ledger.receive({**receipt, 'status': 'executing', 'sequence': 2})
        ledger.receive({**receipt, 'status': 'completed', 'sequence': 3, 'reason': '实际到达'})
        with self.assertRaises(ValueError):
            ledger.receive({**receipt, 'status': 'executing', 'sequence': 4})
        self.assertEqual(ledger.summaries('hsin', 'first')[0]['status'], 'completed')
        self.assertEqual(ledger.summaries('aemeath', 'first'), [])
        self.assertEqual(ledger.summaries('hsin', 'second'), [])

    def test_capacity_never_evicts_unacknowledged_live_commands(self) -> None:
        ledger = SpatialCommandLedger()
        for index in range(64):
            ledger.issue(context(), f'{index:032x}', {'action': 'follow'}, now=100)
        with self.assertRaises(ValueError):
            ledger.issue(context(), 'f' * 32, {'action': 'follow'}, now=100)
        ledger.issue(context(), 'f' * 32, {'action': 'follow'}, now=121)
        self.assertEqual(len(ledger.commands), 64)
