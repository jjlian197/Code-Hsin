from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from src.core.openclaw_credentials import openclaw_config_path, resolve_openclaw_token


class OpenClawCredentialTests(unittest.TestCase):
    def test_plain_token_and_inherited_paths(self) -> None:
        self.assertEqual(resolve_openclaw_token('synthetic-token', 'ws://127.0.0.1:18791/ws', Path('/unused')), 'synthetic-token')
        with patch.dict(os.environ, {'OPENCLAW_STATE_DIR': '/custom/state', 'OPENCLAW_CONFIG_PATH': '/custom/settings.json'}):
            self.assertEqual(openclaw_config_path(), Path('/custom/settings.json'))
        with patch.dict(os.environ, {'OPENCLAW_STATE_DIR': '/custom/state'}, clear=True):
            self.assertEqual(openclaw_config_path(), Path('/custom/state/openclaw.json'))

    def test_store_resolution_stays_local_and_config_is_unchanged(self) -> None:
        reference = dict(source='store', provider='default', id='synthetic-gateway-token')
        with tempfile.TemporaryDirectory() as temporary:
            config = Path(temporary) / 'openclaw.json'
            original = json.dumps(dict(gateway=dict(port=18791)))
            config.write_text(original)
            response = subprocess.CompletedProcess([], 0, json.dumps(dict(token='synthetic-resolved-token')), '')
            with patch('src.core.openclaw_credentials.shutil.which', return_value='/installed/openclaw/openclaw.mjs'), patch('src.core.openclaw_credentials.subprocess.run', return_value=response) as runner:
                self.assertEqual(resolve_openclaw_token(reference, 'ws://127.0.0.1:18791/ws', config), 'synthetic-resolved-token')
                self.assertEqual(json.loads(runner.call_args.kwargs['input']), reference)
                runner.reset_mock()
                for address in ['ws://example.com:18791/ws', 'ws://127.0.0.1:18792/ws', 'ws://user@127.0.0.1:18791/ws']:
                    with self.assertRaises(ValueError):
                        resolve_openclaw_token(reference, address, config)
                runner.assert_not_called()
            self.assertEqual(config.read_text(), original)

    def test_resolver_output_never_appears_in_failure(self) -> None:
        reference = dict(source='store', provider='default', id='synthetic-gateway-token')
        with tempfile.TemporaryDirectory() as temporary:
            config = Path(temporary) / 'openclaw.json'
            config.write_text(json.dumps(dict(gateway=dict(port=18791))))
            response = subprocess.CompletedProcess([], 1, 'synthetic-private-output', 'synthetic-private-error')
            with patch('src.core.openclaw_credentials.shutil.which', return_value='/installed/openclaw/openclaw.mjs'), patch('src.core.openclaw_credentials.subprocess.run', return_value=response):
                with self.assertRaises(ValueError) as caught:
                    resolve_openclaw_token(reference, 'ws://127.0.0.1:18791/ws', config)
            self.assertNotIn('synthetic-private', str(caught.exception))


if __name__ == '__main__':
    unittest.main()
