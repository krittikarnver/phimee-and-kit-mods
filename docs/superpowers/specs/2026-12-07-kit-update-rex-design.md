# kit-update: `/kit-update:reload` in Rex

Date: 2026-12-07 · Status: approved (approach and scope, 2026-12-07)

## Why

Kit is trying Rex (Superlogical) in place of herdr. `/kit-update:reload` types `/reload-plugins` into idle Claude Code sessions in tmux and herdr-core only, so sessions in Rex get nothing.

## Goals

- `/kit-update:reload` also reaches Claude Code sessions in Rex panes on this machine's Rex server, with the same safety rules as tmux and herdr-core.
- tmux and herdr-core keep working unchanged; Rex is a third source in the same run.

## Non-goals

- `/kit-update:restart` in Rex. Kit chose reload first; restart may come in a later round. The README says restart doesn't cover Rex yet.
- Rex servers on other hosts (`rex -S`).

## Anti-goals

- Starting a Rex server that wasn't running (every `rex` command autostarts one by default).
- Typing into a busy session, an open question, a half-typed prompt, or the pane running the command.

## Approaches

1. **Chosen: follow the herdr-core path.** Find panes with Claude in front (`rex block call process`), skip `working`/`blocked` from Claude's own status report (`program_status`, OSC 7501, which Claude Code sends itself), read the screen of the rest (`rex capture --format=vt` into the existing `screen_state`) to make sure the prompt is empty, then `rex send` + `rex send-key enter`.
2. Screen only, like tmux: ignores the status Claude reports directly.
3. Status only: `idle` doesn't show a half-typed prompt, so the text would land after a draft. Breaks an anti-goal.
4. A Lua script run by Rex (`rex do`): new tooling, can't share the existing test harness.

Checked on Kit's machine (Rex 1.0.1): the status text in a pane matched the Bash description Claude was running; `screen_state` on VT captures of 5 Claude panes agreed with their status; `rex --autostart=false` exits 4 with no server.

## How (the parts decided)

- Every `rex` call goes through one wrapper: `--autostart=false`, stdin from `/dev/null` (`rex send` reads stdin when given no text, and reload loops over a `while read`), binary overridable with `KIT_UPDATE_REX_BIN` for tests.
- Rex is up when `rex ls --json` succeeds; otherwise the Rex side is silently skipped.
- Walk `rex ls` sessions, then `rex block ls -s S` blocks; every call names the pane with both `-s` and `-b` (without `-b`, `send` falls back to `$REX_BLOCK` or the focused pane).
- A pane counts when its foreground process name is a version number or `claude` (same test as tmux). Other panes aren't listed (a tmux client in front is covered by the tmux side).
- State from the root record of `program_status`: `working` → busy, `blocked` → question; anything else (idle, done, error, none) → the screen decides.
- This session is `$REX_BLOCK`, only outside tmux (a tmux started from a Rex pane inherits it).
- Skip reasons reuse the existing wording; new ones: `Rex does not answer`, `rex send failed`, `screen unreadable`.
- The no-server message becomes "No tmux, herdr-core or Rex server".

## Touches

- `plugins/kit-update/scripts/reload-all.sh` (+ its header comment), `pane-lib.sh` if a shared helper fits there.
- `plugins/kit-update/scripts/reload-all.test.sh`: a fake `rex` and cases for each rule above.
- `plugin.json` version 0.3.0 → 0.4.0 (its description, like the marketplace one, names only `all` and `restart`, so it stays); `commands/reload.md`, `commands/all.md`; README kit-update section; repo `CLAUDE.md` test line (`KIT_UPDATE_REX_BIN`).
- Website: the kit-update line in `Tools.astro` ("tmux หรือ herdr-core"), a separate PR.

## Left to the builder

- How a pane is named in the report (working folder + Rex session label, unambiguous enough to tell two panes apart).
- Whether the Rex status mapping lives next to `hc_state` in `pane-lib.sh` or inline.
