"""visionOS 动作桥接的协议层与动作库读取（无 Qt 依赖）。

协议实现与命令行工具共享：按仓库约定共享逻辑住 src/core，
tools/send_vision_motion 与 tools/play_motion_frames 反向引用本模块。
接收端协议见 docs/VISIONOS_MOTION_DEBUG.md：明文 TCP、每连接一条 JSON 加换行、
单包上限 2 MiB、clip 记录为逐关节 20 字节 little-endian 定长记录。
"""
from __future__ import annotations

import base64
import ipaddress
import json
import socket
import struct
from pathlib import Path
from typing import Any

RECORD_STRUCT = struct.Struct('<3f4h')
QUATERNION_SCALE = 32767
MAXIMUM_PACKET_BYTES = 2 * 1024 * 1024
MOTION_RECEIVER_PORT = 18767
MAXIMUM_CLIP_FRAMES = 1024


def send_motion_command(host: str, port: int, pairing_code: str,
                        command: dict[str, Any]) -> dict[str, Any]:
    """发送一条动作命令并等待回执；仅允许局域网或回环地址（开发协议，明文）。"""
    addresses = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    if not addresses or any(not (ipaddress.ip_address(address[4][0]).is_private
                                 or ipaddress.ip_address(address[4][0]).is_loopback)
                            for address in addresses):
        raise ValueError('仅允许局域网设备地址')
    packet = dict(command, token=pairing_code)
    encoded = json.dumps(packet, allow_nan=False).encode() + b'\n'
    if len(encoded) > MAXIMUM_PACKET_BYTES:
        raise ValueError('命令超出 2 MiB 上限')
    with socket.create_connection((host, port), timeout=10) as connection:
        connection.sendall(encoded)
        with connection.makefile('rb') as stream:
            response_bytes = stream.readline(MAXIMUM_PACKET_BYTES + 1)
    if not response_bytes.endswith(b'\n') or len(response_bytes) > MAXIMUM_PACKET_BYTES:
        raise ValueError('回执不完整或超长')
    response: dict[str, Any] = json.loads(response_bytes)
    if not response.get('ok'):
        raise ValueError(response.get('error', '动作命令被拒绝'))
    return response


def load_baked_motion(frames_dir: Path) -> dict[str, Any]:
    """读取一个烘焙动作目录（manifest.json + frame_NNN.json），返回协议所需的完整数据。

    校验帧文件与 manifest 的采样时间一一对应，且各帧骨架与指纹一致；
    任何不一致都拒绝，避免把残缺序列发送到头显后被整段丢弃。
    """
    manifest = json.loads((frames_dir / 'manifest.json').read_text(encoding='utf-8'))
    sampled_times = manifest.get('sampledTimes') or []
    if len(sampled_times) < 2:
        raise ValueError(f'{frames_dir} 的采样帧不足')
    if len(sampled_times) > MAXIMUM_CLIP_FRAMES:
        raise ValueError(f'{frames_dir} 超出接收端 {MAXIMUM_CLIP_FRAMES} 帧上限')
    frames: list[dict[str, Any]] = []
    for time_seconds in sampled_times:
        frame_number = round(time_seconds * 60)
        frame_path = frames_dir / f'frame_{frame_number:03d}.json'
        packet = json.loads(frame_path.read_text(encoding='utf-8'))
        if packet.get('type') != 'pose':
            raise ValueError(f'{frame_path} 不是姿势包')
        frames.append(packet)
    joint_names = frames[0]['jointNames']
    source_sha256 = frames[0]['sourceSHA256']
    if any(packet['jointNames'] != joint_names or packet['sourceSHA256'] != source_sha256
           for packet in frames):
        raise ValueError(f'{frames_dir} 的帧骨架或指纹不一致')
    return {'name': str(manifest.get('poseName') or frames_dir.name),
            'jointNames': joint_names, 'sourceSHA256': source_sha256,
            'frameTimes': [float(value) for value in sampled_times],
            'transforms': [packet['transforms'] for packet in frames]}


def encode_clip_command(motion: dict[str, Any]) -> dict[str, Any]:
    """把已加载的动作量化打包为 clip 命令：位置 float32 + 四元数 int16 满量程。

    接收端按每关节 20 字节定长解码；量化模长偏差（~1e-5）远小于接收端 0.01 阈值。
    """
    transforms_per_frame = motion['transforms']
    if any(len(values) != 7 for frame in transforms_per_frame for values in frame):
        raise ValueError('变换通道数不是 7')
    payload = bytearray()
    for frame in transforms_per_frame:
        for values in frame:
            quaternion = values[3:]
            if any(not -1.0 <= component <= 1.0 for component in quaternion):
                raise ValueError('四元数分量超出量化范围')
            payload += RECORD_STRUCT.pack(*values[:3],
                                          *(round(component * QUATERNION_SCALE) for component in quaternion))
    command = {'type': 'clip', 'name': motion['name'], 'sourceSHA256': motion['sourceSHA256'],
               'jointNames': motion['jointNames'], 'frameTimes': motion['frameTimes'], 'loops': True,
               'framesBinary': base64.b64encode(payload).decode()}
    encoded_size = len(json.dumps(command).encode())
    if encoded_size > MAXIMUM_PACKET_BYTES - 64 * 1024:
        raise ValueError(f'clip 包 {encoded_size} 字节，逼近 2 MiB 上限，需减帧或降关节')
    return command


def baked_motion_summaries(library_root: Path) -> list[dict[str, Any]]:
    """扫描动作库根目录：每个含 manifest.json 的子目录是一项动作。

    只读 manifest 做摘要（不加载帧体），供菜单与对话框列表使用。
    """
    summaries: list[dict[str, Any]] = []
    if not library_root.is_dir():
        return summaries
    for directory in sorted(library_root.iterdir()):
        manifest_path = directory / 'manifest.json'
        if not directory.is_dir() or not manifest_path.is_file():
            continue
        try:
            manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
        except (OSError, json.JSONDecodeError):
            continue
        times = manifest.get('sampledTimes') or []
        summaries.append({'name': str(manifest.get('poseName') or directory.name),
                          'directory': directory, 'frames': len(times),
                          'durationSeconds': times[-1] if times else 0.0})
    return summaries
