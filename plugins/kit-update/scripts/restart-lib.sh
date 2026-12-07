#!/usr/bin/env bash
# kit-update restart-lib — process, session file, transcript, herdr-core terminal and log helpers for restart.
#
# Source this file; it only defines functions (and sources pane-lib.sh). Call
# ku_paths first: the other helpers read what it sets. It creates nothing, so
# callers make $KU_DIR and $HANDOFFS themselves before logging or writing there.
#
# Other processes are read through $PS_BIN only, so tests can stand in a fake ps.
# Session files (<config>/sessions/<pid>.json) are Claude Code's internal state,
# not documented: pid, sessionId, name, version, status, statusUpdatedAt, kind,
# procStart (the process start in UTC, in ps lstart form) and cwd.

source "$(dirname "${BASH_SOURCE[0]}")/pane-lib.sh"

# Set the paths and binaries. The KIT_UPDATE_* overrides are for testing.
ku_paths() {
  CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  KU_DIR="$CFG/kit-update"
  LOCK="$KU_DIR/restart.lock"
  LOG="$KU_DIR/restart.log"
  HANDOFFS="$KU_DIR/handoffs"
  TMUX_BIN="${KIT_UPDATE_TMUX_BIN:-tmux}"
  PS_BIN="${KIT_UPDATE_PS_BIN:-ps}"
}

ku_now() { if [[ -n "${KIT_UPDATE_CLOCK_BIN:-}" ]]; then "$KIT_UPDATE_CLOCK_BIN"; else date +%s; fi; }
# In braces: when a signal to the group ends the sleep, bash's notice of it ("Hangup: 1") goes to /dev/null too.
ku_nap() { { "${KIT_UPDATE_SLEEP_BIN:-sleep}" "$1"; } 2>/dev/null; }

# Append "YYYY-MM-DD HH:MM:SS  LABEL — MESSAGE" to $LOG, then echo it.
ku_log() {
  local line
  line="$(date '+%Y-%m-%d %H:%M:%S')  $1 — $2"
  printf '%s\n' "$line" >>"$LOG"
  printf '%s\n' "$line"
}

# "PID PPID PGID TPGID TTY <lstart: 5 words> ARGS", or return 1 when PID is gone.
# TZ=UTC because procStart in session files is UTC.
proc_row() {
  local row
  row=$(TZ=UTC LC_ALL=C "$PS_BIN" -o pid=,ppid=,pgid=,tpgid=,tty=,lstart=,args= -p "$1" 2>/dev/null) \
    && [[ -n "$row" ]] && printf '%s\n' "$row"
}

# One field of proc_row: ppid | pgid | tpgid | tty | start (lstart, single-spaced) | args.
proc_field() {
  local row pid ppid pgid tpgid tty w1 w2 w3 w4 w5 args start
  row=$(proc_row "$1") || return 1
  read -r pid ppid pgid tpgid tty w1 w2 w3 w4 w5 args <<<"$row"
  start="$w1 $w2 $w3 $w4 $w5"
  case "$2" in
    ppid | pgid | tpgid | tty | start | args) printf '%s\n' "${!2}" ;;
    *) return 2 ;;
  esac
}

proc_alive() { proc_row "$1" >/dev/null; }

# Its process group owns the terminal (pgid = tpgid): not suspended or in the background.
# Both come from one ps row, so they describe the same moment.
proc_foreground() {
  local p pp g t
  read -r p pp g t _ <<<"$(proc_row "$1")"
  [[ -n "$g" && "$g" == "$t" ]]
}

# "PID ARGS" for each direct child of PID.
proc_children() {
  local pid ppid args
  "$PS_BIN" -A -o pid=,ppid=,args= 2>/dev/null | while read -r pid ppid args; do
    if [[ "$ppid" == "$1" ]]; then printf '%s %s\n' "$pid" "$args"; fi
  done
}

