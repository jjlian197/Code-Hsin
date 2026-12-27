"""动作桥接：clip 编码、动作库读取校验与后台发送（本地回环服务器，不连真实设备）。"""
from copy import deepcopy
import base64
import json
import socket
import struct
import tempfile
import threading
import time
import unittest

os_offscreen = True
import os
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
from PyQt6.QtWidgets import QApplication

from src.core.app_config import DEFAULT_CONFIG
from src.core.motion_link import (RECORD_STRUCT, QUATERNION_SCALE, baked_motion_summaries,
                                  encode_clip_command, load_baked_motion, send_motion_command)
from src.core.motion_bridge import MotionBridgeManager


def write_motion(directory, *, flip=False):
    """写一个最小可用的烘焙动作目录；flip 让末帧骨架与首帧不一致以构造坏数据。"""
    joints = ["j1", "j1/j2"]
    transforms = [[0.1, 0.2, 0.3, 0.0, 0.0, 0.0, 1.0], [0.0, 0.05, 0.0, 0.0, 0.7071, 0.0, 0.7071]]
    times = [0, 0.03333]
    directory.mkdir(parents=True, exist_ok=True)
    for index, time_seconds in enumerate(times):
        number = round(time_seconds * 60)
        packet = {"type": "pose", "name": f"demo_{number:03d}", "sourceSHA256": "abc123",
                  "jointNames": list(reversed(joints)) if flip and index else joints,
                  "transforms": transforms}
        (directory / f"frame_{number:03d}.json").write_text(json.dumps(packet), encoding="utf8")
    (directory / "manifest.json").write_text(json.dumps({"poseName": "demo", "sampledTimes": times}),
                                             encoding="utf8")


