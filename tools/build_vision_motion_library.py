"""把私有 FBX 动作目录批量烘焙为 visionOS 内置动作库（协议命令 JSON）。

每个 FBX 经 bake_motion_frames.mjs 重定向到心试验 PMX 后，转换为接收端协议的
clip／pose 命令 JSON（与 Mac 发送内容一致、仅无 token）：应用内置后点播与
Mac 桥接发送走同一条指纹／骨架验证与渲染路径。分类按文件名后缀：
循环(_Loop)→loops=true；高潮(_Climax)→单次播放、末帧定格；姿势(_Pose)→单帧姿势。
产物携带指纹与完整骨架，只匹配当前 HsinFirst 资源；换试验 PMX 必须重烘。
私有源 FBX 与派生数据不入 Git。
"""
from __future__ import annotations

import argparse
import json
import math
import re
import shutil
import subprocess
import sys
from pathlib import Path

from src.core.motion_link import encode_clip_command, load_baked_motion

CATEGORY_MARKERS = (("loop", "_Loop"), ("climax", "_Climax"), ("pose", "_Pose"))
DEFAULT_STRIDE = {"loop": 2, "climax": 2, "pose": 1}
CATEGORY_LABELS = {"loop": "循环动作", "climax": "单次动作", "pose": "姿势"}


def motion_category(filename: str) -> str | None:
    stem = Path(filename).stem
    for category, marker in CATEGORY_MARKERS:
        if marker.lower() in stem.lower():
            return category
    return None


def motion_name(filename: str) -> str:
    stem = Path(filename).stem
    prefix = "Female_"
    if stem.startswith(prefix):
        stem = stem[len(prefix):]
    return re.sub(r"[^A-Za-z0-9]+", "_", stem).strip("_").lower()


def pose_command(packet: dict, name: str) -> dict:
    """单帧姿势命令：定格检查用，接收端按姿势路径完整验证。"""
    transforms = packet["transforms"]
    if any(len(values) != 7 for values in transforms):
        raise ValueError("姿势变换通道数不是 7")
    return {"type": "pose", "name": name, "sourceSHA256": packet["sourceSHA256"],
            "jointNames": packet["jointNames"], "transforms": transforms}


def collect_sources(source: Path) -> list[tuple[Path, str, str]]:
    """递归收集 FBX，返回 (路径, 分类, 动作名)；同名以先出现者为准。"""
    sources: list[tuple[Path, str, str]] = []
    seen: set[str] = set()
    for path in sorted(source.rglob("*.fbx")):
        category = motion_category(path.name)
        if category is None:
            continue
        name = motion_name(path.name)
        if name in seen:
            continue
        seen.add(name)
        sources.append((path, category, name))
    return sources


def bake(fbx: Path, model: Path, build_dir: Path, name: str, stride: int) -> None:
    root = Path(__file__).resolve().parents[1]
    subprocess.run(["node", "--loader", "./tools/node_three_loader.mjs",
                    "tools/bake_motion_frames.mjs", str(fbx), str(model), str(build_dir),
                    name, f"--stride={stride}"], cwd=root, check=True,
                   stdout=subprocess.DEVNULL)


def clip_command_for(fbx: Path, model: Path, build_dir: Path, name: str,
                     category: str, max_frames: int) -> tuple[dict, int]:
    """烘焙并转换为 clip 命令；超出帧数上限时按比例加大步长重烘一次。"""
    stride = DEFAULT_STRIDE[category]
    for _ in range(2):
        shutil.rmtree(build_dir, ignore_errors=True)
        bake(fbx, model, build_dir, name, stride)
        motion = load_baked_motion(build_dir)
        if len(motion["frameTimes"]) <= max_frames:
            break
        # 长片段按上限比例放大步长（降到约 15fps 仍可接受），重烘一次控制包体。
        stride = math.ceil(len(motion["frameTimes"]) / max_frames * stride)
    command = encode_clip_command(motion)
    command["loops"] = category == "loop"
    command["name"] = name
    return command, len(motion["frameTimes"])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True, help="FBX 根目录（递归）")
    parser.add_argument("--model", type=Path, required=True, help="当前资源对应的试验 PMX")
    parser.add_argument("--output", type=Path, required=True, help="动作库输出目录")
    parser.add_argument("--build-dir", type=Path, help="逐帧中间产物目录（默认 output-build）")
    parser.add_argument("--max-frames", type=int, default=240)
    options = parser.parse_args()
    source, model, output = options.source.resolve(), options.model.resolve(), options.output.resolve()
    build_root = (options.build_dir or output.parent / (output.name + "-build")).resolve()
    if model.resolve() == source or source in model.parents:
        raise SystemExit("模型与动作源目录不能互相包含")
    output.mkdir(parents=True, exist_ok=True)
    build_root.mkdir(parents=True, exist_ok=True)

    entries: list[dict] = []
    failures: dict[str, str] = {}
    for fbx, category, name in collect_sources(source):
        build_dir = build_root / name
        try:
            if category == "pose":
                shutil.rmtree(build_dir, ignore_errors=True)
                bake(fbx, model, build_dir, name, 1)
                packet = json.loads((build_dir / "frame_000.json").read_text(encoding="utf8"))
                command = pose_command(packet, name)
                frames = 1
            else:
                command, frames = clip_command_for(fbx, model, build_dir, name, category,
                                                   options.max_frames)
        except (subprocess.CalledProcessError, ValueError, OSError, KeyError) as exc:
            failures[name] = f"{type(exc).__name__}: {exc}"[:300]
            print(f"失败 {name}: {failures[name]}", file=sys.stderr)
            continue
        (output / f"{name}.json").write_text(json.dumps(command, ensure_ascii=False), encoding="utf8")
        duration = command.get("frameTimes", [0])[-1] if command["type"] == "clip" else 0.0
        entries.append({"name": name, "category": category, "frames": frames,
                        "durationSeconds": duration, "loops": command.get("loops", False),
                        "label": CATEGORY_LABELS[category]})
        print(f"完成 {name}: {category}, {frames} 帧")

    (output / "index.json").write_text(json.dumps(entries, ensure_ascii=False, indent=1), encoding="utf8")
    print(json.dumps({"imported": len(entries), "failed": failures,
                      "output": str(output)}, ensure_ascii=False, indent=1))
    if not entries:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
