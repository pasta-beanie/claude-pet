# claude-pet

A small pixel creature that floats above every window, on every Space, and reports what your Claude Code sessions are doing. It works with the desktop app and the terminal alike.

- **Each session** gets two lines in the bubble: what it was asked, then what it is doing now and for how long ("Render the top four candidates to WAV · 10m"). A session waiting on you sorts to the top. A finished one shows "done in 4m" and the start of Claude's reply.
- **Pips** over its head show every live session even when the bubble is closed: clay is working, flashing is waiting on you, ink is finished and not yet seen, hollow is quiet.
- **Every update** to a session is kept. Click a session in the bubble to open its full history, newest first: your prompts, each step, requests, finishes with their replies, and each subagent's steps. Scroll for older ones; click the header to go back.
- **Subagents** get their own line under their session ("↳ verifier +1  Read take_due and drain"), so they never hide what the session itself is doing.
- **Hearts** rise over its head when you click it and when a session finishes.
- **The bubble** is open while any session is working or waiting on you, with one line per live session, and hides 20 seconds after the last one stops. Each new message (a step, an agent's step, a finish and its reply) shows for 5 seconds, then fades and folds away. A request stays until you answer it. A finished session leaves the bubble 20 seconds after it finishes, unless its agents are still at work. Hover over the pet or the bubble to bring it, and every message, back; they fade again a moment after you leave. Click the pet for hearts, double-click to bring Claude forward, drag to move it (it remembers where), right-click to quit.
- **It moves with the work.** Each step is a hop: a big startled one after a calm spell, small steady ones once work piles up. During long busy stretches it paces about. When a session needs you its ears go up and an "!" appears. It hops for joy when one finishes, sits down after a quiet minute, sleeps after ten, and stretches when woken.

## Set up

```bash
./build.sh          # compile ClaudePet.app (needs the Xcode command line tools)
./install.sh        # add the hook to ~/.claude/settings.json (keeps settings.json.pet-backup)
open ClaudePet.app
```

`./install.sh --remove` takes the hooks out again. New and running sessions pick the hooks up without a restart.

## Start at login

```bash
./login.sh           # start at login, and start now
./login.sh --remove  # stop starting at login
```

This installs `~/Library/LaunchAgents/local.claude-pet.plist`. The pet is restarted if it crashes, but stays closed when you quit it from its right-click menu (until the next login). Errors go to `~/Library/Logs/claude-pet.log`. Run `./login.sh` again after moving the folder, and after `./build.sh` to restart the running pet on the new build.

## How it works

`pet_hook.py` runs on eight Claude Code hook events (session start and end, prompt, each tool call, permission notification, stop, subagent start and stop) and appends one short line to `~/.claude/pet/YYYY-MM-DD.jsonl`. It skips bookkeeping tools (plan updates, tool loading). It keeps a label per action (a file name, the Bash tool's own description, the first 60 characters of a prompt, the first 280 of the final reply), never file contents or tool output. The file is readable by you only, and the app deletes logs older than a week.

`ClaudePet.swift` is the whole app: a borderless, non-activating panel that reads the log four times a second and redraws only while something moves (about 0.5% of one CPU core when settled).

Checking it without a screen capture:

```bash
ClaudePet.app/Contents/MacOS/ClaudePet --snapshot out.png [--closed | --history]   # the pet and bubble for the current log
ClaudePet.app/Contents/MacOS/ClaudePet --film out.png                  # a scripted session on simulated time, as a contact sheet of frames
```

Set `PET_DIR` to read a test log folder instead of `~/.claude/pet`.
