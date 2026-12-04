<div align="center">

<img src="assets/banner.svg" width="720" alt="walle, a small pixel robot, sweeping a pile of agent exhaust">

# your agents made a mess. walle cleans it.

**Finds the disk space Claude Code and Codex left behind, proves nothing needs it, and asks before it deletes a byte.**

<img src="https://img.shields.io/badge/macOS-13%2B-555?style=flat-square" alt="macOS 13+">
<img src="https://img.shields.io/badge/Swift-no_dependencies-F05138?style=flat-square" alt="Swift, no dependencies">
<img src="https://img.shields.io/badge/runs-100%25_local-2ea44f?style=flat-square" alt="Runs locally">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT"></a>

<table>
<tr>
<td align="center" width="25%"><h3>0</h3>deletions without<br>your yes</td>
<td align="center" width="25%"><h3>6</h3>safety checks,<br>run again right before</td>
<td align="center" width="25%"><h3>10 min</h3>patrol in the<br>menu bar</td>
<td align="center" width="25%"><h3>~2 → 30 GB</h3>free in a day<br><sub>on the author's Mac</sub></td>
</tr>
</table>

**[Install](#install) · [Before / after](#before--after) · [What it finds](#what-it-finds) · [How it decides](#how-it-decides) · [Tell it about your work](#tell-it-about-your-work) · [Menu bar](#menu-bar) · [Cozy](#cozy-mode) · [Commands](#commands)**

</div>

---

## Install

```bash
git clone https://github.com/sidharthrajaram/walle && cd walle && ./install.sh
```

Builds from source (needs `xcode-select --install`), then asks two questions: which agent runs the
analysis, and whether you want the menu bar icon. That's it.

<sub>Rather have your agent do it? Paste into Claude Code or Codex: <i>Install walle from https://github.com/sidharthrajaram/walle. Follow "For agents" in its README.</i></sub>

## Before / after

<table>
<tr>
<th width="50%">You, at 2 GB free</th>
<th width="50%"><img src="assets/walle.svg" width="18" alt=""> walle review</th>
</tr>
<tr>
<td valign="top">

```text
$ du -sh ~/* | sort -h
...
$ du -sh .git
 41G   .git
$ rm -rf .git/objects/pack/tmp_*   # ...right?
```

Is it safe? Is Codex still using it?
Did that `rm` just eat your undo history?

</td>
<td valign="top">

```text
16.3 GB  14,683 unreachable git objects
         made by codex · nothing uses it

why it's safe
  snapshots no branch, tag, checkpoint
  or reflog points to
  ✓ quiet 3d  ✓ nothing open  ✓ git clean

c clean   n skip   x never   space details
```

</td>
</tr>
</table>

**Same disk. One knows what it's deleting.**

## What it finds

walle reads Claude Code's and Codex's own session records to learn where they've worked, and only
looks there. Everything else on your disk is not its business.

| Exhaust | Left by | Why it's safe |
|---|---|---|
| `tmp_pack_*`, half-written git objects | git runs that crashed or ran out of space | nothing references a half-written pack |
| Unreachable checkpoint objects | Codex's per-turn undo snapshots | no branch, tag or reflog points to them |
| Scratch clones and venvs in `/tmp` | both agents | the session that made them has ended |
| Finished session temp dirs | Claude Code | the session is over |
| Old task worktrees | Codex | committed work stays in the repo; **you decide** |
| Old Claude Code versions | the updater | re-downloads on demand; keeps newest 2 |
| Identical big output files | agent retries | merged into APFS clones; nothing is lost |

## How it decides

Every item has to pass every check. The checks run again right before anything is deleted.

| Check | Means |
|---|---|
| **agent** | Claude Code or Codex made it: their workspace, their folder, or named in a transcript |
| **quiet** | no file inside changed in 24h (the newest file, not the folder date) |
| **idle** | no process has anything inside open |
| **git** | nothing uncommitted or unpushed |
| **protected** | not on your list. Messages, Mail, Notes, Photos, keychains and iCloud are always off-limits |
| **your notes** | nothing [you told it](#tell-it-about-your-work) to keep |

**Your agent takes a second look.** If you allow it, walle shows each item to your own Claude Code
or Codex, headless and read-only. It can veto an item, flag it as *your call*, or find exhaust the
rules missed. It can never skip a check.

## Tell it about your work

walle sees dates and sizes. You know which folder is a client deliverable.

```bash
walle note "keep everything in ~/Documents/renders, those are client finals"
walle note --file ~/notes/projects.md     # link your own project notes
```

Or drop a `WALLE.md` in a project folder. Your notes outrank walle's rules. If a note names a
folder and says *keep* or *never*, that folder becomes protected. When your notes change, everything
gets reviewed again. Anything you skip stays quiet for 30 days unless it grows by half.

## Menu bar

<img src="assets/menubar.svg" width="600" alt="Menu bar icon showing 16 GB ready to clean, in light and dark mode">

The number is how much can be cleaned right now. walle checks every 10 minutes and only pings you
when the disk is in trouble or a real pile has built up. The notification names the biggest item and
why it's safe. Click **Review**, or **Ask Claude** to go through it in a conversation.

## Cozy mode

<img src="assets/cozy.svg" width="620" alt="The robot sweeping, reading, scanning and napping">

```bash
walle cozy
```

A little lofi room for a spare terminal tab. Each file your agents write drips from the ceiling pipes
in real time, and the pile on the floor is what's ready to clean. walle wanders, sweeps, reads and
naps when your agents go quiet.

## Commands

| Command | Does |
|---|---|
| `walle` | how's the disk |
| `walle scan` | your agent looks for exhaust, then you decide |
| `walle review` | one item at a time: **c** clean, **n** skip, **x** never, **space** details |
| `walle clean` | clean everything that's safe, after one confirm |
| `walle note` | tell walle what to keep |
| `walle cozy` | watch the exhaust live |
| `walle theme` | pick a look (follows light and dark mode) |

<img src="assets/themes.svg" width="660" alt="Five themes: standard, noir, cyberpunk, martian, contrast">

`walle help --all` lists the rest. Every command takes `--json`.

<details>
<summary><b>For agents</b></summary>

You're installing walle for a user. Do this in order:

1. `git clone https://github.com/sidharthrajaram/walle /tmp/walle-src && /tmp/walle-src/install.sh --no-setup`
2. Ask the user, in one message:
   - May walle use Claude Code or Codex as a read-only analyst? It shows the analyst paths,
     sizes and small files. (claude / codex / off)
   - Any folders walle must never touch?
   - Menu bar icon and 10-minute patrol? (yes / no)
3. `walle setup --yes --analyst <claude|codex|off> [--protect a,b] [--menubar]`
4. `walle scan --fast --json`, then show the user a short table: id, size, what, one proof.
5. Clean only what they approve: `walle clean <id> …`. Never `rm` it yourself.

Then follow [`skills/walle/SKILL.md`](skills/walle/SKILL.md). The installer copies it into
`~/.claude/skills` and `~/.codex/skills`.

</details>

<details>
<summary><b>Privacy</b></summary>

- Runs locally. No telemetry, no network of its own.
- If you turn on the analyst, your Claude or Codex sees file paths, sizes, git metadata and small
  files, under your existing account, like any session you run.
- Every decision is logged in `~/.walle/ledger.jsonl`. Settings live in `~/.walle/directive.json`,
  your notes in `~/.walle/context.md`.
- walle never runs inside your agent sessions: no hooks, no injected prompts.

</details>

<details>
<summary><b>Uninstall</b></summary>

```bash
./install.sh --uninstall     # removes the app, CLI, skill and patrol; leaves ~/.walle
```

</details>

---

<div align="center">
<sub>MIT · Not affiliated with Anthropic, OpenAI, or any robot you may have seen in a movie.</sub>
</div>
