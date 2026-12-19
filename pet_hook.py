#!/usr/bin/env python3
"""Claude Code hook for claude-pet: one short line per session update in ~/.claude/pet/YYYY-MM-DD.jsonl.

Standard library only, starts fast, always exits 0 and prints nothing, so a broken hook never
gets in the way of a Claude session. It keeps a one-line label per action (a file name, the Bash
tool's own description), never file contents or tool output. The file is readable by you only.
"""
import json
import os
import hashlib
import re
import shlex
import sys
import time

MAX_STDIN = 4_000_000
LABEL = 90
REPLY = 280
TRANSCRIPT_TAIL = 262_144
# Bookkeeping tools that say nothing about the work itself.
QUIET = {"ToolSearch", "mcp__computer-use__request_access"}
# Words that start a shell command without being the command itself.
SHELL_PREFIX = {"sudo", "env", "time", "nohup", "exec", "command"}
# Their options that take a value, as in `sudo -u deploy`.
PREFIX_VALUE = {"sudo": {"-u", "-g", "-C", "-h", "-p", "-U", "--user", "--group", "--host", "--prompt"},
                "env": {"-u", "-C", "-S", "--unset", "--chdir"}}
# Commands that only set up for the real one.
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
SHELL_SETUP = {"cd", "pushd", "popd", "export", "set", "source", ".", "true"}
# Task-list tools: logged as a compact change to the list, which the app applies to its own copy.
PLAN_TOOLS = {"mcp__ccd_turn__update_plan", "TodoWrite"}
PLAN_ITEMS = 40


def short(text, limit=LABEL):
    text = " ".join(str(text or "").split())
    return text if len(text) <= limit else text[: limit - 1] + "…"


def name_of(path):
    return os.path.basename(str(path or "").rstrip("/"))


def repo_path(cwd):
    """The session's folder as a real path. A Claude Code worktree counts as its repository."""
    cwd = os.path.realpath(cwd) if isinstance(cwd, str) and cwd else ""
    if "/.claude/worktrees/" in cwd:
        cwd = cwd.split("/.claude/worktrees/")[0]
    return cwd


def project(cwd):
    """The folder a session works in, named for the bubble."""
    return name_of(repo_path(cwd)) or "session"


def folder_id(cwd):
    """A short fingerprint of the session's folder, so two folders with the same name stay apart (the path is not logged)."""
    return hashlib.sha1(repo_path(cwd).encode("utf-8", "replace")).hexdigest()[:10]


def tool_label(tool, args):
    if tool in QUIET:
        return None
    if tool == "Bash":
        return short(args.get("description")) or "running " + command_name(args.get("command"))
    if tool == "Skill":
        skill = short(args.get("skill"), 40)
        return "using the " + skill + " skill" if skill else "using a skill"
    if tool == "SubagentHandback":
        return "taking an agent's report"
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
        kind = str(args.get("subagent_type") or "")[:30]   # the same cut as the started row's type, so ClaudePet matches them
        return "sending " + (kind + " " if kind else "an ") + "agent: " + short(args.get("description"), 50)
    if tool.startswith("mcp__"):
        return "using " + tool.split("__")[-1].replace("_", " ")
    return tool.lower()


def command_name(command):
    """The program a shell command really runs: past `cd dir &&`, VAR=value and sudo-like prefixes."""
    try:
        lex = shlex.shlex(str(command or ""), posix=True, punctuation_chars=";&|()\n")
        lex.whitespace = " \t\r"
        tokens = list(lex)
    except ValueError:   # an unclosed quote: plain words will do
        tokens = str(command or "").split()
    words = []
    for token in tokens + [";"]:
        if token and set(token) <= set(";&|()\n"):   # the end of one command
            wrapper = ""
            while words and (words[0] in SHELL_PREFIX or (wrapper and words[0].startswith("-")) or ASSIGNMENT.match(words[0])):
                word = words.pop(0)   # VAR=value, sudo, env and their options are not the command
                if word in SHELL_PREFIX:
                    wrapper = word
                elif word in PREFIX_VALUE.get(wrapper, ()) and words:
                    words.pop(0)
            if words and words[0] not in SHELL_SETUP:
                return short(name_of(words[0]), 40) or "a command"
            words = []
        else:
            words.append(token)
    return "a command"


def wait_label(tool, args):
    """A tool that stops to ask you something, as a request line; None for any other tool."""
    if tool == "AskUserQuestion":
        questions = args.get("questions") if isinstance(args.get("questions"), list) else []
        first = questions[0].get("question") if questions and isinstance(questions[0], dict) else ""
        return "asks you: " + short(first, 70) if first else "has a question for you"
    if tool == "ExitPlanMode":
        return "has a plan for you to approve"
    return None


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
        content = (row.get("message") or {}).get("content")
        if row.get("type") == "user":
            if row.get("isMeta"):
                continue   # a skill or reminder the app adds mid-turn, not a new prompt
            if isinstance(content, list) and any(isinstance(c, dict) and c.get("type") == "tool_result" for c in content):
                continue
            if "[Request interrupted by user" in json.dumps(content, ensure_ascii=False):
                continue   # an interrupt happens inside the turn, so the text before it still belongs to it
            break   # the prompt that starts this turn: nothing earlier belongs to it
        if row.get("type") != "assistant":
            continue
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
        asks = wait_label(payload.get("tool_name"), args)
        if asks:
            return "wait", asks
        label = tool_label(str(payload.get("tool_name") or ""), args)
        return ("tool", label) if label else None
    if name == "Notification":
        message = short(payload.get("message"))
        kind = str(payload.get("notification_type") or "")
        if kind == "permission_prompt" or "permission" in message.lower():
            if re.fullmatch(r"Claude needs your permission to use (AskUserQuestion|ExitPlanMode)", message):
                return None   # already logged as a question or a plan when the tool was called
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
               "p": project(payload.get("cwd")), "f": folder_id(payload.get("cwd")), "e": built[0], "x": built[1]}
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
