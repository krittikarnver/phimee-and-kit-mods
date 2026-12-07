# kit-update restart in Rex Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/kit-update:restart` also restarts Claude Code sessions in Rex panes, and when it is run from a Rex pane its worker opens as a new tab in that Rex session.

**Architecture:** Rex becomes a third source in `restart-all.sh`'s snapshot (after tmux and hc, walked like `reload-all.sh` walks it) and a third mux in `restart-worker.sh`, shaped like hc: Claude's own status report (`program_status` root record) plus the screen decide when keys may go, `rex send` + `rex send-key enter` type, and the shell under Claude takes the relaunch line. Two helpers, `rex_term` and `rex_type`, go in `restart-lib.sh` next to `hc_term`.

**Tech Stack:** bash, jq, Rex CLI 1.0.1 (through the existing `rex_call` in `pane-lib.sh`).

**Spec:** `docs/superpowers/specs/2026-12-07-kit-update-rex-restart-design.md` (its "ข้อเท็จจริงที่ลองแล้ว" are the Rex behaviours the fakes below copy).

## Global Constraints

- Every `rex` call goes through `rex_call` (`--autostart=false` first, stdin from `/dev/null`, binary `${KIT_UPDATE_REX_BIN:-…}`). Every call that targets a pane passes both `-s` and `-b`; the worker passes the block id as both (`-s B -b B`).
- Only this machine's Rex server (no `-S`). tmux and herdr-core behave exactly as before: every existing test passes unchanged, except the no-server message.
- The scripts never close or kill a Rex window, block or session (no `rex kill`, `window close`, `block close`), the worker's own tab included.
- Public repo: no real Rex session labels, ids or machine paths in code, tests, docs or commits. Tests use labels like `Work : main` and `Personal`, blocks `block:rexNNN`.
- Script output and comments in English, matching the files; README, `plugin.json` and `marketplace.json` text in Thai.
- `plugins/kit-update/.claude-plugin/plugin.json` version 0.4.0 → 0.5.0. Commit subjects `kit-update 0.5.0: ...`.

## Review Focus

1. A test run inside a real Rex pane must never reach the real `rex` (it would type into real sessions): the test unsets `REX_BLOCK REX_SESSION REX_SERVER`, sets `KIT_UPDATE_REX_BIN`, puts a guard `rex` in `$FAKE/cbin`, and ends with "the real rex is never called" (Task 1).
2. A tmux started from a Rex pane inherits `REX_BLOCK`: the worker must still go to tmux, not to a Rex tab (Task 1, "REX_BLOCK inside tmux").
3. `rex send` succeeds but `send-key enter` fails: the text stays in the prompt box, and nothing more may be typed into that pane (Task 2, "rex Enter fails").
4. The Rex server stops after `/exit`: no relaunch keys can go, so the pane must end as `relaunch failed` with the command logged, never as restarted or gone (Task 2, "Rex stops after /exit").
5. Rex session labels are free text: a label with spaces and `:` must keep the state columns and shown names intact (Task 1 world uses `Work : main`).

---

### Task 1: Rex panes in the snapshot, and the worker as a Rex tab

**Files:**
- Modify: `plugins/kit-update/scripts/restart-all.sh` (header comment steps 2–3; `entry`; a Rex block after the hc block at `:167-181`; the no-server message at `:183-186`; the mux choice and launch at `:193-219`; the report at `:227-231`)
- Test: `plugins/kit-update/scripts/restart-all.test.sh` (fakes at the top; `reset_world`; the snapshot and launch sections)

