"""动作桥接对话框：从动作库选择动作发送到 visionOS 头显。"""
from __future__ import annotations

from PyQt6.QtWidgets import (QDialog, QDialogButtonBox, QFormLayout, QHBoxLayout, QLabel,
                             QLineEdit, QListWidget, QListWidgetItem, QMessageBox,
                             QPushButton, QVBoxLayout)


class MotionBridgeDialog(QDialog):
    def __init__(self, owner):
        super().__init__(owner)
        self.owner = owner
        self.bridge = owner.motion_bridge
        self.setWindowTitle("动作桥接")
        self.resize(460, 420)
        layout = QVBoxLayout(self)

        self.motion_list = QListWidget(self)
        layout.addWidget(QLabel("动作库（.runtime/motion-library）：", self))
        layout.addWidget(self.motion_list)

        rescan_row = QHBoxLayout()
        rescan_button = QPushButton("重新扫描", self)
        rescan_button.clicked.connect(self.refresh_motions)
        rescan_row.addWidget(rescan_button)
        rescan_row.addStretch(1)
        layout.addLayout(rescan_row)

        form = QFormLayout()
        self.host_field = QLineEdit(self.bridge.host, self)
        self.host_field.setPlaceholderText("头显局域网 IP，例如 192.168.50.248")
        self.token_field = QLineEdit(self)
        self.token_field.setPlaceholderText("头显上显示的临时配对码")
        form.addRow("头显地址", self.host_field)
        form.addRow("配对码", self.token_field)
        layout.addLayout(form)

        layout.addWidget(QLabel("头显需先在 设置 → 动作调试 开启「接收 Mac 动作」；"
                                "配对码每次开启都会更换，发送成功后 Mac 可断开。", self))

        buttons = QDialogButtonBox(QDialogButtonBox.StandardButton.Close)
        buttons.rejected.connect(self.reject)
        self.send_button = QPushButton("发送到头显", self)
        self.send_button.setDefault(True)
        buttons.addButton(self.send_button, QDialogButtonBox.ButtonRole.ActionRole)
        layout.addWidget(buttons)

        self.status_label = QLabel("", self)
        self.status_label.setWordWrap(True)
        layout.addWidget(self.status_label)

        self.send_button.clicked.connect(self.send)
        self.bridge.sent.connect(self._on_sent)
        self.bridge.failed.connect(self._on_failed)
        self.refresh_motions()

    def refresh_motions(self):
        self.motion_list.clear()
        for motion in self.bridge.motions():
            seconds = motion["durationSeconds"]
            item = QListWidgetItem(f"{motion['name']}（{motion['frames']} 帧 / {seconds:.2f} 秒）")
            item.setData(QListWidgetItem.ItemType.UserType, motion["name"])
            self.motion_list.addItem(item)
        if self.motion_list.count():
            self.motion_list.setCurrentRow(0)

    def send(self):
        item = self.motion_list.currentItem()
        if not item:
            QMessageBox.information(self, "动作桥接", "请先选择要发送的动作")
            return
        try:
            self.bridge.send_clip(item.data(QListWidgetItem.ItemType.UserType),
                                  self.host_field.text(), self.token_field.text())
        except (RuntimeError, ValueError) as exc:
            QMessageBox.warning(self, "动作桥接", str(exc))
            return
        self.send_button.setEnabled(False)
        self.status_label.setText("发送中…")

    def _on_sent(self, motion_name, receipt):
        self.send_button.setEnabled(True)
        joints = receipt.get("joints", receipt.get("boneCount", "?"))
        frames = receipt.get("frames", receipt.get("frameCount", "?"))
        self.status_label.setText(f"已发送 {motion_name}：{frames} 帧 / {joints} 关节，"
                                  "头显本地循环播放中")

    def _on_failed(self, error):
        self.send_button.setEnabled(True)
        self.status_label.setText(f"发送失败：{error[:300]}")
