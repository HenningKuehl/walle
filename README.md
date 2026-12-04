<div align="center">

<img src="assets/banner.svg" width="720" alt="walle, a small pixel robot, sweeping a pile of agent exhaust">

Claude Code and Codex generate a lot of artifacts, snapshots, and more while they work.<br>
**walle cleans up after them.**

<img src="https://img.shields.io/badge/macOS-13%2B-555?style=flat-square" alt="macOS 13+">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT"></a>

</div>

---

## Install

```bash
git clone https://github.com/sidharthrajaram/walle && cd walle && ./install.sh
```

Or paste into Claude Code or Codex: *Install walle from https://github.com/sidharthrajaram/walle. Follow "For agents" in its README.*

## Use

```bash
walle review
```

One item at a time: what it is, how big, and why it's safe to delete. **c** to clean, **n** to skip.

Or just ask your agent: *"use walle to clean up."*

## Menu bar

<img src="assets/menubar.svg" width="600" alt="Menu bar icon showing 16 GB ready to clean">

Shows how much can be cleaned. Checks every 10 minutes and pings you when there's a lot.

## Tell it what to keep

```bash
walle note "keep everything in ~/Documents/renders"
walle note --file ~/notes/projects.md
```

Or put a `WALLE.md` in a project folder.

## Cozy mode

<img src="assets/cozy.svg" width="620" alt="The robot sweeping, reading, scanning and napping">

```bash
walle cozy
```

Watch your agents' files pile up live while walle hangs out.

## Commands

| | |
|---|---|
| `walle` | how's the disk |
| `walle scan` | look for stuff to clean |
| `walle review` | go through it one at a time |
| `walle clean` | clean everything that's safe |
| `walle note` | tell walle what to keep |
| `walle cozy` | watch it live |
| `walle theme` | change the look |

<img src="assets/themes.svg" width="660" alt="Five themes: standard, noir, cyberpunk, martian, contrast">

<details>
<summary><b>For agents</b></summary>

1. `git clone https://github.com/sidharthrajaram/walle /tmp/walle-src && /tmp/walle-src/install.sh --no-setup`
2. Ask the user: may walle use Claude Code or Codex for analysis (claude / codex / off)? Any folders
   to never touch? Menu bar icon (yes / no)?
3. `walle setup --yes --analyst <claude|codex|off> [--protect a,b] [--menubar]`
4. `walle scan --fast --json`, show the user a short table, and clean only what they approve:
   `walle clean <id> …`. Never `rm` it yourself.

Then follow [`skills/walle/SKILL.md`](skills/walle/SKILL.md).

</details>

<details>
<summary><b>Privacy</b></summary>

Runs locally, no telemetry. If you turn on analysis, your own Claude or Codex sees file paths and
sizes, under your account. Everything walle does is logged in `~/.walle/`.

</details>

<details>
<summary><b>Uninstall</b></summary>

```bash
./install.sh --uninstall
```

</details>

---

<div align="center"><sub>MIT</sub></div>
