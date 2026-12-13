# Claude Pet

A small pixel creature that sits on top of every window on your Mac and tells you what your Claude Code sessions are doing: what each one is working on, which step of its task list it has reached, when one needs your permission, and what it said when it finished.

It works with Claude Code in the terminal and in the Claude desktop app, because it listens to Claude Code's hooks.

<p>
  <img src="docs/bubble.png" width="300" alt="The pet with its bubble: one session asking to use Bash, one working on step 2 of 3 of its task list, one just finished with the start of its reply">
  <img src="docs/history.png" width="300" alt="One session's full history: the prompt, each task started, each step, a subagent's steps and the final reply">
</p>

*An unofficial side project. It is not made by or affiliated with Anthropic.*

## What it shows

- **One line per session**, named after the folder it works in, with the prompt that started it. Sessions that share a folder are numbered ("studio 1", "studio 2"). Past five, a "+2 more sessions" line counts the rest.
- **The running task** from the session's task list ("▸ Add the dark palette 2/3"), for as long as it runs.
- **Each new step** ("editing theme.css · 6m", "running git", "sending verifier agent: check the header") for 5 seconds, then it fades and folds away.
- **Requests** in clay ("wants to use Bash", "asks you: Keep the old reverb send?", "has a plan for you to approve"), with how long they have waited. They stay until you answer them, and a waiting session moves to the top.
- **Finishes**, with how long the turn took and the start of Claude's reply. A finished session leaves 20 seconds later, unless its subagents are still working.
- **Subagents** each on their own line under their session ("↳ verifier · 4m  reading V2.md") for as long as they run, so they never hide what the session itself is doing. When a session has finished its turn but its agents are still at work, it says "waiting on 2 agents" instead of "done". An agent with no news for 2 minutes shows "quiet for 2m" and stops counting as working (in that line, the pet's mood and its pip), but keeps its line for 10 quiet minutes in case it is only running a long command. Past three agents, a "+N more agents" line counts the rest.
- **Every update** to a session: click it in the bubble to open its history, newest first. Scroll for older ones; click the header to go back.

The bubble is up while anything is working or waiting on you, and hides 20 seconds after the last session stops. Hover over the pet to bring it back. Small pips over the pet's head show each live session even when the bubble is hidden: clay is working, flashing is waiting on you, ink is finished.

## How it behaves

It hops with each step: a big startled hop after a calm spell, small steady ones once work piles up. During long busy stretches it paces about. When a session needs you its ears go up and an "!" appears; after 30 seconds unanswered it fidgets harder. It hops and hearts rise when a session finishes, it sits down after a quiet minute, sleeps after ten, and stretches when it wakes.

![Frames from a scripted session: asleep, waking, hopping, pacing, asking, done, hearts, sitting](docs/film.png)

Click the pet for hearts. Double-click it to bring the Claude app forward. Drag it anywhere (it remembers where, and comes back to the corner if a display it sat on goes away). Right-click for "Quiet for an Hour" (the bubble waits for a hover; the pet still hops), "Move to the Corner" and Quit.

## Install

You need macOS and the Xcode command line tools (`xcode-select --install`), which bring Swift. The hook needs `python3`, standard library only.

```bash
git clone https://github.com/pasta-beanie/claude-pet.git
cd claude-pet
./build.sh          # compile ClaudePet.app
./install.sh        # add the hook to ~/.claude/settings.json (a backup is kept as settings.json.pet-backup)
open ClaudePet.app
```

Sessions that are already running pick up the hook without a restart.

To start the pet at login:

```bash
./login.sh           # start at login, and start now
./login.sh --remove  # stop starting at login
```

This installs `~/Library/LaunchAgents/local.claude-pet.plist`. The pet is restarted if it crashes, but stays closed when you quit it from its menu (until the next login). Errors go to `~/Library/Logs/claude-pet.log`. Run `./login.sh` again after moving the folder, and after `./build.sh` to restart the running pet on the new build.

To take it all out: `./login.sh --remove`, `./install.sh --remove`, then delete the folder and `~/.claude/pet/`.

## What it records

`pet_hook.py` runs on eight Claude Code hook events (session start and end, each prompt, each tool call, permission requests, the end of each turn, and subagents starting and stopping). It appends one short line per event to `~/.claude/pet/YYYY-MM-DD.jsonl`, readable by you only. The app reads today's and yesterday's logs (so a session running across midnight keeps its history) and deletes logs older than a week.

Each line holds a label, never file contents or tool output: a file name, the description Claude gave a shell command, the first 60 characters of a prompt, a task-list step, the first 280 characters of the final reply. Nothing leaves your Mac.

## How it works

`ClaudePet.swift` is the whole app: a borderless panel that floats above other windows on every Space, never takes focus, reads the log four times a second, and redraws only while something moves (about 0.5% of one CPU core when settled).

To check it without a screen recording:

```bash
ClaudePet.app/Contents/MacOS/ClaudePet --snapshot out.png [--closed | --history] [--scale 3]   # the pet and bubble for the current log
ClaudePet.app/Contents/MacOS/ClaudePet --film out.png                              # a scripted session on simulated time, as frames
```

Set `PET_DIR` to read a test log folder instead of `~/.claude/pet`.

## Known limits

- A turn you interrupt never sends its "finished" event, so that session shows "quiet for 3m" and leaves the bubble after 10 quiet minutes. A single command that runs longer than that silently leaves too, and comes back with its next step.

## License

MIT. See [LICENSE](LICENSE).
