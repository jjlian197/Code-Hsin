"""Run reviewed repository checks from the project root."""
import json
import subprocess
import sys
from pathlib import Path

here = Path(__file__).resolve().parent


def main():
    try:
        commands = json.loads((here / "checks.json").read_text(encoding="utf-8-sig"))
    except (ValueError, OSError) as error:
        print(error, file=sys.stderr)
        return 2
    if not isinstance(commands, list) or not commands or not all(
        isinstance(args, list) and args and all(
            isinstance(arg, str) and arg.strip() and "\0" not in arg for arg in args
        ) for args in commands
    ):
        print("请在 checks.json 配置非空命令参数数组。", file=sys.stderr)
        return 2
    for args in commands:
        print("执行", args, flush=True)
        try:
            result = subprocess.run(args, cwd=here.parent, timeout=900)
        except (OSError, subprocess.TimeoutExpired) as error:
            print(error, file=sys.stderr)
            return 1
        if result.returncode:
            print("命令退出码", result.returncode, file=sys.stderr)
            return 1
    print("成功执行命令数", len(commands))
    return 0


if __name__ == "__main__":
    sys.exit(main())
