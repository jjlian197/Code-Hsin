"""visionOS 动作桥接管理器：动作库扫描与后台发送。

协议与编码住在 motion_link（无 Qt）；本管理器只负责 Qt 侧编排：
后台线程发送（发送耗时可达数秒，不能阻塞主线程）、信号回报结果、
把上次成功的主机地址记在 .runtime 状态文件（配对码是临时凭据，不落盘不入配置）。
"""
from __future__ import annotations

import json
import threading
from typing import Any

from PyQt6.QtCore import QObject, pyqtSignal

from src.core.app_config import project_path
from src.core.motion_link import (baked_motion_summaries, encode_clip_command,
                                  load_baked_motion, send_motion_command)


class MotionBridgeManager(QObject):
    changed = pyqtSignal()
    sent = pyqtSignal(str, dict)
    failed = pyqtSignal(str)

    def __init__(self, config, parent=None):
        super().__init__(parent)
        bridge = config["motion_bridge"]
        self.config = config
        self.port = int(bridge["port"])
        self.library_root = project_path(bridge["library"])
        self.state_path = project_path(config["runtime"]["directory"]) / "motion-bridge.json"
        self.host = ""
        self._worker: threading.Thread | None = None
        # 发送序号：close() 或新发送使旧线程的迟到信号失效，避免结束后仍弹提示。
        self._generation = 0
        self._load_state()

    @property
    def busy(self) -> bool:
        return self._worker is not None and self._worker.is_alive()

    def motions(self) -> list[dict[str, Any]]:
        return baked_motion_summaries(self.library_root)

    def send_clip(self, motion_name: str, host: str, pairing_code: str) -> None:
        """把动作库中的一个烘焙动作整段上传；发送在后台线程，结果经信号回报。"""
        if self.busy:
            raise RuntimeError("已有动作正在发送")
        summary = next((item for item in self.motions() if item["name"] == motion_name), None)
        if not summary:
            raise ValueError(f"动作库中没有 {motion_name}")
        host = host.strip()
        if not host:
            raise ValueError("缺少头显局域网地址")
        if not pairing_code.strip():
            raise ValueError("缺少配对码")
        self._generation += 1
        generation = self._generation
        self._worker = threading.Thread(target=self._send, daemon=True,
                                        name=f"motion-bridge-{motion_name}",
                                        args=(generation, summary, host, pairing_code.strip()))
        self._worker.start()

    def _send(self, generation: int, summary: dict[str, Any], host: str, pairing_code: str) -> None:
        try:
            motion = load_baked_motion(summary["directory"])
            receipt = send_motion_command(host, self.port, pairing_code,
                                          encode_clip_command(motion))
        except (OSError, ValueError) as exc:
            if generation == self._generation:
                self.failed.emit(str(exc))
            return
        if generation != self._generation:
            return
        self.host = host
        self._save_state()
        self.sent.emit(summary["name"], receipt)

    def _load_state(self) -> None:
        try:
            state = json.loads(self.state_path.read_text(encoding="utf8"))
            self.host = str(state.get("host", ""))
        except (OSError, ValueError):
            self.host = ""

    def _save_state(self) -> None:
        # 与 TTSManager 相同的原子写法：写临时文件后替换，避免中断留下半个 JSON。
        try:
            self.state_path.parent.mkdir(parents=True, exist_ok=True)
            temp = self.state_path.with_suffix(".tmp")
            temp.write_text(json.dumps({"host": self.host}, ensure_ascii=False), encoding="utf8")
            temp.replace(self.state_path)
        except OSError:
            pass  # 状态文件只是方便回填地址，写失败不影响发送结果

    def close(self) -> None:
        # 发送线程是短生命周期的 daemon；递增序号让迟到结果不再回报。
        self._generation += 1