**Interfaces:**
- Produces (Task 2 reads these):
  - State row of a Rex pane, the same 15 columns as hc: `pane rex <block id> <Rex session label> <pid> <procStart> <tty> <shell pid> <sid> <name> <version> <cwd> <issuer> '' <args>`. SHELL_PID is Claude's ppid.
  - State header `mux rex` when the worker is a Rex tab.
  - `entry rex PANE LABEL NAME` → `NAME (rex LABEL <last 6 characters of PANE>)`, the same shape as reload (`alpha (rex Work rex001)`).
  - Fake `rex` at `$FAKE/bin/rex` (`KIT_UPDATE_REX_BIN`): logs `$*` to `$FAKE/rex-calls`; reads stdin unless it is a terminal; exit 4 while `$FAKE/rex-down` exists (`reset_world` creates it, so Rex is down unless a test removes it); `ls --json` → `$FAKE/rex-sessions`; `block ls -s S --json` → `$FAKE/rex-blocks-S` (none: exit 1); `block call -s S -b B process` → `$FAKE/rex-proc-B` (none: exit 1); `run ... --label L ... -- PROG...` → exit 1 with `$FAKE/fail-launch`, else appends `L PROG...` to `$FAKE/ran` and prints `{"window_id":"window:w","block_ids":["block:w"]}`. A pane call without both `-s` and `-b` logs `MISSING` and exits 1.

- [ ] **Step 1: Fakes and guard.** In `restart-all.test.sh`: add `REX_BLOCK REX_SESSION REX_SERVER` to the `unset` line; write the fake `rex` above; add a guard `$FAKE/cbin/rex` that logs to `$FAKE/real-rex-called` and exits 1 (like the guard `hc`); export `KIT_UPDATE_REX_BIN="$FAKE/bin/rex"`; in `reset_world` remove `"${FAKE:?}"/{rex-*,sent-rex,typed-*}` and `touch "$FAKE/rex-down"`; add the final check `! test -e "$FAKE/real-rex-called"; check "the real rex is never called" $?` next to the hc one. Change the expected text of "no server: says so, no lock left" to `No tmux, herdr-core or Rex server`.

- [ ] **Step 2: Write the failing snapshot tests.** A new world after the hc/tmux snapshot checks: `reset_world; rm "$FAKE/rex-down"`, no hc terminals, sessions `{"sessions":[{"session_id":"s1","label":"Work : main"},{"session_id":"s2","label":"Personal"}]}`. `rex-proc-B` JSON is `{"child":{"pid":C},"foreground":{"pid":P,"name":N,"cwd":D}}`, with N `2.1.309` for Claude.

  | block (session) | world | expected |
  |---|---|---|
  | `block:rex001` (s1) | `-zsh` 300 (ppid 299), Claude 301, both on tty `ttys301`, Claude runs `claude --name ra`, session S301 `ra` idle `/x/ra`; child 299 | row kept |
  | `block:rex002` (s1) | foreground `zsh` | not listed |
  | `block:rex003` (s1) | foreground `tmux` | not listed |
  | `block:rex004` (s1) | `-zsh` 310, Claude 311, no session file, cwd `/x/nofile` | skipped |
  | `block:rex005` (s1) | Claude 321 is the child (ppid 1), session S321 | skipped |
  | `block:rex006` (s1) | `zsh -ic claude` 330, Claude 331, session S331 | skipped |
  | `block:rex007` (s1) | no `rex-proc` file | not listed |
  | `block:rex008` (s1) | `creator_name` `com.superlogical.viewer` | never called |
  | `block:rex101` (s2) | `-zsh` 340, Claude 341 `claude --name rb`, session S341; its Bash shell 342 runs the script | row kept, issuer |

  Run `out=$(REX_BLOCK=block:rex101 ra_as 342)` and check:
  - `"rex: Claude under a login shell kept, with block id, session label and shell pid"`: `row 301` equals `printf '%s\t' pane rex block:rex001 'Work : main' 301 "$(fake_lstart 301)" ttys301 300 S301 ra 2.1.309 /x/ra 0 ''` followed by `claude --name ra`.
  - `"rex: shown as name (rex label short id)"`: `grep -qx '  - ra (rex Work : main rex001)'`.
  - `"rex: no session file here: skipped, says so"`: a line starting `  - nofile (rex Work : main rex004) — ` containing `(2.1.309)`, and no row 311.
  - `"rex: Claude is the pane's program: no shell to relaunch in"` (rex005, no row 321).
  - `"rex: shell zsh -ic is skipped"` (rex006 line contains `zsh -ic claude`, no row 331).
  - `"rex: zsh, tmux, unreadable and non-terminal panes not listed"`: `rex002|rex003|rex007` not in `$out`, and `block:rex008` not in `$FAKE/rex-calls`.
  - `"rex: issuer found through the ppid chain, goes last"`: `This session: in the snapshot, goes last`, `row 341` column 13 is `1`, and it is the last `pane` row.
  - `"rex: every call starts with --autostart=false and names its pane"`: every line of `rex-calls` starts with `--autostart=false `, no `MISSING`.
  - `"rex down: only ls is called"`: `reset_world; out=$(ra)` leaves exactly one line in `rex-calls`, `--autostart=false ls --json`.

