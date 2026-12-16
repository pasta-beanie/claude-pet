#!/bin/sh
# Adds pet_hook.py to Claude Code's hooks in ~/.claude/settings.json (a backup is kept next to it).
#   ./install.sh           add the hooks (safe to run again)
#   ./install.sh --remove  take them out
set -e
HOOK="$(cd "$(dirname "$0")" && pwd)/pet_hook.py"
PY="$(command -v python3)"   # the hook needs only the standard library
[ -n "$PY" ] || { echo "python3 not found" >&2; exit 1; }
SETTINGS="$HOME/.claude/settings.json"
mkdir -p "$HOME/.claude"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
cp "$SETTINGS" "$SETTINGS.pet-backup"
"$PY" - "$SETTINGS" "$HOOK" "$PY" "${1:-}" <<'EOF'
import json, sys
path, hook, py, mode = sys.argv[1:5]
events = ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "Notification", "Stop", "SubagentStart", "SubagentStop"]
command = f"[ ! -f '{hook}' ] || '{py}' -I -S '{hook}'"
with open(path) as f:
    settings = json.load(f)
hooks = settings.setdefault("hooks", {})
for event in events:
    groups = [g for g in hooks.get(event, []) if not any("pet_hook.py" in h.get("command", "") for h in g.get("hooks", []))]
    if mode != "--remove":
        hook = {"type": "command", "command": command, "timeout": 3}
        if event == "PreToolUse":
            hook["async"] = True  # the pet only shows; it never holds a tool call up
        groups.append({"hooks": [hook]})
    if groups:
        hooks[event] = groups
    else:
        hooks.pop(event, None)
with open(path, "w") as f:
    json.dump(settings, f, indent=2)
    f.write("\n")
print("removed the pet hooks" if mode == "--remove" else "pet hooks installed for: " + ", ".join(events))
EOF
