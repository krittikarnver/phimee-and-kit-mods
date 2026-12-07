# kit-update reload in Rex Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/kit-update:reload` also types `/reload-plugins` into idle Claude Code sessions in Rex panes, next to tmux and herdr-core.

**Architecture:** A third block in `reload-all.sh`, after tmux and hc, shaped like the hc block: list Rex sessions and their terminal blocks, keep panes with Claude in front, map Claude's own status report (`program_status` root record) to busy/question, let the existing `screen_state` read a VT capture for the rest, then `rex send` + `rex send-key enter`. Two helpers (`rex_call`, `rex_state`) go in `pane-lib.sh` next to `hc_call`/`hc_state`.

**Tech Stack:** bash, jq, awk (existing `pane-lib.sh`), Rex CLI 1.0.1.

**Spec:** `docs/superpowers/specs/2026-12-07-kit-update-rex-design.md`

## Global Constraints

- Every `rex` call: `--autostart=false` as the first argument, stdin from `/dev/null`, binary `${KIT_UPDATE_REX_BIN:-rex}`.
- Every call that targets a pane names both `-s <session id>` and `-b <block id>`.
- Only this machine's Rex server (no `-S`). tmux and herdr-core behaviour unchanged.
- User-facing text (README, command docs) in Thai where the file already is; script output and comments in English, matching the file.
- Bump `plugins/kit-update/.claude-plugin/plugin.json` version 0.3.0 → 0.4.0. Commit subject `kit-update 0.4.0: ...`.
- Public repo: nothing from private repos, no machine-specific paths or names in code, tests, docs or commits.

## Review Focus

1. A test run inside a real Rex pane must never reach the real `rex` (it would type into real sessions): the test unsets `REX_BLOCK REX_SESSION REX_SERVER`, sets `KIT_UPDATE_REX_BIN`, and puts a guard `rex` first on `PATH` (Task 1 test, "the real rex is never called").
2. A `rex` call inside the `while read` loops that inherits the loop's stdin would swallow the remaining panes: the fake reads stdin when it isn't a terminal, and two sessions with reloadable panes must all be reached (Task 1 test, rex101 in the second session).
3. Rex not running: no server may be started, and the Rex side adds nothing to the report (Task 1 test, `rex-down`).
4. `$REX_BLOCK` inherited by a tmux started from a Rex pane must not make another pane "this session" (Task 1 test, REX_BLOCK inside TMUX).
5. A child status record (`id` set, for example a subagent) must not decide the pane's state; only the root record does (Task 1 test, rex001 has a `working` child and an `idle` root).

---

### Task 1: Rex in `reload-all.sh`, with docs

**Files:**
- Modify: `plugins/kit-update/scripts/pane-lib.sh` (append a `# Rex.` section after the hc helpers)
- Modify: `plugins/kit-update/scripts/reload-all.sh` (header comment, a Rex block after the hc block, the no-server message)
- Test: `plugins/kit-update/scripts/reload-all.test.sh`
- Modify: `plugins/kit-update/.claude-plugin/plugin.json` (version only), `plugins/kit-update/commands/reload.md`, `plugins/kit-update/commands/all.md`, `README.md` (kit-update section), `CLAUDE.md` (reload test line)

**Interfaces:**
- Produces (`pane-lib.sh`):
  - `rex_call ARGS...` runs `"${KIT_UPDATE_REX_BIN:-rex}" --autostart=false ARGS... </dev/null`; status is rex's.
  - `rex_state S B STATUS` echoes `busy | question | draft | idle | unreadable`. `working` → busy and `blocked` → question without reading the screen; anything else reads `rex_call capture -s S -b B --format=vt` (failure → unreadable) and returns `screen_state "$(screen_tail <<<"$raw")"`.

- [ ] **Step 1: Write the failing test**

In `reload-all.test.sh`:

1. Next to `unset HC_TERMINAL_ID TMUX TMUX_PANE`, also unset `REX_BLOCK REX_SESSION REX_SERVER`.
2. Add a fake rex, a guard, and keep Rex down for the existing sections:

