"""Run offline, side-effect-free Python unit tests using the project's venv when available."""
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

OFFLINE_TESTS = [
    "tests/test_spatial_intent.py",
    "tests/test_spatial_capability.py",
    "tests/test_spatial_envelope.py",
    "tests/test_spatial_face_mesh.py",
    "tests/test_motion_library.py",
    "tests/test_openclaw_credentials.py",
    "tests/test_settings.py",
    "tests/test_macos.py",
    "tests/test_model_digest.py",
    "tests/test_mood.py",
    "tests/test_pomodoro.py",
    "tests/test_speech_stream.py",
    "tests/test_stt.py",
    "tests/test_audio_pcm.py",
    "tests/test_voice_player.py",
    "tests/test_reply_bubble.py",
    "tests/test_cmu_motion.py",
    "tests/test_qwen_integration.py",
]


def resolve_python() -> str:
    candidates = [
        ROOT / ".venv" / "bin" / "python",
        ROOT / ".venv" / "Scripts" / "python.exe",
    ]
    for path in candidates:
        if path.exists():
            return str(path)
    return sys.executable


def main() -> int:
    python_exe = resolve_python()
    cmd = [python_exe, "-m", "unittest", *OFFLINE_TESTS]
    print("Python 解释器:", python_exe, flush=True)
    result = subprocess.run(cmd, cwd=ROOT)
    return result.returncode


if __name__ == "__main__":
    sys.exit(main())
