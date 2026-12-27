from __future__ import annotations

import base64
import json
from pathlib import Path
import tempfile
import unittest

from pxr import Gf, Usd, UsdGeom, UsdSkel

from src.core.motion_link import RECORD_STRUCT
from tools.measure_spatial_envelope import measure
from tools.prepare_spatial_capability import CLIPS, prepare


class SpatialEnvelopeTests(unittest.TestCase):
    def prepare_fixture(self, directory: Path) -> Path:
        model = directory / 'model.usda'
        stage = Usd.Stage.CreateNew(str(model))
        UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
        UsdGeom.SetStageMetersPerUnit(stage, 1)
        UsdSkel.Root.Define(stage, '/Actor')
        skeleton = UsdSkel.Skeleton.Define(stage, '/Actor/Skeleton')
        joints = ['Root', 'Root/Child']
        rest = [Gf.Matrix4d(1), Gf.Matrix4d(1).SetTranslate(Gf.Vec3d(0, 1, 0))]
        skeleton.CreateJointsAttr(joints)
        skeleton.CreateRestTransformsAttr(rest)
        skeleton.CreateBindTransformsAttr(rest)
        mesh = UsdGeom.Mesh.Define(stage, '/Actor/Mesh')
        mesh.CreatePointsAttr([Gf.Vec3f(0.1, 1, 0)])
        binding = UsdSkel.BindingAPI.Apply(mesh.GetPrim())
        binding.CreateSkeletonRel().SetTargets([skeleton.GetPath()])
        binding.CreateGeomBindTransformAttr(Gf.Matrix4d(1))
        binding.CreateJointIndicesPrimvar(False, 1).Set([1])
        binding.CreateJointWeightsPrimvar(False, 1).Set([1.0])
        stage.GetRootLayer().Save()
        physics = dict(sourceSHA256='a' * 64, floor=0,
                       joints=[dict(name=name) for name in joints],
                       colliders=[dict(a=1, b=1, radius=0.1)])
        (directory / 'physics.json').write_text(json.dumps(physics))
        channels = [(0, 0, 0, 0, 0, 0, 32767), (0, 1, 0, 0, 0, 0, 32767),
                    (0, 0, 0, 0, 0, 0, 32767), (0, 1, 0.4, 0, 0, 0, 32767)]
        binary = base64.b64encode(b''.join(RECORD_STRUCT.pack(*channel) for channel in channels)).decode()
        for phase in CLIPS:
            (directory / ('locomotion_' + phase + '.json')).write_text(json.dumps(dict(
                name='locomotion_' + phase, contactJointNames=joints,
                sourceSHA256='a' * 64, jointNames=joints, frameTimes=[0, 1], framesBinary=binary)))
        return model

    def test_skin_bind_pose_and_capsule_bounds_are_measured_separately(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            model = self.prepare_fixture(directory)
            original = model.read_bytes()
            receipt = measure(model, directory)
            self.assertAlmostEqual(receipt['radiusMeters'], (0.1 ** 2 + 0.4 ** 2) ** 0.5, places=6)
            self.assertAlmostEqual(receipt['bodyColliderRadiusMeters'], 0.5, places=6)
            self.assertAlmostEqual(receipt['heightAboveSupportMeters'], 1, places=6)
            self.assertAlmostEqual(receipt['bodyColliderHeightMeters'], 1.1, places=6)
            self.assertEqual(len(receipt['clips']), 5)
            self.assertEqual(model.read_bytes(), original)
            self.assertFalse(receipt['renderedAcceptance'])

    def test_cross_model_joint_order_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            model = self.prepare_fixture(directory)
            physics_path = directory / 'physics.json'
            physics = json.loads(physics_path.read_text())
            physics['joints'].reverse()
            physics_path.write_text(json.dumps(physics))
            with self.assertRaisesRegex(ValueError, 'joint order'):
                measure(model, directory)

    def test_measurement_drives_capability_and_stale_gait_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            model = self.prepare_fixture(directory)
            measurement_path = directory / 'measurement.json'
            measurement_path.write_text(json.dumps(measure(model, directory)))
            capability = prepare(directory, 'hsin', 'first', measurement_path=measurement_path, model_path=model)
            # Float32 mesh records can sit just above a centimeter boundary;
            # outward rounding may add a centimeter but must never undercut margins.
            self.assertGreaterEqual(capability['bodyRadius'], 0.63)
            self.assertLessEqual(capability['bodyRadius'], 0.64)
            self.assertGreaterEqual(capability['clearanceHeight'], 2.3)
            clip_path = directory / 'locomotion_walk.json'
            clip_path.write_text(clip_path.read_text() + '\n')
            with self.assertRaisesRegex(ValueError, 'stale'):
                prepare(directory, 'hsin', 'first', measurement_path=measurement_path, model_path=model)


if __name__ == '__main__':
    unittest.main()
