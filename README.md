# claude-pet

A small pixel creature that floats above every window, on every Space, and reports what your Claude Code sessions are doing. It works with the desktop app and the terminal alike.

- **Working**: it hops with each action, and the bubble lists up to three live sessions with their latest step ("editing osc_bridge.py", "Run the test suite").
- **Needs you**: ears up, an "!" beside it, and the bubble stays open until the permission prompt is answered.
- **Done**: one big hop, happy eyes, and the first lines of Claude's last reply.
- **Asleep** after 10 minutes of nothing: eyes shut, z's.

The bubble fades 12 seconds after the last update. Click the pet to pin the bubble open, double-click to bring Claude forward, drag to move it (it remembers where), right-click to quit.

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

`pet_hook.py` runs on eight Claude Code hook events (session start and end, prompt, each tool call, permission notification, stop, subagent start and stop) and appends one short line to `~/.claude/pet/YYYY-MM-DD.jsonl`. It keeps a label per action (a file name, the Bash tool's own description, the first 60 characters of a prompt, the first 280 of the final reply), never file contents or tool output. The file is readable by you only, and the app deletes logs older than a week.

`ClaudePet.swift` is the whole app: a borderless, non-activating panel that reads the log four times a second.

`ClaudePet.app/Contents/MacOS/ClaudePet --snapshot out.png` draws the pet and bubble for the current log into a PNG, for checking it without a screen capture.