```bash
cat >"$FAKE/rex" <<'EOF'
#!/usr/bin/env bash
# fake rex: logs each call to $FAKE/rex-calls; reads stdin unless it is a terminal (a call that inherits a
# `while read` loop's stdin swallows the rest of the list, as rex send does); exit 4 with $FAKE/rex-down.
# ls -> $FAKE/rex-sessions; block ls -s S -> $FAKE/rex-blocks-S; block call process -> $FAKE/rex-proc-B (none = exit 1);
# block call program_status -> $FAKE/rex-status-B (none = no records; $FAKE/rex-statusfail-B = exit 1);
# capture -> $FAKE/rex-screen-B (none = exit 1); send/send-key log "B TEXT" / "B <key>" to $FAKE/sent-rex
# ($FAKE/rex-sendfail-B = exit 1). A pane call without -s or -b logs MISSING and exits 1.
echo "$*" >>"$FAKE/rex-calls"
[[ -t 0 ]] || cat >/dev/null
[[ -f "$FAKE/rex-down" ]] && exit 4
opt() { local want=$1; shift; while (($#)); do [[ "$1" == "$want" ]] && { echo "$2"; return; }; shift; done; }
s=$(opt -s "$@") b=$(opt -b "$@")
[[ "$1" == --autostart=false ]] && shift
pane() { [[ -n "$s" && -n "$b" ]] || { echo MISSING >>"$FAKE/rex-calls"; exit 1; }; }
case "$1 $2" in
  "ls --json") cat "$FAKE/rex-sessions" ;;
  "block ls") cat "$FAKE/rex-blocks-$s" ;;
  "block call") pane
    case "${!#}" in
      process) cat "$FAKE/rex-proc-$b" 2>/dev/null ;;
      program_status) [[ -f "$FAKE/rex-statusfail-$b" ]] && exit 1
        cat "$FAKE/rex-status-$b" 2>/dev/null || echo '{"records":[]}' ;;
    esac ;;
  capture*) pane; cat "$FAKE/rex-screen-$b" 2>/dev/null ;;
  send-key*) pane; echo "$b <${!#}>" >>"$FAKE/sent-rex" ;;
  send*) pane; [[ -f "$FAKE/rex-sendfail-$b" ]] && exit 1; echo "$b ${!#}" >>"$FAKE/sent-rex" ;;
esac
EOF
```

Guard: `printf '#!/usr/bin/env bash\necho "$*" >>"$FAKE/real-rex-called"\nexit 1\n' >"$FAKE/guard/rex"`; add both to the `chmod +x` line; export `KIT_UPDATE_REX_BIN="$FAKE/rex"`; `touch "$FAKE/rex-down"` next to `touch "$FAKE/core-up"`.

3. Change the three `'No tmux or herdr-core server'` greps to `'No tmux, herdr-core or Rex server'`.
4. Before the final `real-hc-called` check, add a "Rex only" section. The tmux section left `$FAKE/panes` behind, so it is removed first; hc has no `terms` file by then and adds nothing. Every method name goes last in a `block call`, as the fake reads it from the last argument:

