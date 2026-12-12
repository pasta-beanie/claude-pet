#!/usr/bin/env python3
"""Claude Code hook for claude-pet: one short line per session update in ~/.claude/pet/YYYY-MM-DD.jsonl.

Standard library only, starts fast, always exits 0 and prints nothing, so a broken hook never
gets in the way of a Claude session. It keeps a one-line label per action (a file name, the Bash
tool's own description), never file contents or tool output. The file is readable by you only.
"""
import json
import os
import sys
import time

MAX_STDIN = 4_000_000
LABEL = 90
REPLY = 280
TRANSCRIPT_TAIL = 262_144
# Bookkeeping tools that say nothing about the work itself.
QUIET = {"ToolSearch", "mcp__computer-use__request_access"}
# Task-list tools: logged as a compact change to the list, which the app applies to its own copy.
PLAN_TOOLS = {"mcp__ccd_turn__update_plan", "TodoWrite"}
PLAN_ITEMS = 12
WORKSPACE = os.path.realpath(os.path.expanduser("~/Documents/claude"))


def short(text, limit=LABEL):
    text = " ".join(str(text or "").split())
    return text if len(text) <= limit else text[: limit - 1] + "…"


def name_of(path):
    return os.path.basename(str(path or "").rstrip("/"))


def project(cwd):
    cwd = os.path.realpath(cwd) if isinstance(cwd, str) and cwd else ""
    if "/.claude/worktrees/" in cwd:
        cwd = cwd.split("/.claude/worktrees/")[0]
    if not cwd or cwd == WORKSPACE:
        return "workspace"
    return name_of(cwd)


def tool_label(tool, args):
    if tool in QUIET:
        return None
    if tool == "Bash":
        words = str(args.get("command") or "").split()
        return args.get("description") or ("running " + name_of(words[0]) if words else "running a command")
    if tool in ("Edit", "Write", "MultiEdit"):
        return "editing " + name_of(args.get("file_path"))
    if tool == "NotebookEdit":
        return "editing " + name_of(args.get("notebook_path"))
    if tool == "Read":
        return "reading " + name_of(args.get("file_path"))
    if tool in ("Grep", "Glob"):
        return "searching for " + short(args.get("pattern"), 40)
    if tool == "WebSearch":
        return "searching the web: " + short(args.get("query"), 50)
    if tool == "WebFetch":
        return "reading a web page"
    if tool in ("Agent", "Task"):
        return "sending an agent: " + short(args.get("description"), 50)
    if tool.startswith("mcp__"):
        return "using " + tool.split("__")[-1].replace("_", " ")
    return tool.lower()


def plan_change(tool, args):
    """The task-list change as compact JSON: the whole list ("i": [[text, status], ...]) and/or moves
    (advance to the next step, numbered steps done, a numbered step started). Numbers count from 1."""
    if tool == "TodoWrite":
        items = [[t.get("activeForm") if t.get("status") == "in_progress" and t.get("activeForm") else t.get("content"), t.get("status")]
                 for t in args.get("todos") or [] if isinstance(t, dict)]
        change = {"i": items}
    else:
        change = {}
        if isinstance(args.get("items"), list):
            change["i"] = [[i.get("content"), i.get("status")] for i in args["items"] if isinstance(i, dict)]
        if args.get("advance"):
            change["adv"] = 1
        if isinstance(args.get("done"), list):
            change["done"] = [n for n in args["done"] if isinstance(n, int)]
        if isinstance(args.get("start"), int):
            change["start"] = args["start"]
    if "i" in change:
        change["i"] = [[short(text, 80), str(status or "pending")] for text, status in change["i"][:PLAN_ITEMS]]
    return json.dumps(change, ensure_ascii=False, separators=(",", ":")) if change else None


def last_reply(payload):
    """The last thing Claude said this turn, from the hook payload or the end of the transcript."""
    text = payload.get("last_assistant_message")
    if isinstance(text, str) and text.strip():
        return short(text, REPLY)
    path = payload.get("transcript_path")
    if not isinstance(path, str) or not os.path.isfile(path):
        return ""
    with open(path, "rb") as f:
        f.seek(max(0, os.path.getsize(path) - TRANSCRIPT_TAIL))
        lines = f.read().decode("utf-8", "replace").splitlines()
    for line in reversed(lines):
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if row.get("type") != "assistant":
            continue
        content = (row.get("message") or {}).get("content")
        if isinstance(content, list):
            parts = [c.get("text", "") for c in content if isinstance(c, dict) and c.get("type") == "text"]
            if any(p.strip() for p in parts):
                return short(" ".join(parts), REPLY)
    return ""


def build(payload):
    """(event, text) for one hook call, or None to write nothing."""
    name = payload.get("hook_event_name")
    if name == "SessionStart":
        return "start", "session started"
    if name == "SessionEnd":
        return "end", "session ended"
    if name == "UserPromptSubmit":
        prompt = str(payload.get("prompt") or "").lstrip()
        if prompt.startswith("<"):   # a report from an agent or the app, delivered as a prompt: not a new task
            return "report", "reading a report"
        return "prompt", short(prompt, 60)
    if name == "PreToolUse":
        args = payload.get("tool_input") if isinstance(payload.get("tool_input"), dict) else {}
        if payload.get("tool_name") in PLAN_TOOLS:
            change = plan_change(payload["tool_name"], args)
            return ("plan", change) if change else None
        label = tool_label(str(payload.get("tool_name") or ""), args)
        return ("tool", label) if label else None
    if name == "Notification":
        message = short(payload.get("message"))
        kind = str(payload.get("notification_type") or "")
        if kind == "permission_prompt" or "permission" in message.lower():
            return "wait", message.replace("Claude needs your permission to ", "wants to ")
        return "note", message
    if name == "Stop":
        return "done", last_reply(payload)
    if name == "SubagentStart":
        return "agent", "started " + str(payload.get("agent_type") or "an agent")
    if name == "SubagentStop" and payload.get("agent_type"):
        return "agent", "finished " + str(payload.get("agent_type"))
    return None


def main():
    try:
        payload = json.loads(sys.stdin.read(MAX_STDIN))
        if not isinstance(payload, dict):
            return 0
        built = build(payload)
        if not built:
            return 0
        row = {"t": round(time.time(), 3), "s": str(payload.get("session_id") or "")[:8],
               "p": project(payload.get("cwd")), "e": built[0], "x": built[1]}
        if payload.get("agent_id"):
            row["sub"] = 1
            row["a"] = str(payload["agent_id"])[:8]
            row["k"] = str(payload.get("agent_type") or "agent")[:30]
        folder = os.path.expanduser("~/.claude/pet")
        os.makedirs(folder, mode=0o700, exist_ok=True)
        path = os.path.join(folder, time.strftime("%Y-%m-%d") + ".jsonl")
        # One write to an append-only descriptor keeps lines from parallel sessions whole.
        fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        try:
            os.write(fd, (json.dumps(row, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8"))
        finally:
            os.close(fd)
    except Exception:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
