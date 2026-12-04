# walle: notes for agents working on this repo

- Swift package, no dependencies. `swift build`, `swift test`.
- `Sources/WalleCore`: rules, guards, scanner, compactor, ledger. `Sources/walle`: CLI. `Sources/WalleBar`: menu bar app.
- A new kind of exhaust = a new `Rule` in `Rules.swift`. Every candidate must carry `Proof`s; guards re-run in `Compactor.recheck` before acting.
- Never add hooks or prompt text that runs inside a user's agent session. walle runs beside agents, not inside them.
- Never test destructive paths against real user folders; tests use `WALLE_HOME` and temp dirs.

If you're an agent *using* walle (not developing it), read `skills/walle/SKILL.md`.