# 0 when ARGS is bash or zsh (basename of argv[0], leading - of a login shell dropped)
# with options only, none of them holding a c (-c, -lc, -ic run a command; an operand is
# a script): a shell that is still there to type into after Claude exits.
shell_ok() {
  local IFS=$' \t\n' a w
  read -ra a <<<"$1"
  w=${a[0]:-}; w=${w#-}; w=${w##*/}
  [[ "$w" == bash || "$w" == zsh ]] || return 1
  for w in "${a[@]:1}"; do
    [[ "$w" == -* && "$w" != *c* ]] || return 1
  done
  return 0
}

# Pids of the background Bash shells of Claude PID: direct children that source a
# shell snapshot. MCP servers (npm exec ..., docker mcp gateway ...) and caffeinate don't count.
bg_shells() {
  local pid args
  proc_children "$1" | while read -r pid args; do
    if [[ "$args" == */shell-snapshots/snapshot-* ]]; then echo "$pid"; fi
  done
}

# The token in $LOCK/owner, whose first line is "starting TOKEN" (restart-all.sh, before
# the worker starts) or "TOKEN PID PANE" (the worker; a "cmd <its command line>" line follows).
lock_token() {
  local a= b=
  read -r a b _ 2>/dev/null <"$LOCK/owner"
  [[ "$a" == starting ]] && a=$b
  [[ -n "$a" ]] && echo "$a"
}

# Remove $LOCK only while TOKEN owns it: a caller or worker that lost the lock must not
# remove the winner's.
lock_release() { [[ -n "$1" && "$(lock_token)" == "$1" ]] && rm -rf "${LOCK:?}"; }

# How the lock dir DIR stands, from DIR/owner and DIR's mtime (a rename keeps it):
#   running PANE  its worker's pid is alive and still runs the command in the owner file
#   starting      "starting TOKEN", or no readable owner yet (just made), under 60 s old
#   stale         anything else: the worker is gone, or it has been starting for 60 s
lock_check() {
  local l1= l2= tok= pid= pane= mt
  { read -r l1; read -r l2; } 2>/dev/null <"$1/owner"
  read -r tok pid pane <<<"$l1"
  if [[ "$tok" != starting && "$pid" =~ ^[0-9]+$ && -n "$pane" ]]; then
    [[ "$l2" == "cmd "* && "$(proc_field "$pid" args)" == "${l2#cmd }" ]] && { echo "running $pane"; return 0; }
  else
    mt=$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null) # GNU, then BSD stat
    [[ -n "$mt" ]] && (($(ku_now) - mt < 60)) && { echo starting; return 0; }
  fi
  echo stale
}

# Take over $LOCK after lock_check called it stale, and make it anew for TOKEN. The dir is
# moved aside first (one caller can move a given dir), then checked again: between the
# first check and the move, another caller may have taken it over or made a fresh one.
# A dir that is no longer stale goes back, and is never deleted. 0 when $LOCK is now ours.
lock_takeover() { # TOKEN
  local aside="$LOCK.stale.$1"
  if mv "$LOCK" "$aside" 2>/dev/null; then
    if [[ "$(lock_check "$aside")" != stale ]]; then
      # if a new $LOCK was made meanwhile, mv puts this one inside it: take it out, leave it aside
      mv "$aside" "$LOCK" 2>/dev/null && [[ -d "$LOCK/${aside##*/}" ]] && mv "$LOCK/${aside##*/}" "$aside"
      return 1
    fi
    rm -rf "${aside:?}"
  fi
  mkdir "$LOCK" 2>/dev/null
}

sf_path() { printf '%s\n' "$CFG/sessions/$1.json"; }
sf_get() { jq -r ".$2 // empty" "$(sf_path "$1")" 2>/dev/null; }

# The pid whose session file has sessionId SID, whose process is alive and started at
# procStart (a stale file's pid may have been reused). Empty when none (status 1) or more
# than one (status 2).
pid_for_sid() {
  local f pid start hit=
  for f in "$CFG"/sessions/*.json; do
    start=$(jq -r --arg s "$1" 'select(.sessionId == $s) | .procStart // empty' "$f" 2>/dev/null)
    [[ -n "$start" ]] || continue
    pid=${f##*/}; pid=${pid%.json}
    [[ "$(tr -s ' ' <<<"$start")" == "$(proc_field "$pid" start)" ]] || continue
    [[ -n "$hit" ]] && return 2 # two live processes on one session
    hit=$pid
  done
  [[ -n "$hit" ]] && echo "$hit"
}

