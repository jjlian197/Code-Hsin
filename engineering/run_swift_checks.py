"""Compile and run offline pure-state visionOS Swift checks in an isolated temp directory."""
import platform
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

SWIFT_SUITES = [
    (
        "SpatialPanelChecks",
        [
            "visionos/HsinVision/App/ModelPlacement.swift",
            "visionos/HsinVision/App/SpatialCompanionBehavior.swift",
            "visionos/HsinVision/App/SpatialPanelLayout.swift",
            "tests/visionos/SpatialPanelChecks.swift",
        ],
    ),
    (
        "SpatialIntentChecks",
        [
            "visionos/HsinVision/App/SpatialIntent.swift",
            "tests/visionos/SpatialIntentChecks.swift",
        ],
    ),
    (
        "SpatialGaitChecks",
        [
            "visionos/HsinVision/App/SpatialGaitState.swift",
            "tests/visionos/SpatialGaitChecks.swift",
        ],
    ),
    (
        "SpatialFrameTimingChecks",
        [
            "visionos/HsinVision/App/SpatialFrameTiming.swift",
            "tests/visionos/SpatialFrameTimingChecks.swift",
        ],
    ),
    (
        "PostureChecks",
        [
            "visionos/HsinVision/App/PostureState.swift",
            "tests/visionos/PostureChecks.swift",
        ],
    ),
    (
        "SpeechActivityChecks",
        [
            "visionos/HsinVision/App/SpeechActivity.swift",
            "tests/visionos/SpeechActivityChecks.swift",
        ],
    ),
    (
        "TouchSpeechChecks",
        [
            "visionos/HsinVision/App/TouchSpeech.swift",
            "tests/visionos/TouchSpeechChecks.swift",
        ],
    ),
    (
        "UnifiedGatewayChecks",
        [
            "visionos/HsinVision/App/UnifiedGatewayClient.swift",
            "tests/visionos/UnifiedGatewayChecks.swift",
        ],
    ),
]


def main() -> int:
    if platform.system() != "Darwin" or not shutil.which("xcrun"):
        print("跳过 visionOS Swift 检查：当前环境非 macOS 或未安装 Xcode 命令行工具。")
        return 0

    with tempfile.TemporaryDirectory(prefix="hsin-swift-checks-") as tmp:
        tmp_path = Path(tmp)
        modcache = tmp_path / "modcache"
        modcache.mkdir()
        for name, rel_sources in SWIFT_SUITES:
            sources = [str(ROOT / s) for s in rel_sources]
            binary = tmp_path / name
            compile_cmd = [
                "xcrun",
                "swiftc",
                "-module-cache-path",
                str(modcache),
                *sources,
                "-o",
                str(binary),
            ]
            compiled = subprocess.run(compile_cmd, capture_output=True, text=True, timeout=180)
            if compiled.returncode != 0:
                print(f"FAIL(compile) {name}:\n{compiled.stderr}", file=sys.stderr)
                return 1
            ran = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
            if ran.returncode != 0:
                print(f"FAIL(run) {name}:\n{ran.stdout}\n{ran.stderr}", file=sys.stderr)
                return 1
            summary = (ran.stdout or "OK").strip().splitlines()[-1]
            print(f"PASS {name}: {summary}")

    print(f"visionOS Swift 纯状态检查全部通过 ({len(SWIFT_SUITES)}/{len(SWIFT_SUITES)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