- [ ] **Step 3: Write the failing launch tests.** `rex_world`: the rex101 Claude above (session `Personal`) plus `hc_claude` (core up). `t=$(date -r "$(cat "$FAKE/now")" +%H%M%S); w=kit-update-restart-$t`.
  - `"caller in a Rex pane, core up: worker is a Rex tab with PATH, LANG and TMUX_TMPDIR"`: `out=$(unset ${!LC_*}; REX_BLOCK=block:rex101 LANG=th_TH.UTF-8 TMUX_TMPDIR=$FAKE/tt ra)`; `rex-calls` has the line `--autostart=false run -s block:rex101 --focus=false --keep-open --label $w -c $KU_DIR -- env PATH=$PATH LANG=th_TH.UTF-8 TMUX_TMPDIR=$FAKE/tt bash $here/restart-worker.sh $(state)`; the state header says `mux	rex`; no `run ` in `hc-calls`, no `new-session` in `tmux-calls`; `$out` has the line `Worker: $w (a tab in Rex session Personal · stop: Ctrl-C there, or close the tab)`.
  - `"REX_BLOCK inside tmux: worker in tmux"`: `REX_BLOCK=block:rex101 TMUX="$FAKE/sock,1,0" ra` → a tmux `new-session`, no `run ` in `rex-calls`.
  - `"REX_BLOCK while Rex is down: worker in hc"`: `touch "$FAKE/rex-down"`, then `REX_BLOCK=block:rex101 ra` → `hc run`, no Rex row.
  - `"rex run fails: says so, lock released"`: `touch "$FAKE/fail-launch"` → `Could not start the worker: rex run failed. Nothing was restarted.` and no `$LOCK`.

- [ ] **Step 4: Run and see them fail.** `bash plugins/kit-update/scripts/restart-all.test.sh 2>&1 | grep -E '^FAIL|passed|failed'` → the new checks and the changed no-server check FAIL; the rest ok.

