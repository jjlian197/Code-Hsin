"""内置动作库构建器：命名、分类与命令转换；index 字段与 Swift 端解码契约一致。"""
import json
from pathlib import Path
import unittest

from tools.build_vision_motion_library import (motion_category, motion_name, pose_command)


class NamingTestCase(unittest.TestCase):
    def test_category_from_suffix(self):
        self.assertEqual(motion_category("Female_Standing_Mast_Loop0.fbx"), "loop")
        self.assertEqual(motion_category("Female_Crouching_Doggy_Climax.fbx"), "climax")
        self.assertEqual(motion_category("Female_Wall_Doggy_Pose1.fbx"), "pose")
        self.assertIsNone(motion_category("Female_Idle.fbx"))

    def test_name_strips_prefix_and_case(self):
        self.assertEqual(motion_name("Female_Standing_Mast_Loop0.fbx"), "standing_mast_loop0")
        self.assertEqual(motion_name("Female_Crouching_Doggy_Climax.fbx"), "crouching_doggy_climax")

    def test_pose_command_shape(self):
        packet = {"sourceSHA256": "abc", "jointNames": ["j1"],
                  "transforms": [[0, 0, 0, 0, 0, 0, 1]]}
        command = pose_command(packet, "demo_pose0")
        self.assertEqual(command["type"], "pose")
        self.assertEqual(command["name"], "demo_pose0")
        with self.assertRaises(ValueError):
            pose_command({"sourceSHA256": "abc", "jointNames": ["j1"],
                          "transforms": [[0, 0, 0, 0, 0, 0]]}, "bad")

    def test_index_matches_swift_decodable_contract(self):
        # MotionLibraryEntry 的字段名必须与 index.json 完全一致，缺失会导致头显端解码为空库。
        expected = {"name", "category", "frames", "durationSeconds", "loops", "label"}
        index_path = Path(".runtime/visionos-motion-library/index.json")
        if not index_path.is_file():
            self.skipTest("本机未生成动作库（.runtime/visionos-motion-library）")
        entries = json.loads(index_path.read_text(encoding="utf8"))
        self.assertTrue(entries)
        for entry in entries:
            self.assertEqual(set(entry), expected)
        files = {entry["name"] + ".json" for entry in entries}
        for name in files:
            self.assertTrue((index_path.parent / name).is_file(), name)
        command = json.loads((index_path.parent / f"{entries[0]['name']}.json").read_text(encoding="utf8"))
        self.assertIn(command["type"], ("clip", "pose"))
        self.assertIn("sourceSHA256", command)


if __name__ == "__main__":
    unittest.main()
