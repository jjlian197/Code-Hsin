from __future__ import annotations

import json
from pathlib import Path
import tempfile
import unittest

from tools.prepare_spatial_capability import CLIPS, prepare


class SpatialCapabilityTests(unittest.TestCase):
    def test_incomplete_or_cross_model_gait_never_creates_capability(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            (directory / 'physics.json').write_text(json.dumps(dict(
                sourceSHA256='a' * 64, floor=0, joints=[dict(name='left'), dict(name='right')])))
            for phase in CLIPS:
                command = dict(sourceSHA256='a' * 64, name='locomotion_' + phase,
                               jointNames=['left', 'right'], contactJointNames=['left', 'right'])
                (directory / ('locomotion_' + phase + '.json')).write_text(json.dumps(command))
            target = directory / 'spatial_capability.json'
            wrong = directory / 'locomotion_turn_right.json'
            command['sourceSHA256'] = 'b' * 64
            wrong.write_text(json.dumps(command))
            with self.assertRaises(ValueError):
                prepare(directory, 'hsin', 'second')
            self.assertFalse(target.exists())
            wrong.unlink()
            with self.assertRaises(FileNotFoundError):
                prepare(directory, 'hsin', 'second')
            self.assertFalse(target.exists())

    def test_unsupported_role_form_refused_before_writing(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            with self.assertRaises(ValueError):
                prepare(directory, 'aemeath', 'second')
            self.assertEqual(list(directory.iterdir()), [])


if __name__ == '__main__':
    unittest.main()
