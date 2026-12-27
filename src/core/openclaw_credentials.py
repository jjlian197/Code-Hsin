"""Resolve local OpenClaw credential references without rewriting user configuration."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
from urllib.parse import urlsplit


def openclaw_config_path() -> Path:
    configured = os.environ.get('OPENCLAW_CONFIG_PATH')
    if configured:
        return Path(configured).expanduser()
    state = Path(os.environ.get('OPENCLAW_STATE_DIR', str(Path.home() / '.openclaw'))).expanduser()
    return state / 'openclaw.json'


def resolve_openclaw_token(value: object, gateway_url: str, config_path: Path) -> str:
    if isinstance(value, str):
        return value
    if not isinstance(value, dict) or set(value) != {'source', 'provider', 'id'} or value.get('source') != 'store':
        raise ValueError('OpenClaw 凭据引用格式不支持，请检查连接设置')
    # A local store must never become a source of credentials for another endpoint.
    endpoint = urlsplit(gateway_url)
    configuration = json.loads(config_path.read_text())
    port = configuration.get('gateway', {}).get('port', 18789)
    if endpoint.scheme not in ('ws', 'wss') or endpoint.hostname not in ('127.0.0.1', 'localhost', '::1') or endpoint.port != port or endpoint.username or endpoint.password:
        raise ValueError('OpenClaw 本机凭据引用只能连接对应的本机网关')
    executable = shutil.which('openclaw')
    if executable is None:
        raise ValueError('找不到 OpenClaw 凭据解析工具')
    package_root = Path(executable).resolve().parent
    adapter = Path(__file__).resolve().parents[2] / 'tools/resolve_openclaw_secret.mjs'
    try:
        resolved = subprocess.run(['node', str(adapter), str(package_root), str(config_path)],
                                  input=json.dumps(value), capture_output=True, text=True, timeout=15)
        # Never include stdout, stderr or a subprocess exception in user-visible errors.
        if resolved.returncode:
            raise ValueError('OpenClaw 本机凭据引用解析失败')
        token = json.loads(resolved.stdout).get('token')
    except (OSError, subprocess.TimeoutExpired, ValueError, AttributeError):
        raise ValueError('OpenClaw 本机凭据引用解析失败') from None
    if not isinstance(token, str) or not token.strip() or any(character in token for character in '\r\n\x00'):
        raise ValueError('OpenClaw 本机凭据引用解析失败')
    return token