class MotionLinkTestCase(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = __import__("pathlib").Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def test_encode_clip_layout(self):
        motion = {"name": "demo", "sourceSHA256": "abc123", "jointNames": ["j1", "j1/j2"],
                  "frameTimes": [0.0, 0.1],
                  "transforms": [[[0.1, 0.2, 0.3, 0.0, 0.0, 0.0, 1.0], [0.0, 0.0, 0.0, 0.0, 0.0, 0.7071, 0.7071]],
                                 [[0.4, 0.5, 0.6, 0.0, 0.0, 0.0, 1.0], [0.0, 0.0, 0.0, 0.0, 0.0, 0.7071, 0.7071]]]}
        command = encode_clip_command(motion)
        self.assertEqual(command["type"], "clip")
        self.assertTrue(command["loops"])
        payload = base64.b64decode(command["framesBinary"])
        # 每帧 2 关节 × 20 字节定长记录，顺序为帧优先、关节次之。
        self.assertEqual(len(payload), 2 * 2 * RECORD_STRUCT.size)
        position = struct.unpack_from("<3f", payload, 0)
        # float32 存在尾数舍入，逐分量比较。
        for actual, expected in zip(position, (0.1, 0.2, 0.3)):
            self.assertAlmostEqual(actual, expected, places=6)
        quaternion = struct.unpack_from("<4h", payload, 12)
        self.assertEqual(list(quaternion), [0, 0, 0, QUATERNION_SCALE])
        second_joint = struct.unpack_from("<3f", payload, RECORD_STRUCT.size)
        self.assertEqual([round(value, 6) for value in second_joint], [0.0, 0.0, 0.0])

    def test_encode_rejects_out_of_range_quaternion(self):
        motion = {"name": "demo", "sourceSHA256": "abc123", "jointNames": ["j1"],
                  "frameTimes": [0.0], "transforms": [[[0.0, 0.0, 0.0, 1.5, 0.0, 0.0, 0.0]]]}
        with self.assertRaises(ValueError):
            encode_clip_command(motion)

    def test_load_baked_motion_roundtrip(self):
        directory = self.root / "demo"
        write_motion(directory)
        motion = load_baked_motion(directory)
        self.assertEqual(motion["name"], "demo")
        self.assertEqual(motion["frameTimes"], [0, 0.03333])
        self.assertEqual(len(motion["transforms"]), 2)

    def test_load_rejects_inconsistent_skeleton(self):
        directory = self.root / "demo"
        write_motion(directory, flip=True)
        with self.assertRaises(ValueError):
            load_baked_motion(directory)

    def test_summaries_skip_incomplete_directories(self):
        write_motion(self.root / "demo")
        (self.root / "empty").mkdir()
        (self.root / "broken").mkdir()
        (self.root / "broken" / "manifest.json").write_text("not json", encoding="utf8")
        summaries = baked_motion_summaries(self.root)
        self.assertEqual([item["name"] for item in summaries], ["demo"])
        self.assertEqual(summaries[0]["frames"], 2)

    def test_send_rejects_public_address(self):
        # 明文开发协议只允许局域网；数字 IP 字面量不触发真实 DNS。
        with self.assertRaises(ValueError):
            send_motion_command("8.8.8.8", 18767, "code", {"type": "status"})


class EchoServer:
    """单连接回执服务器：校验带 token，回复 ok；模拟头显接收端的回执语义。"""

    def __init__(self):
        self.socket = socket.create_server(("127.0.0.1", 0))
        self.port = self.socket.getsockname()[1]
        self.received = None
        self.thread = threading.Thread(target=self._serve, daemon=True)
        self.thread.start()

    def _serve(self):
        connection, _ = self.socket.accept()
        with connection, connection.makefile("rb") as stream:
            self.received = json.loads(stream.readline())
            connection.sendall(json.dumps({"ok": True, "joints": 2, "frames": 2}).encode() + b"\n")

    def close(self):
        self.socket.close()


class ManagerTestCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = __import__("pathlib").Path(self.temp.name)
        write_motion(self.root / "library" / "demo")
        self.config = deepcopy(DEFAULT_CONFIG)
        # 库与状态都指到临时目录，隔离本机 .runtime。
        self.config["motion_bridge"]["library"] = str(self.root / "library")
        self.config["runtime"]["directory"] = str(self.root / "runtime")

    def tearDown(self):
        self.temp.cleanup()

    def _wait_for(self, predicate, timeout=3.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.app.processEvents()
            if predicate():
                return True
            time.sleep(0.01)
        return False

    def test_send_clip_success_records_host(self):
        server = EchoServer()
        # 管理器从配置读取端口，测试需要把配置指向回执服务器的临时端口。
        self.config["motion_bridge"]["port"] = server.port
        manager = MotionBridgeManager(self.config)
        results, failures = [], []
        manager.sent.connect(lambda name, receipt: results.append((name, receipt)))
        manager.failed.connect(failures.append)
        manager.send_clip("demo", "127.0.0.1", "pairing-code")
        self.assertTrue(self._wait_for(lambda: bool(results) or bool(failures)))
        server.thread.join(2)
        self.assertEqual(failures, [])
        self.assertEqual(results[0][0], "demo")
        self.assertEqual(results[0][1]["joints"], 2)
        self.assertEqual(server.received["token"], "pairing-code")
        self.assertEqual(server.received["type"], "clip")
        # 成功发送后主机地址写入状态文件，供下次回填。
        state = json.loads((self.root / "runtime" / "motion-bridge.json").read_text())
        self.assertEqual(state["host"], "127.0.0.1")
        manager.close()

    def test_send_validates_inputs(self):
        manager = MotionBridgeManager(self.config)
        with self.assertRaises(ValueError):
            manager.send_clip("missing", "127.0.0.1", "code")
        with self.assertRaises(ValueError):
            manager.send_clip("demo", "  ", "code")
        with self.assertRaises(ValueError):
            manager.send_clip("demo", "127.0.0.1", "")
        manager.close()

    def test_host_restored_from_state(self):
        runtime = self.root / "runtime"
        runtime.mkdir()
        (runtime / "motion-bridge.json").write_text(json.dumps({"host": "192.168.50.248"}))
        manager = MotionBridgeManager(self.config)
        self.assertEqual(manager.host, "192.168.50.248")
        manager.close()


if __name__ == "__main__":
    unittest.main()