- [ ] **Step 5: Implement in `restart-all.sh`.**
  - `entry`: a third case for `rex`, giving `NAME (rex LABEL ${PANE: -6})`.
  - A Rex block after hc, walking `rex_call ls --json` → `block ls -s S --json` (terminal blocks only, `creator_name == "com.superlogical.terminal"`) → `block call -s S -b B process`, with the same jq and `\x1f` reading as `reload-all.sh`. Set `have_rex=1` when `ls` succeeds. Remember the caller's session label (`my_label`) when `B == $REX_BLOCK`. A failing `block ls` or `process` call: go on silently (nothing says the pane runs Claude). Keep only foreground names that are a version number or `claude`. Then, in this order, skip with `skip "$shown" ...`: not `is_claude` → `the program in front is not a Claude Code of this config (<name>)`; foreground pid equals `child.pid` → `Claude is the pane's program: no shell to relaunch in`; `shell_ok` fails on the args of Claude's ppid → `its shell is not an interactive bash or zsh (<args>)`. Otherwise `add rex "$B" "$label" "$P" "<ppid>" '' "<folder of foreground.cwd, or claude>"`.
  - No-server check: none of `have_tmux`, `have_hc`, `have_rex` → `No tmux, herdr-core or Rex server — restart each Claude Code session yourself.`
  - Mux: `TMUX` set → tmux; else `REX_BLOCK` set and `have_rex` → rex; else `have_hc` → hc; else tmux. Build `wenv` (PATH, LANG, every `LC_*` with a value, TMUX_TMPDIR) before the branches; hc and rex both use it.
  - Rex launch: `run_detached rex_call run -s "$REX_BLOCK" --focus=false --keep-open --label "$worker" -c "$KU_DIR" -- env "${wenv[@]}" bash "$here/restart-worker.sh" "$st" || fail "rex run failed"`. No search for a free name: Rex labels may repeat.
  - Report: `Worker: $worker (a tab in Rex session ${my_label:-?} · stop: Ctrl-C there, or close the tab)`.
  - Header comment: add the Rex line to step 2 (the foreground of a terminal block, when it has a session file here and its parent is an interactive bash or zsh; Rex is asked only with autostart off) and to step 3 (a Rex tab when run from a Rex pane).

- [ ] **Step 6: Run the whole test.** Same command → `all passed`.

- [ ] **Step 7: Commit.**
```bash
git add plugins/kit-update/scripts/restart-all.sh plugins/kit-update/scripts/restart-all.test.sh
git commit -m "kit-update 0.5.0: snapshot Claude sessions in Rex, worker as a Rex tab"
```

### Task 2: The worker restarts Rex panes

**Files:**
- Modify: `plugins/kit-update/scripts/restart-lib.sh` (after `hc_term`)
- Modify: `plugins/kit-update/scripts/restart-worker.sh` (header; state reading `:77-91`; owner `:52-53`; `identity_ok`; `pane_sendable`; `not_scrolled`; `send_request`; `exit_pane`; `relaunch`)
- Test: `plugins/kit-update/scripts/restart-all.test.sh` (fake `rex`, `fake_exit`, `wworld`, `wpane`, worker section)

**Interfaces:**
- Consumes: Task 1's state row, `mux rex` header, and fake `rex`.
- Produces:
  - `rex_term B` in `restart-lib.sh`: from `rex_call block call -s B -b B program_status`. Exit 0 = live, printing the root record's state (the first record without `id`; empty when none); exit 3 = gone (no such block); anything else (no server, another error, an answer jq can't read) = unknown, return 2.
  - `rex_type B TEXT`: `rex_call send -s B -b B TEXT` then, only if that succeeded, `rex_call send-key -s B -b B enter`; stdout of both dropped; returns the first failure.
  - In the worker, `HC_STATUS` becomes `MUX_STATUS` (the hc or Rex status word read by `identity_ok` this tick).

- [ ] **Step 1: Extend the fakes.** Fake `rex` adds: `block call ... program_status` → exit 3 with `$FAKE/rex-gone-B`, exit 1 with `$FAKE/rex-statusfail-B`, else `$FAKE/rex-status-B` or `{"records":[]}`; `capture -s S -b B --format=vt` → exit 3 with `rex-gone-B`, else `$FAKE/screen-B` or `❯ `; `send -s S -b B TEXT` → exit 3 with `rex-gone-B`, exit 1 with `$FAKE/rex-sendfail-B`, else logs `B TEXT` to `$FAKE/sent-rex` and appends TEXT to `$FAKE/typed-B`; `send-key -s S -b B enter` → exit 3 with `rex-gone-B`, exit 1 with `$FAKE/rex-keyfail-B`, else logs `B <enter>`, takes and removes `typed-B`, and when `$FAKE/claude-B` exists delivers it exactly like the fake hc's `send` (a request → `prompted-B`, `asked-B`, `react`; `/exit` → `fake_exit`; else `fake_run`). `fake_exit`: a pane with a `rex-status` file gets `{"records":[]}` there. `wworld rex` writes `mux	rex`. `wpane block:*`: mux `rex`, label `Work`, removes `$FAKE/rex-down`, writes `rex-status-<pane>` `{"records":[{"state":"done"}]}`.

- [ ] **Step 2: Write the failing tests.** `B=block:rex001`; shown `alpha (rex Work rex001)`; handoff name `alpha-block_rex001`.
  - `"rex_term: live with the root record's state, gone on exit 3, unknown otherwise"`: records `[{"id":"sub/1","state":"working"},{"state":"done"}]` → prints `done`, status 0; `rex-gone` → 1; `rex-down` → 2; `{"records":` → 2.
  - `"rex_type: Enter only after the text went in"`: with `rex-sendfail`, status non-zero and no `<enter>` in `sent-rex`.
  - `"rex full restart: request then Enter, handoff, /exit, relaunch typed into its shell, Summary restarted"`: `wworld rex; wpane $B 101 alpha; rw`. `sent-rex` holds, in this order, `$B [kit-update restart $n]$REQ`, `$B <enter>`, `$B /exit`, `$B <enter>`, `$B $(relaunch_of alpha alpha-block_rex001)`, `$B <enter>`; the new claude's argv is `claude --name alpha <start file>`; `restarted 'alpha (rex Work rex001)'`; every `rex-calls` line starts with `--autostart=false ` and none is `MISSING`.
  - With `held`: `"rex working: no keys until it is done"` (status `working`, hook writes `done`, WHY `busy`); `"rex blocked: no keys until answered"` (`blocked`, WHY `waiting on a question`); `"rex half-typed prompt: no keys until empty"` (`screen-$B` = `❯ half typed`, hook removes it, WHY `prompt not empty or not found`).
  - `"rex pane gone (block not found): gone, no keys"`: `touch rex-gone-$B` → `skipped 'alpha (rex Work rex001)' gone`, no `sent-rex`.
  - `"Rex does not answer: waits, not gone"`: `rex-down` from the start (after `wpane`), hook removes it at T0+20 → `ask_at $B` is T0+20, log has `waiting: Rex does not answer`, restarted.
  - `"rex pane closed after /exit: gone, no relaunch keys, command logged"`: hook `((now == T0 + 30)) && touch "$FAKE/rex-gone-$B"` → skipped `gone`, log `gone: its terminal closed after /exit` and `relaunch it yourself: ...`, no `claude --name` line in `sent-rex`.
  - `"Rex stops after /exit, shell alive: relaunch failed, command logged"`: hook at T0+30 touches `rex-down` → skipped `relaunch failed`, log `relaunch it yourself`, no `claude --name` line in `sent-rex`.
  - `"rex Enter fails: request not submitted, no more keys"`: `rex-keyfail-$B` → skipped `request not submitted`; `sent-rex` is exactly one line, the request.
  - `"owner (rex): the worker's REX_BLOCK"`: as the hc owner test, with `wworld rex` and `REX_BLOCK=block:w9` → owner `TOK <pid> block:w9` + the `cmd` line.

- [ ] **Step 3: Run and see them fail.** Test command → the new checks FAIL.

- [ ] **Step 4: Implement.** `restart-lib.sh`: `rex_term`, `rex_type` as above. `restart-worker.sh`:
  - Reading rows: for `rex`, `SNAME=${name:-${cwd##*/}}` and `SHOWN="$SNAME (rex $label ${pane: -6})"`.
  - Owner: `me=${REX_BLOCK:-?}` when `WMUX` is `rex`.
  - `identity_ok`: for `rex`, `rex_term` the way hc uses `hc_term` (0 → `MUX_STATUS`, 1 → gone, else `why "$i" "Rex does not answer"; return 2`).
  - `pane_sendable`: `rex` → `rex_state "$p" "$p" "${MUX_STATUS[i]}"`.
  - `not_scrolled`: only tmux is checked (Rex scrolls in the app).
  - `send_request`, `exit_pane`, and the typed relaunch in `relaunch`: `rex` → `run_detached rex_type "$p" "<text>"`.
  - `relaunch`'s gone check: a Rex pane whose `rex_term` says 1 ends as `gone` like hc (same messages).
  - Header: "Pane" below is a tmux pane, an hc terminal or a Rex pane; note the Rex specifics in one line each where hc's are noted.

- [ ] **Step 5: Run the whole test.** → `all passed`. Also `bash plugins/kit-update/scripts/reload-all.test.sh` and `hc-screen.test.sh` → all passed.

- [ ] **Step 6: Commit.**
```bash
git add plugins/kit-update/scripts/restart-lib.sh plugins/kit-update/scripts/restart-worker.sh plugins/kit-update/scripts/restart-all.test.sh
git commit -m "kit-update 0.5.0: restart Claude sessions in Rex panes"
```

### Task 3: Docs and version

**Files:** `plugins/kit-update/.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`, `plugins/kit-update/commands/restart.md`, `README.md` (the `/kit-update:restart` bullets), `CLAUDE.md` (restart test line), `plugins/kit-update/scripts/restart-all.test.sh` (header list of fake files).

- [ ] **Step 1: Edit.**
  - `plugin.json`: `"version": "0.5.0"`; in both descriptions (`plugin.json` and the kit-update entry of `marketplace.json`) `ใน tmux หรือ herdr-core` becomes `ใน tmux, herdr-core หรือ Rex`.
  - `commands/restart.md`: the description and the two places that say tmux or herdr-core name Rex too (`no tmux, herdr-core or Rex server`; `Do not type into any tmux pane, herdr-core terminal or Rex pane yourself`).
  - README: drop `(ยังไม่รองรับ Rex)`; the worker bullet adds the Rex tab (`kit-update-restart-<เวลา>` in the Rex session it was run from, when run from Rex); the `Summary` bullet says a Rex worker tab stays open until closed; the stop bullet says Ctrl-C in the tab or closing it; a requirements bullet for Rex like herdr-core's (Claude run from bash or zsh in a Rex pane, this machine's server only, only while it is running, never started for you); the last bullet says no tmux, herdr-core or Rex server.
  - `CLAUDE.md`: the restart test line says a fake tmux, hc and rex and lists `KIT_UPDATE_REX_BIN`; update the `~52 s` with the time Step 2 measures.
  - Test header: the new `$FAKE` files (`rex-*`, `sent-rex`, `typed-*`) one line each, as the existing ones.
- [ ] **Step 2: Verify.** `claude plugin validate ./plugins/kit-update` passes; `time bash plugins/kit-update/scripts/restart-all.test.sh` ends `all passed`; `grep -rn 'ยังไม่รองรับ Rex' README.md` finds nothing; `grep -nE 'rex_call (kill|window close|block close)' plugins/kit-update/scripts/*.sh` finds nothing; `git diff main --stat` touches only `plugins/kit-update`, `.claude-plugin/marketplace.json`, `README.md`, `CLAUDE.md`, `docs/superpowers`. The website needs no change: the restart sentence in `phimee-and-kit-website/src/components/Tools.astro` names no multiplexer (check it still does not).
- [ ] **Step 3: Commit.** `git commit -am "kit-update 0.5.0: docs for restart in Rex"`

### Task 4: Live check in a throwaway Rex session (controller, not a subagent)

Never run `restart-all.sh` itself here: it would restart every real session. This drives the worker on one throwaway pane only.

- [ ] **Step 1:** `test ! -e ~/.claude/kit-update/restart.lock` (no restart running). `rex new kit-update-live --cwd <this repo> --json` → session S, its terminal block B; type `claude --name ku-live` + Enter; wait until its root `program_status` is `idle`.
- [ ] **Step 2:** Make the lock dir with owner `starting LIVE`, and `state.LIVE` with the header (`config`, empty `socket`, `mux rex`) and one row built from B's `process` and the session file, the way `restart-all.sh` would. Start the worker as `restart-all.sh` would: `rex run -s B --focus=false --keep-open --label kit-update-restart-live -c ~/.claude/kit-update -- env PATH="$PATH" bash <scripts>/restart-worker.sh <state.LIVE>`.
- [ ] **Step 3:** Wait for `Summary  restarted: 1 · skipped: 0` in `~/.claude/kit-update/restart.log`; B's new foreground Claude is a child of the same shell, its session file is named `ku-live`, its first prompt starts with `[kit-update restart] handoff จาก session ก่อน restart`; the lock dir is gone.
- [ ] **Step 4:** `/exit` the new Claude, `rex kill S`, delete the `ku-live` handoff files the run wrote under `~/.claude/kit-update/handoffs/`. Report the result to Kit.