```bash
# Rex only
rm -f "$FAKE/panes" "$FAKE/sent" "$FAKE/rex-down" "$FAKE/rex-calls"
term=com.superlogical.terminal
printf '{"sessions":[{"session_id":"s1","label":"Work"},{"session_id":"s2","label":"Personal"}]}\n' >"$FAKE/rex-sessions"
{
  printf '{"blocks":['
  for n in 001 002 003 004 005 006 007 008 010 011 012; do printf '{"block_id":"block:rex%s","creator_name":"%s"},' "$n" "$term"; done
  printf '{"block_id":"block:rex013","creator_name":"com.superlogical.viewer"}]}\n'
} >"$FAKE/rex-blocks-s1"
printf '{"blocks":[{"block_id":"block:rex101","creator_name":"%s"},{"block_id":"block:rex102","creator_name":"%s"}]}\n' "$term" "$term" >"$FAKE/rex-blocks-s2"
proc() { printf '{"foreground":{"pid":1,"name":"%s","cwd":"/x/%s"}}\n' "$2" "$3" >"$FAKE/rex-proc-block:rex$1"; } # N NAME FOLDER
st() { printf '{"records":[{"state":"%s","app":"claude-code","effective_app":"claude-code"}]}\n' "$2" >"$FAKE/rex-status-block:rex$1"; }
proc 001 2.1.336 alpha; printf '{"records":[{"id":"sub/1","state":"working"},{"state":"idle","app":"claude-code"}]}\n' >"$FAKE/rex-status-block:rex001"
proc 002 claude hint; st 002 done
proc 003 2.1.336 busy; st 003 working
proc 004 2.1.336 ask; st 004 blocked
proc 005 2.1.336 draft; st 005 idle
proc 006 2.1.336 self; st 006 idle
proc 007 zsh shell
proc 008 2.1.336 nofile; st 008 idle
proc 010 2.1.336 spin                       # no records: the screen decides
proc 011 2.1.336 sendfail; st 011 idle; touch "$FAKE/rex-sendfail-block:rex011"
proc 012 2.1.336 err; st 012 error
proc 101 2.1.337 beta; st 101 idle
proc 102 2.1.336 mute; touch "$FAKE/rex-statusfail-block:rex102"
for n in 001 006 011 012 101; do printf '⏺ done\n\e[39m❯\xc2\xa0\n' >"$FAKE/rex-screen-block:rex$n"; done
printf '❯ Try "how does <filepath> work?"\n' >"$FAKE/rex-screen-block:rex002"
printf '❯ \n⏺ answer\n❯ half typed\n' >"$FAKE/rex-screen-block:rex005"
printf '✻ Percolating… (esc to interrupt)\n❯ \n' >"$FAKE/rex-screen-block:rex010"

out=$(REX_BLOCK=block:rex006 bash "$here/reload-all.sh")
sent=$(cat "$FAKE/sent-rex" 2>/dev/null)

! grep -q 'No tmux' <<<"$out"; check "rex only: no 'no server' message" $?
for n in 001 002 012 101; do
  grep -qx "block:rex$n /reload-plugins" <<<"$sent" && grep -qx "block:rex$n <enter>" <<<"$sent"; check "rex $n gets /reload-plugins + Enter" $?
done
for n in 003 004 005 006 007 008 010 011 013 102; do
  ! grep -q "^block:rex$n " <<<"$sent"; check "nothing sent to rex $n" $?
done
grep -q 'alpha (rex Work rex001)' <<<"$out"; check "rex pane shown by folder, session label and short id" $?
grep -q 'beta (rex Personal rex101)' <<<"$out"; check "rex second session reached (stdin not swallowed)" $?
grep -q 'busy (rex Work rex003) — busy' <<<"$out"; check "rex working is busy" $?
grep -q 'ask (rex Work rex004) — waiting on a question' <<<"$out"; check "rex blocked is a question" $?
grep -q 'draft (rex Work rex005) — prompt not empty or not found' <<<"$out"; check "rex half-typed prompt" $?
grep -q 'self (rex Work rex006) — this session' <<<"$out"; check "rex own pane" $?
grep -q 'nofile (rex Work rex008) — screen unreadable' <<<"$out"; check "rex unreadable screen" $?
grep -q 'spin (rex Work rex010) — busy' <<<"$out"; check "rex without status: the screen says busy" $?
grep -q 'sendfail (rex Work rex011) — rex send failed' <<<"$out"; check "rex send failure" $?
grep -q 'mute (rex Personal rex102) — Rex does not answer' <<<"$out"; check "rex status failure" $?
! grep -qE 'shell|rex013' <<<"$out"; check "rex non-Claude and non-terminal panes not listed" $?
! grep -q 'block:rex013' "$FAKE/rex-calls"; check "rex non-terminal block never called" $?
grep -q 'reloaded: 4 · skipped: 8' <<<"$out"; check "rex summary counts" $?
! grep -qv -- '^--autostart=false ' "$FAKE/rex-calls"; check "every rex call starts with --autostart=false (and names its pane)" $?

rm -f "$FAKE/sent-rex"
out=$(REX_BLOCK=block:rex006 TMUX=/x/tmux,1,0 bash "$here/reload-all.sh")
grep -qx 'block:rex006 /reload-plugins' "$FAKE/sent-rex" && ! grep -q 'this session' <<<"$out"; check "REX_BLOCK inside tmux is not this session" $?

rm -f "$FAKE/sent-rex" "$FAKE/rex-calls"; touch "$FAKE/rex-down"
out=$(bash "$here/reload-all.sh")
grep -q 'No tmux, herdr-core or Rex server' <<<"$out"; check "rex down: says no server" $?
[[ $(wc -l <"$FAKE/rex-calls") -eq 1 ]] && ! test -e "$FAKE/sent-rex"; check "rex down: one ls, nothing else" $?
! test -e "$FAKE/real-rex-called"; check "the real rex is never called" $?
```

