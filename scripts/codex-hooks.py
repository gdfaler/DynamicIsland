#!/usr/bin/env python3
"""Install or remove the optional local Codex relay. Never change hook trust."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

events = ("UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "Interrupt")
home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").expanduser().resolve()
config = home / "hooks.json"
folder = home / "dynamicisland"
relay = folder / "relay"
command = shlex.quote(str(relay))
entry = {"hooks": [{"type": "command", "command": command, "timeout": 3}]}


def main(action):
    if config.is_symlink() or folder.is_symlink():
        sys.exit("Refusing to replace a symlink.")
    original = config.read_bytes() if config.exists() else None
    data = json.loads(original) if original is not None else {}
    hooks = data.setdefault("hooks", {})
    for name in events:
        groups = hooks.get(name, [])
        if not isinstance(groups, list):
            sys.exit("Unexpected hooks.json format")
        if action == "install":
            if entry not in groups:
                hooks[name] = groups + [entry]
        elif entry in groups:
            groups = [group for group in groups if group != entry]
            if groups:
                hooks[name] = groups
            else:
                del hooks[name]

    if action == "install":
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        source = Path(__file__).resolve().parents[1] / "Sources/CodexEvent.swift"
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            binary = Path(tmp) / "relay"
            subprocess.run(["/usr/bin/swiftc", "-O", "-parse-as-library", "-D", "CODEX_HOOK",
                            str(source), "-o", str(binary)], check=True)
            binary.chmod(0o700)
            binary.replace(relay)

    if data != (json.loads(original) if original is not None else {"hooks": {}}):
        with tempfile.TemporaryDirectory(dir=home) as tmp:
            updated = Path(tmp) / "hooks.json"
            updated.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
            updated.chmod(0o600)
            if (config.read_bytes() if config.exists() else None) != original:
                sys.exit("hooks.json changed during installation. Please retry.")
            if original is not None:
                with tempfile.NamedTemporaryFile(prefix="hooks.json.backup-", dir=home, delete=False) as backup:
                    backup.write(original)
                    print("Backup:", backup.name)
            updated.replace(config)
    if action == "remove" and command not in json.dumps(data, ensure_ascii=False):
        relay.unlink(missing_ok=True)
    print("Installed. Review the five new hooks in Codex." if action == "install" else "Removed DynamicIsland hooks.")


if __name__ == "__main__":
    if sys.argv[1:] not in (["install"], ["remove"]):
        sys.exit("Usage: scripts/codex-hooks.py install|remove")
    main(sys.argv[1])