# The transcript of session SID, or empty.
transcript_for() {
  local f
  for f in "$CFG"/projects/*/"$1".jsonl; do
    [[ -f "$f" ]] && { echo "$f"; return 0; }
  done
  return 1
}

# Run jq PROGRAM over transcript FILE after byte OFFSET. Only that tail is read: a
# transcript grows to MBs and is read every 10 s. The tail comes in raw (-Rs) so PROGRAM
# can count its bytes, and PROGRAM gets:
#   entries    the JSON objects on its complete lines (a half-written last line waits for the next read)
#   is_prompt  one entry is something sent to Claude: a user string that isn't meta, or a queued_command
#   ptext      that prompt's text
transcript_jq() { # FILE OFFSET PROGRAM [JQ OPTIONS...]
  local file=$1 off=$2 prog=$3
  shift 3 # not "${@:4}": bash 3.2 joins that into one word when IFS isn't the default
  tail -c +$((off + 1)) "$file" 2>/dev/null | jq -Rs "$@" '
    def entries: [split("\n")[:-1][] | fromjson? | objects];
    def is_prompt: (.type == "user" and (.message.content | type) == "string" and (.isMeta | not))
      or (.type == "attachment" and .attachment.type == "queued_command");
    def ptext: if .type == "user" then .message.content else .attachment.prompt end;
    '"$prog"
}

# Read Claude's answer to the request "[kit-update restart NONCE] ..." in FILE after byte
# OFFSET (spec §3 step 3). IDLE is 1 when the pane is idle now. Echoes VERDICT<TAB>END_OFFSET<TAB>DETAIL:
#   no-nonce   the request isn't in the transcript
#   pending    no answer yet, or it ended but the pane isn't idle yet (more of it may come)
#   stale      something else got in (a prompt, another message, an interrupt), or the request was queued
#   not-ready  Claude answered NOT-READY; DETAIL is its reason
#   handoff    a usable handoff; the answer's text is written to OUT
#   invalid    no handoff; DETAIL says why
# END_OFFSET is where the complete lines read end.
# The checks run in the spec's order. The answer is Claude's entries from the request to the
# end of the first message whose stop_reason isn't tool_use (one message spans several entries).
# shortcut: an OFFSET inside a multibyte character skews END_OFFSET (jq reads the cut bytes
# as U+FFFD). Callers pass line starts (the file size while idle, or an END_OFFSET); count
# the bytes outside jq if that changes.
answer_state() { # FILE OFFSET NONCE IDLE OUT
  local line
  transcript_jq "$1" "$2" '
    def has_tool: .message.stop_reason == "tool_use" or any(.message.content[]?; .type == "tool_use");
    def interrupt: .type == "user" and (.message.content | type) == "array"
      and any(.message.content[]; .type == "text" and (.text | startswith("[Request interrupted by user")));
    ($off + utf8bytelength - (split("\n") | last // "" | utf8bytelength)) as $end
    | entries as $e
    # a long request is stored wrapped: "\n\n<pasted_content id=\"5444\">\n[kit-update restart ..."
    | ([$e | to_entries[] | select(.value | is_prompt and (ptext | strings
        | sub("^\\s*<pasted_content id=\"[^\"]*\">\\s*"; "") | startswith($tag))) | .key] | first) as $n
    | if $n == null then ["no-nonce", ""]
      elif $e[$n].type == "attachment" then ["stale", "request queued"]
      else $e[$n + 1:] as $a
        | ([$a | to_entries[] | select(.value.type == "assistant") | .key] | first // ($a | length)) as $c1
        | [$a[] | select(.type == "assistant")] as $c
        | ([$c | to_entries[] | select(.value.message.stop_reason != "tool_use") | .key] | first) as $k
        | (if $k == null then $c else $c[:$k] + [$c[$k:][] | select(.message.id == $c[$k].message.id)] end) as $ans
        | (if $k == null then [] else [$c[$k + 1:][] | select(.message.id != $c[$k].message.id)] end) as $later
        | ($ans | map(.message.content[]? | select(.type == "text") | .text) | join("\n")) as $text
        | ($text | sub("^[\\s*`]+"; "")) as $bare
        | (["เป้าหมาย", "ทำเสร็จ", "ค้าง", "ตัดสินใจ", "ไฟล์", "ขั้นต่อไป"]
          | map(select(. as $h | $text | contains($h) | not))) as $missing
        # start-of-session task notifications come queued right after the first prompt, before the answer
        | if any($a | to_entries[]; (.value | is_prompt)
            and (.value.attachment.commandMode == "task-notification" and .key < $c1 | not))
          then ["stale", "prompt after the request"]
        elif any($ans[]; has_tool) then ["invalid", "tool call"]
        elif any($c[]; .message.stop_reason == null) or any($a[]; interrupt) then ["stale", "interrupted"]
        elif $k == null then ["pending", ""]
        elif $later != [] then ["stale", "message after the answer"]
        elif $idle != "1" then ["pending", ""]
        elif any($ans[]; .message.model == "<synthetic>" or .isApiErrorMessage) then ["invalid", "api error"]
        elif $c[$k].message.stop_reason != "end_turn" then ["invalid", "stop_reason \($c[$k].message.stop_reason)"]
        elif $bare | startswith("NOT-READY") then
          ["not-ready", ($bare | ltrimstr("NOT-READY") | sub("^[\\s:*`]+"; "") | gsub("\\s+"; " ") | sub(" $"; ""))]
        elif $missing == [] then ["handoff", "", $text]
        else ["invalid", "missing headings: \($missing | join(", "))"]
        end
      end
    | "\(.[0])\t\($end)\t\(.[1])", (.[2] // empty)
  ' --argjson off "$2" --arg tag "[kit-update restart $3]" --arg idle "$4" -r | {
    IFS= read -r line
    printf '%s\n' "$line"
    if [[ "$line" == handoff$'\t'* ]]; then cat >"$5"; fi
  }
}

# 0 when, after byte OFFSET of FILE, something was sent to Claude or Claude wrote anything.
activity_after() { # FILE OFFSET
  transcript_jq "$1" "$2" 'any(entries[]; is_prompt or .type == "assistant")' -e >/dev/null
}

# Terminal T as herdr-core sees it (hc get): 0 while it is live, its status word on stdout (empty when it has
# none); 1 when it is gone (no such terminal, or its program finished); 2 when that is unknown (hc failed, or an
# answer that does not read, or herdr-core is down: hc would start one), which is no proof that it is gone.
hc_term() {
  local j s
  hc_up || return 2
  j=$(hc_call get "$1" --json 2>/dev/null)
  case $? in
    0) ;;
    3) return 1 ;;
    *) return 2 ;;
  esac
  s=$(jq -r '.state + " " + (.status.state // "")' <<<"$j" 2>/dev/null) || return 2
  case $s in
    "live "*) printf '%s\n' "${s#live }" ;;
    "finished "*) return 1 ;;
    *) return 2 ;;
  esac
}

# Rex pane B (its block id names its session too) as Rex sees it (block call program_status): 0 while the block is
# there, the state of Claude's own status report on stdout (the root record, the one without an id; empty when it has
# none); 1 when it is gone (no such block); 2 when that is unknown (no server, another error, or an answer that does not
# read), which is no proof that it is gone.
rex_term() {
  local j
  j=$(rex_call block call -s "$1" -b "$1" program_status 2>/dev/null)
  case $? in
    0) ;;
    3) return 1 ;;
    *) return 2 ;;
  esac
  jq -er '[.records[]? | select(.id == null)][0].state // ""' <<<"$j" 2>/dev/null || return 2
}

# Type TEXT into Rex pane B, then Enter only once the text went in: Enter alone would send whatever the prompt holds.
# Replies are dropped; the status is the first failure.
rex_type() { rex_call send -s "$1" -b "$1" "$2" >/dev/null && rex_call send-key -s "$1" -b "$1" enter >/dev/null; }

# Run CMD in its own process group, so Ctrl-C or HUP sent to the worker's pane
# can't cut it halfway (then nobody knows whether its keys arrived). Its stderr goes
# to $LOG; its stdout (hc's reply) nowhere. Returns CMD's exit status. Job
# control is on only while CMD starts: left on, the foreground commands get their own
# group and Ctrl-C misses the worker's trap.
# wait's stderr is dropped: if CMD dies of a signal, bash prints "Terminated: 15 ..." there.
run_detached() {
  local p
  set -m; "$@" </dev/null >/dev/null 2>>"$LOG" & p=$!; set +m
  while kill -0 "$p" 2>/dev/null; do wait "$p" 2>/dev/null; done # a trap cuts wait short: wait again
  wait "$p" 2>/dev/null # gone now; bash still has its exit status
}