(The `MISSING` line the fake writes doesn't start with `--autostart=false`, so the autostart check also catches a pane call without `-s`/`-b`.)

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash plugins/kit-update/scripts/reload-all.test.sh`
Expected: the existing tmux/hc checks still `ok` except the three renamed no-server greps; every `rex ...` check `FAIL`; last line `N failed`.

- [ ] **Step 3: Add `rex_call` and `rex_state` to `pane-lib.sh`**

As in Interfaces. One comment line each for the why: autostart (any rex command starts a server otherwise) and stdin (`rex send` reads stdin when given no text; reload calls rex inside `while read` loops).

- [ ] **Step 4: Add the Rex block to `reload-all.sh`**

After the hc block, before `if ((!found))`:

- `me_rex=; [[ -z "${TMUX:-}" ]] && me_rex=${REX_BLOCK:-}` with the same one-line why as the hc `me`.
- `if sessions=$(rex_call ls --json 2>/dev/null); then found=1; ...` Loop sessions from `jq -r '.sessions[] | [.session_id, .label] | join("\u001f")'`; per session `rex_call block ls -s "$s" --json` (failure: skip that session silently); loop blocks with `select(.creator_name == "com.superlogical.terminal") | .block_id`.
- Per block: `rex_call block call -s "$s" -b "$b" process` (failure: not listed); `front=.foreground.name // empty`; not a version number and not `claude` → not listed (same regex as tmux).
- Name: `"<foreground.cwd basename, or claude when missing> (rex <session label> ${b: -6})"`.
- `$b == $me_rex` → `this session: run /reload-plugins here yourself`.
- `rex_call block call ... program_status` failure → `Rex does not answer`; status = `[.records[]? | select(.id == null)][0].state // ""`.
- `rex_state "$s" "$b" "$status"` → the same four skip messages as hc (`busy`, `waiting on a question`, `prompt not empty or not found`, `screen unreadable`).
- `rex_call send -s "$s" -b "$b" '/reload-plugins' && rex_call send-key -s "$s" -b "$b" enter` → reloaded, else `rex send failed`.
- No-server message: `No tmux, herdr-core or Rex server — run /reload-plugins in each Claude Code session yourself.`
- Header comment: add a `rex:` list after `hc:` (lists Rex sessions and terminal panes, only when a Rex server answers with autostart off; skips working/blocked from Claude's own status report; reads the screen; same skips), add `$REX_BLOCK outside tmux` to the "this runs from" line.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `bash plugins/kit-update/scripts/reload-all.test.sh`
Expected: every line `ok`, last line `all passed`.
Run: `bash plugins/kit-update/scripts/restart-all.test.sh` (pane-lib changed; ~52 s)
Expected: `all passed`.

- [ ] **Step 6: Docs and version**

- `plugin.json`: `"version": "0.4.0"`, description unchanged.
- `commands/reload.md`: frontmatter description `... running in tmux, herdr-core or Rex`; "If there is no tmux, herdr-core or Rex server, ..."; rule "Do not retry skipped sessions or type into any tmux pane, herdr-core terminal or Rex pane yourself."
- `commands/all.md` item 4: `... in tmux, herdr-core or Rex.`
- `README.md` kit-update section: the reload bullet becomes `... ที่รันใน tmux, [herdr-core](https://herdr.dev) (แอป Herdr) หรือ [Rex](https://www.superlogical.com/rex) ...` and its parenthesis says herdr-core and Rex check the status Claude reports before the screen; the "ไม่ได้ใช้ ... ก็ทำอะไรไม่ได้" clause lists all three; the restart bullet adds `(ยังไม่รองรับ Rex)` after `tmux หรือ herdr-core`. Add one sub-point to reload or a sentence: Rex is checked only when its server is already running on this machine, never started.
- `CLAUDE.md`: the reload-all.test.sh line reads `against a fake tmux, hc and rex (..., KIT_UPDATE_REX_BIN)`.

- [ ] **Step 7: Validate and commit**

Run: `claude plugin validate ./plugins/kit-update`
Expected: passes, as on `main`.

```bash
git add plugins/kit-update README.md CLAUDE.md
git commit -m "kit-update 0.4.0: reload Claude sessions in Rex too"
```

### Task 2: Website line

Separate repo: `phimee-and-kit-website` (read its `CLAUDE.md`). Branch `kit-update-rex` from `main`.

**Files:**
- Modify: `src/components/Tools.astro` (the kit-update `<ToolItem>`: `ใน tmux หรือ herdr-core` → `ใน tmux, herdr-core หรือ Rex`)

The mod count and `Base.astro` description don't change (no mod added or renamed).

- [ ] **Step 1: Edit the line, then run** `pnpm run format && pnpm run check && pnpm run build`
Expected: all three succeed.

- [ ] **Step 2: Commit**

```bash
git add src/components/Tools.astro
git commit -m "Tools: kit-update reload also reaches Rex"
```

### After both tasks

Ask Kit before pushing either branch or opening PRs. Before pushing (both repos are public), read `git diff main...` for anything private. After both PRs merge, bump both submodule pointers in the workspace root.
