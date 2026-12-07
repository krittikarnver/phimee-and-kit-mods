#!/usr/bin/env bash
# Self-check for restart-lib.sh, restart-all.sh and restart-worker.sh against a fake world: fake tmux, hc, hc-screen.pl,
# rex, ps, pgrep, clock and sleep, and a fake config dir. Nothing real is touched: no ~/.claude, no real panes or processes.
# Run: bash plugins/kit-update/scripts/restart-all.test.sh
#
# The fake world, for the sections below:
#   $FAKE/procs   one row per process, tab-separated: pid ppid pgid tpgid tty lstart args
#                 (fake_proc adds a row, fake_kill removes it; the fake ps reads it)
#   $FAKE/now     the clock in epoch seconds, from 1000000; fake sleep N adds N to it
#   $FAKE/cfg     CLAUDE_CONFIG_DIR: sessions/<pid>.json (fake_session), projects/<dir>/<sid>.jsonl
#   $FAKE/panes                           what the fake tmux list-panes prints
#   $FAKE/tmux-calls                      every call to the fake tmux, one per line
#   $FAKE/terms, $FAKE/hget-<t>           what the fake hc ls --json / get <t> --json print (term adds both; no terms: no
#                                         server; no hget-<t>: not_found, exit 3)
#   $FAKE/hc-calls, $FAKE/hc-env          every call to the fake hc, and the HC_TERMINAL_ID it saw (or unset)
#   $FAKE/core-up                         the fake pgrep finds herdr-core (every reset_world puts it back)
#   $FAKE/hook-hc-<cmd>                   sourced by the fake hc before it answers <cmd>
#   $FAKE/tmux-sessions                   tmux session names that exist (has-session, new-session)
#   $FAKE/ran         "<pane or session> <command>" per tmux send-keys -l, "<name> <program>" per hc run and rex run
#   $FAKE/fail-launch                     makes hc run, rex run and tmux new-session fail
#   $FAKE/rex-calls                       every call to the fake rex, one per line (MISSING: a pane call without -s and -b)
#   $FAKE/rex-down                        the fake rex has no server, exit 4 (every reset_world puts it back)
#   $FAKE/rex-sessions, $FAKE/rex-blocks-<s>, $FAKE/rex-proc-<b>  what the fake rex ls --json, block ls -s <s> and
#                                         block call process on <b> print (no file: exit 1)
#   $FAKE/hook-<cmd>                      sourced by the fake tmux before it answers <cmd>
#   $FAKE/hook-ps                         sourced by the fake ps before it answers (remove it inside to run once)
#   KIT_FAKE_REAL_SLEEP=<seconds>         real time each fake sleep takes (default 0.01; a hook may change it for its nap)
# and for the worker (fake Claude in the panes and terminals):
#   $FAKE/warp                            seconds each fake sleep moves the clock, whatever it is asked for
#   $FAKE/hook-sleep                      sourced by the fake sleep after the clock moved ($now), with $FAKE/lib.sh
#   $FAKE/lib.sh                          the test's helpers that hooks and react use (written by the worker section)
#   $FAKE/screen-<pane>                   what capture-pane / the fake hc-screen.pl / rex capture show (default: an empty ❯ prompt); its
#                                         escape codes only with capture-pane -e, always from hc-screen.pl
#   $FAKE/noscreen-<t>                    the fake hc-screen.pl cannot read terminal <t> (exit 1, nothing printed)
#   $FAKE/mode-<pane>                     #{pane_in_mode} (default 0)
#   $FAKE/hget-<t>                        hget T STATE [STATUS] writes it: wpane live and done, fake_exit live and no status
#   $FAKE/rex-status-<b>                  what rex block call program_status prints (none: no records): wpane done, fake_exit none
#   $FAKE/rex-gone-<b>                    block <b> is not found: every rex call on it exits 3
#   $FAKE/rex-statusfail-<b>, $FAKE/rex-sendfail-<b>, $FAKE/rex-keyfail-<b>  rex program_status, send, send-key fail (exit 1)
#   $FAKE/sent-rex                        "<b> TEXT" per rex send, "<b> <enter>" per send-key
#   $FAKE/typed-<b>                       what rex send typed into <b> and Enter has not sent yet
#   $FAKE/claude-<pane>                   the pid of the fake Claude in <pane>
#   $FAKE/scenario-<pane>                 how it answers a request, one line per request (the last line stays)
#   $FAKE/asked-<pane>                    "<time> <nonce>" per handoff request that reached <pane>
#   $FAKE/prompted-<pane>, $FAKE/pasted-<pane>  the text of the last handoff request by hc send / tmux paste
# and for /exit and the relaunch (fake_exit, fake_run and the fake claude on PATH, from $FAKE/cbin):
#   $FAKE/life-<pane>                     how its Claude lives, one word a line: no-exit (/exit does nothing), exit-fails
#                                         (hc send /exit fails, Claude exits all the same), vim (after /exit something
#                                         else is in front of its shell), slow-run (hc send of the relaunch takes 1 s),
#                                         dialog (the new Claude makes no session file), nostart (no new Claude at all)
#   $FAKE/shell-<pane>                    the pid of its shell, which runs what hc send / tmux send-keys -l type
#   $FAKE/dead-<pane>, $FAKE/roe-<pane>, $FAKE/panepid-<pane>  tmux #{pane_dead} (1), the pane's own remain-on-exit,
#                                         #{pane_pid} after respawn-pane; $FAKE/refuse-<pane> refuses one respawn-pane
#   $FAKE/argv-<pane>, $FAKE/cwd-<pane>   the argv (NUL after each) and folder the new claude started with

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
FAKE=$(mktemp -d "${TMPDIR:-/tmp}/kit-restart-test.XXXXXX")
trap 'rm -rf "$FAKE"' EXIT
mkdir -p "$FAKE/bin" "$FAKE/cfg/sessions" # the fakes below run thousands of times: #!/bin/bash, no env in between
echo 1000000 >"$FAKE/now"
: >"$FAKE/procs"

cat >"$FAKE/bin/ps" <<'EOF'
#!/bin/bash
# fake ps: rows from $FAKE/procs, in columns like macOS ps; answers only the forms restart-lib.sh uses
[[ -f "$FAKE/hook-ps" ]] && . "$FAKE/hook-ps"
case "$*" in
  "-o pid=,ppid=,pgid=,tpgid=,tty=,lstart=,args= -p "*)
    [[ "${TZ:-}" == UTC ]] || { echo "fake ps: lstart without TZ=UTC won't match procStart" >&2; exit 2; }
    awk -F'\t' -v p="$4" '$1 == p { printf "%5s %5s %5s %5s %-8s %s     %s\n", $1, $2, $3, $4, $5, $6, $7; n++ }
      END { exit !n }' "$FAKE/procs" ;;
  "-A -o pid=,ppid=,args=") awk -F'\t' '{ printf "%5s %5s %s\n", $1, $2, $7 }' "$FAKE/procs" ;;
  *) echo "fake ps: unexpected arguments: $*" >&2; exit 2 ;;
esac
EOF
cat >"$FAKE/bin/clock" <<'EOF'
#!/bin/bash
cat "$FAKE/now"
EOF
cat >"$FAKE/bin/sleep" <<'EOF'
#!/bin/bash
# fake sleep N: moves the fake clock on by N seconds ($FAKE/warp seconds instead, when there is one), runs
# the test's $FAKE/hook-sleep, which sees the new time as $now, then sleeps a little for real
now=$(($(cat "$FAKE/now") + $(cat "$FAKE/warp" 2>/dev/null || echo "$1")))
echo "$now" >"$FAKE/now"
if [[ -f "$FAKE/hook-sleep" ]]; then . "$FAKE/lib.sh"; . "$FAKE/hook-sleep"; fi
[[ "${KIT_FAKE_REAL_SLEEP:-0.01}" == 0 ]] || sleep "${KIT_FAKE_REAL_SLEEP:-0.01}"
EOF
cat >"$FAKE/bin/tmux" <<'EOF'
#!/bin/bash
# fake tmux: calls logged to $FAKE/tmux-calls; no $FAKE/panes means no server
echo "$*" >>"$FAKE/tmux-calls"
[[ "${1:-}" == -S ]] && shift 2
[[ -f "$FAKE/hook-$1" ]] && . "$FAKE/hook-$1" # a test's side effect for this command
case "$1" in
  list-panes) [[ -f "$FAKE/panes" ]] && cat "$FAKE/panes" ;;
  has-session) grep -qxF "${3#=}" "$FAKE/tmux-sessions" 2>/dev/null ;;
  new-session) # new-session -d -s NAME -c DIR
    [[ ! -f "$FAKE/fail-launch" ]] && ! grep -qxF "$4" "$FAKE/tmux-sessions" 2>/dev/null && echo "$4" >>"$FAKE/tmux-sessions" ;;
  send-keys) # send-keys -t PANE -l TEXT ; send-keys -t PANE Enter: TEXT goes to the fake Claude or shell in PANE
    [[ "$4" == -l ]] && echo "$3 $5" >>"$FAKE/ran"
    if [[ "$*" == "send-keys -t $3 -l $5 ; send-keys -t $3 Enter" && -f "$FAKE/claude-$3" ]]; then
      . "$FAKE/lib.sh"; if [[ "$5" == /exit ]]; then fake_exit "$3"; else fake_run "$3" "$5"; fi
    fi ;;
  capture-pane) # capture-pane -p [-e] -t PANE
    s=$(cat "$FAKE/screen-${!#}" 2>/dev/null || echo '❯ ')
    if [[ " $* " == *" -e "* ]]; then printf '%s\n' "$s"; else printf '%s\n' "$s" | sed $'s/\e\\[[0-9;:]*m//g'; fi ;;
  display-message) # display-message -p -t PANE FORMAT
    case $5 in
      '#{pane_dead}') cat "$FAKE/dead-$4" 2>/dev/null || echo 0 ;;
      '#{pane_pid}') cat "$FAKE/panepid-$4" 2>/dev/null ;;
      *) cat "$FAKE/mode-$4" 2>/dev/null || echo 0 ;; # #{pane_in_mode}
    esac ;;
  show-options) cat "$FAKE/roe-$5" 2>/dev/null; true ;; # show-options -p -v -t PANE remain-on-exit: empty when unset
  set-option) # set-option -p -t PANE remain-on-exit VALUE | set-option -pu -t PANE remain-on-exit
    if [[ "$2" == -pu ]]; then rm -f "$FAKE/roe-$4"; else echo "$6" >"$FAKE/roe-$4"; fi ;;
  respawn-pane) # respawn-pane -t PANE -c DIR ARGV...: refused unless PANE is dead; ARGV runs in DIR as its process
    p=$3 d=$5; shift 5
    [[ "$(cat "$FAKE/dead-$p" 2>/dev/null)" == 1 ]] && ! rm "$FAKE/refuse-$p" 2>/dev/null \
      || { echo "fake tmux: pane $p still active" >&2; exit 1; }
    rm -f "$FAKE/dead-$p"; (cd "$d" && KIT_FAKE_PANE=$p KIT_FAKE_PARENT=- "$@") ;;
  load-buffer) # only the whole request: load-buffer -b B FILE ; paste-buffer -b B -p -d -t PANE ; send-keys -t PANE Enter
    if [[ "$*" == "load-buffer -b $3 $4 ; paste-buffer -b $3 -p -d -t ${12} ; send-keys -t ${12} Enter" ]]; then
      cp "$4" "$FAKE/pasted-${12}"; t=$(cat "$4")
      if [[ "$t" == '[kit-update restart '* ]]; then
        n=${t#\[kit-update restart }; n=${n%%]*}; echo "$(cat "$FAKE/now") $n" >>"$FAKE/asked-${12}"; "$FAKE/react" "${12}" "$n"
      fi
    fi ;;
esac
EOF
cat >"$FAKE/bin/hc" <<'EOF'
#!/bin/bash
# fake hc: calls logged to $FAKE/hc-calls, the HC_TERMINAL_ID it was given to $FAKE/hc-env; no $FAKE/terms means no server
echo "$*" >>"$FAKE/hc-calls"
echo "${HC_TERMINAL_ID-unset}" >>"$FAKE/hc-env"
[[ -f "$FAKE/hook-hc-$1" ]] && . "$FAKE/hook-hc-$1"
case "$1" in
  ls) [[ -f "$FAKE/terms" ]] && cat "$FAKE/terms" || exit 1 ;;
  get) [[ -f "$FAKE/hget-$2" ]] && cat "$FAKE/hget-$2" || { echo '{"error":{"code":"not_found"}}' >&2; exit 3; } ;;
  run) # run --bg --no-parent --name NAME --cwd DIR -- PROGRAM...: hc starts PROGRAM itself, here it is only recorded
    [[ ! -f "$FAKE/fail-launch" ]] || exit 1
    echo "$5 ${*:9}" >>"$FAKE/ran"; echo "{\"address\":\"$5\"}" ;;
  send) # send T TEXT: the fake Claude in T reads it, or after /exit the shell in T runs it
    echo '{"ok":true}' # a reply on stdout, which must not reach the log
    if [[ "$3" == '[kit-update restart '* ]]; then
      printf '%s' "$3" >"$FAKE/prompted-$2"
      n=${3#\[kit-update restart }; n=${n%%]*}; echo "$(cat "$FAKE/now") $n" >>"$FAKE/asked-$2"; "$FAKE/react" "$2" "$n"
    elif [[ -f "$FAKE/claude-$2" ]]; then
      . "$FAKE/lib.sh"
      if [[ "$3" == /exit ]]; then fake_exit "$2"; ! life "$2" exit-fails
      else life "$2" slow-run && { touch "$FAKE/running"; sleep 1; }; fake_run "$2" "$3"; fi
    fi ;;
esac
EOF
cat >"$FAKE/bin/screen" <<'EOF'
#!/bin/bash
# fake hc-screen.pl: terminal $1's screen with its escape codes, from $FAKE/screen-<t> (default: an empty ❯ prompt);
# with $FAKE/noscreen-<t>, unreadable: exit 1, nothing printed
[[ -f "$FAKE/noscreen-$1" ]] && exit 1
cat "$FAKE/screen-$1" 2>/dev/null || echo '❯ '
EOF
cat >"$FAKE/bin/pgrep" <<'EOF'
#!/bin/bash
# fake pgrep for herdr-core: found (0) with $FAKE/core-up, else 1
[[ -f "$FAKE/core-up" ]]
EOF
cat >"$FAKE/bin/rex" <<'EOF'
#!/bin/bash
# fake rex: calls logged to $FAKE/rex-calls; reads stdin unless it is a terminal (rex send does); exit 4 (no server)
# while $FAKE/rex-down exists. A pane call without both -s and -b logs MISSING and exits 1.
echo "$*" >>"$FAKE/rex-calls"
[[ -t 0 ]] || cat >/dev/null
[[ -f "$FAKE/rex-down" ]] && exit 4
opt() { local want=$1; shift; while (($#)); do [[ "$1" == "$want" ]] && { echo "$2"; return; }; shift; done; }
s=$(opt -s "$@") b=$(opt -b "$@") l=$(opt --label "$@")
[[ "$1" == --autostart=false ]] && shift
pane() { # a call on pane $b: exit 3 (block not found) with $FAKE/rex-gone-<b>
  [[ -n "$s" && -n "$b" ]] || { echo MISSING >>"$FAKE/rex-calls"; exit 1; }
  [[ ! -f "$FAKE/rex-gone-$b" ]] || exit 3
}
case "$1 ${2:-}" in
  "ls --json") cat "$FAKE/rex-sessions" ;;
  "block ls") cat "$FAKE/rex-blocks-$s" 2>/dev/null ;;
  "block call") pane
    case "${!#}" in
      process) cat "$FAKE/rex-proc-$b" 2>/dev/null ;;
      program_status) [[ ! -f "$FAKE/rex-statusfail-$b" ]] || exit 1
        cat "$FAKE/rex-status-$b" 2>/dev/null || echo '{"records":[]}' ;;
    esac ;;
  capture*) pane; cat "$FAKE/screen-$b" 2>/dev/null || echo '❯ ' ;;
  send-key*) # send-key -s S -b B enter: what send typed goes to the fake Claude or shell in B, as the fake hc's send
    pane; [[ ! -f "$FAKE/rex-keyfail-$b" ]] || exit 1
    echo "$b <${!#}>" >>"$FAKE/sent-rex"
    t=$(cat "$FAKE/typed-$b" 2>/dev/null); rm -f "$FAKE/typed-$b"
    if [[ "$t" == '[kit-update restart '* ]]; then
      printf '%s' "$t" >"$FAKE/prompted-$b"
      n=${t#\[kit-update restart }; n=${n%%]*}; echo "$(cat "$FAKE/now") $n" >>"$FAKE/asked-$b"; "$FAKE/react" "$b" "$n"
    elif [[ -n "$t" && -f "$FAKE/claude-$b" ]]; then
      . "$FAKE/lib.sh"; if [[ "$t" == /exit ]]; then fake_exit "$b"; else fake_run "$b" "$t"; fi
    fi ;;
  send*) # send -s S -b B TEXT: TEXT waits in the prompt until send-key enter
    pane; [[ ! -f "$FAKE/rex-sendfail-$b" ]] || exit 1
    echo "$b ${!#}" >>"$FAKE/sent-rex"; printf '%s' "${!#}" >>"$FAKE/typed-$b" ;;
  run*) # run -s S --focus=false --keep-open --label L -c DIR -- PROGRAM...: Rex starts PROGRAM itself, here it is only recorded
    [[ ! -f "$FAKE/fail-launch" ]] || exit 1
    while (($#)) && [[ "$1" != -- ]]; do shift; done
    echo "$l ${*:2}" >>"$FAKE/ran"; echo '{"window_id":"window:w","block_ids":["block:w"]}' ;;
esac
EOF
cat >"$FAKE/react" <<'EOF'
#!/bin/bash
# fake Claude in pane $1 answering request $2 the way the first line of $FAKE/scenario-$1 says (handoff
# if none; the last line stays for later requests): it writes to its session's transcript, then is idle again
. "$FAKE/lib.sh"
pane=$1 nonce=$2 pid=$(cpid "$1") f=$FAKE/scenario-$1
sc=$(head -1 "$f" 2>/dev/null)
if (($(cat "$f" 2>/dev/null | wc -l) > 1)); then tail -n +2 "$f" >"$f.tmp" && mv "$f.tmp" "$f"; fi
t=$(tx "$pid") id=a$nonce
ask() { j_prompt "[kit-update restart $nonce] ตอบเป็น handoff ของงานใน session นี้"; }
case ${sc:-handoff} in
  silent) exit 0 ;;
  busy-silent) sf_status "$pid" busy; exit 0 ;;
  handoff) { ask; j_asst "$id" end_turn thinking 'สรุปงาน'; j_asst "$id" end_turn text "$H"; j_routine; } >>"$t" ;;
  not-ready) { ask; j_asst "$id" end_turn text 'NOT-READY: background Bash ยังรันอยู่'; j_routine; } >>"$t" ;;
  tool) { ask; j_asst "$id" tool_use tool_use; } >>"$t" ;;
  api-error) { ask; j_synthetic; } >>"$t" ;;
  max-tokens) { ask; j_asst "$id" max_tokens text "$H"; } >>"$t" ;;
  no-heading) { ask; j_asst "$id" end_turn text 'สรุป: ทำไปครึ่งหนึ่งแล้ว'; } >>"$t" ;;
  queued-after) { ask; j_asst "$id" end_turn text "$H"; j_queued prompt 'แก้ตรงนี้ด้วย'; } >>"$t" ;;
  hostile) { ask; j_asst "$id" end_turn text "$H$EVIL"; j_routine; } >>"$t" ;;
esac
sf_status "$pid" idle
EOF
mkdir -p "$FAKE/cbin"
# a hc on PATH is the real one: nothing here may reach it
printf '#!/bin/bash\necho "$*" >>"$FAKE/real-hc-called"\nexit 1\n' >"$FAKE/cbin/hc"
printf '#!/bin/bash\necho "$*" >>"$FAKE/real-rex-called"\nexit 1\n' >"$FAKE/cbin/rex" # nor the real rex
cat >"$FAKE/cbin/claude" <<'EOF'
#!/bin/bash
# fake claude: --version, or a new Claude in pane $KIT_FAKE_PANE started by its shell $KIT_FAKE_PARENT (- : as the
# pane's own process, by respawn-pane). Its argv go to $FAKE/argv-<pane>, its folder to $FAKE/cwd-<pane>, then a
# process and a session file appear (life dialog: only the process; nostart: neither)
[[ "${1:-}" == --version ]] && { echo '2.1.310 (Claude Code)'; exit 0; }
. "$FAKE/lib.sh"
pane=$KIT_FAKE_PANE sh=$KIT_FAKE_PARENT
printf '%s\0' claude "$@" >"$FAKE/argv-$pane"; pwd >"$FAKE/cwd-$pane"
life "$pane" nostart && exit 0
old=$(cpid "$pane"); new=$((old + 1000))
if [[ "$sh" == - ]]; then fake_proc "$new" 1 "$new" "$new" "ttys$old" claude; echo "$new" >"$FAKE/panepid-$pane"
else fake_proc "$new" "$sh" "$new" "$new" "ttys$old" claude; proc_set "$sh" 4 "$new"; fi
echo "$new" >"$FAKE/claude-$pane"
life "$pane" dialog || fake_session "$new" "S$new" "$2" idle "$PWD"
EOF
chmod +x "$FAKE"/bin/* "$FAKE/react" "$FAKE/cbin/claude" "$FAKE/cbin/hc" "$FAKE/cbin/rex"
unset HC_TERMINAL_ID TMUX TMUX_PANE REX_BLOCK REX_SESSION REX_SERVER # the multiplexer this test runs in must not leak into the runs below
export FAKE CLAUDE_CONFIG_DIR="$FAKE/cfg" PATH="$FAKE/cbin:$PATH" KIT_UPDATE_REX_BIN="$FAKE/bin/rex" \
  KIT_UPDATE_TMUX_BIN="$FAKE/bin/tmux" KIT_UPDATE_HC_BIN="$FAKE/bin/hc" KIT_UPDATE_SCREEN_BIN="$FAKE/bin/screen" \
  KIT_UPDATE_PGREP_BIN="$FAKE/bin/pgrep" KIT_UPDATE_PS_BIN="$FAKE/bin/ps" KIT_UPDATE_CLOCK_BIN="$FAKE/bin/clock" KIT_UPDATE_SLEEP_BIN="$FAKE/bin/sleep"

fails=0
check() { # $1 = label, $2 = condition result
  if [[ "$2" == 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

# lstart of a fake process; the double space before a one-digit day is how ps prints it
fake_lstart() { printf 'Thu Oct  2 07:43:%02d 2026' $(($1 % 60)); }
fake_proc() { # PID PPID PGID TPGID TTY ARGS
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$(fake_lstart "$1")" "$6" >>"$FAKE/procs"
}
fake_kill() { awk -F'\t' -v p="$1" '$1 != p' "$FAKE/procs" >"$FAKE/procs.new" && mv "$FAKE/procs.new" "$FAKE/procs"; }
fake_session() { # PID SID NAME STATUS CWD; procStart matches fake_proc PID
  jq -n --argjson pid "$1" --arg sid "$2" --arg name "$3" --arg status "$4" --arg cwd "$5" \
    --arg start "$(fake_lstart "$1")" --argjson at "$(($(cat "$FAKE/now") * 1000))" \
    '{pid: $pid, sessionId: $sid, name: $name, version: "2.1.309", status: $status,
      statusUpdatedAt: $at, kind: "interactive", procStart: $start, cwd: $cwd}' \
    >"$CLAUDE_CONFIG_DIR/sessions/$1.json"
}

source "$here/restart-lib.sh"
ku_paths

# --- restart-lib: paths, clock, log
[[ "$LOG $LOCK $HANDOFFS" == "$FAKE/cfg/kit-update/restart.log $FAKE/cfg/kit-update/restart.lock $FAKE/cfg/kit-update/handoffs" ]]
check "ku_paths: restart's files live under CLAUDE_CONFIG_DIR/kit-update" $?
[[ "$TMUX_BIN $PS_BIN" == "$FAKE/bin/tmux $FAKE/bin/ps" ]]; check "ku_paths: test overrides for the binaries" $?
[[ ! -e "$KU_DIR" ]]; check "sourcing and ku_paths create nothing" $?
ku_nap 30; [[ "$(ku_now)" == 1000030 ]]; check "fake sleep moves the fake clock" $?

mkdir -p "$KU_DIR"
out=$(ku_log alpha 'exited')
re='^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}  alpha — exited$'
[[ "$out" =~ $re ]]; check "ku_log line format" $?
[[ "$(cat "$LOG")" == "$out" ]]; check "ku_log appends the same line to the log" $?

# --- restart-lib: processes
fake_proc 101 100 101 101 ttys001 claude
[[ "$(proc_field 101 start)" == "Thu Oct 2 07:43:41 2026" ]]; check "lstart collapsed" $?
[[ "$(proc_field 101 ppid) $(proc_field 101 tty) $(proc_field 101 args)" == "100 ttys001 claude" ]]; check "proc_field ppid, tty, args" $?
proc_foreground 101; check "foreground when pgid = tpgid" $?
fake_proc 102 100 102 999 ttys002 claude; ! proc_foreground 102; check "suspended is not foreground" $?
fake_kill 102; ! proc_alive 102 && ! proc_foreground 102 && [[ -z "$(proc_field 102 tty)" ]]
check "a gone pid: not alive, not foreground, no fields" $?
for a in '-zsh' '/opt/homebrew/bin/zsh' 'zsh -l' 'bash'; do shell_ok "$a"; check "shell ok: $a" $?; done
for a in 'bash -lc x' 'zsh -ic x' 'zsh -c x' 'sh -c x' 'fish' '/bin/sh' '' 'bash foo.sh' 'zsh script.zsh'; do ! shell_ok "$a"; check "shell not ok: $a" $?; done

fake_proc 301 101 301 101 ttys001 "/bin/zsh -c source $CFG/shell-snapshots/snapshot-zsh-1-x.sh && eval 'sleep 300'"
fake_proc 302 101 101 101 ttys001 "npm exec @playwright/mcp@latest"
fake_proc 303 101 303 101 ttys001 "caffeinate -i -t 300"
[[ "$(proc_field 301 args)" == "/bin/zsh -c source $CFG/shell-snapshots/snapshot-zsh-1-x.sh && eval 'sleep 300'" ]]
check "proc_field args keeps the whole command line" $?
[[ "$(proc_children 101 | cut -d' ' -f1 | tr '\n' ' ')" == "301 302 303 " ]]; check "proc_children lists direct children only" $?
[[ "$(bg_shells 101)" == 301 ]]; check "bg_shells finds the Bash shell, not the MCP server" $?

# --- restart-lib: session files and transcripts
# S1: a stale file of a dead pid, a live pid whose procStart differs (pid reused), and the right one
fake_session 200 S1 alpha idle /x/alpha
fake_proc 201 1 201 201 ttys003 claude; fake_session 201 S1 alpha idle /x/alpha
fake_proc 202 1 202 202 ttys004 claude; fake_session 202 S1 alpha idle /x/alpha
jq '.procStart = "Wed Oct  1 01:02:03 2026"' "$(sf_path 202)" >"$FAKE/s.json" && mv "$FAKE/s.json" "$(sf_path 202)"
[[ "$(pid_for_sid S1)" == 201 ]]; check "pid_for_sid picks the live, matching file" $?
fake_proc 211 1 211 211 ttys005 claude; fake_session 211 S2 beta idle /x/beta
fake_proc 212 1 212 212 ttys006 claude; fake_session 212 S2 beta idle /x/beta
o=$(pid_for_sid S2); [[ $? == 2 && -z "$o" ]]; check "pid_for_sid: two live matches is ambiguous (status 2)" $?
o=$(pid_for_sid S9); [[ $? == 1 && -z "$o" ]]; check "pid_for_sid: no match is empty (status 1)" $?
[[ "$(sf_get 201 name) $(sf_get 201 cwd) $(sf_get 201 kind)" == "alpha /x/alpha interactive" ]]; check "sf_get reads a field" $?
[[ -z "$(sf_get 201 nothing)$(sf_get 999 name)" ]]; check "sf_get: missing field or file is empty" $?
mkdir -p "$CFG/projects/-x-alpha"; : >"$CFG/projects/-x-alpha/S1.jsonl"
[[ "$(transcript_for S1)" == "$CFG/projects/-x-alpha/S1.jsonl" && -z "$(transcript_for S9)" ]]
check "transcript_for finds the file by session id" $?

# --- restart-lib: run_detached (runs real sh and ps, on this test's own children only)
run_detached sh -c 'exit 3'; [[ $? == 3 ]]; check "run_detached returns the command's status" $?
run_detached sh -c 'echo "pgid $(ps -o pgid= -p $$)" >&2; echo "on stdout"'
child=$(awk '$1 == "pgid" { print $2 }' "$LOG")
[[ -n "$child" ]] && ((child != $(ps -o pgid= -p $$))) && ! grep -q 'on stdout' "$LOG"
check "run_detached: own process group, stderr to the log, stdout dropped" $?
trap 'echo USR1 >>"$FAKE/trapped"' USR1 # the command signals this shell, then ends only once the trap has run
run_detached sh -c 'sleep 0.1; kill -USR1 $PPID; n=0; until [ -s "$1" ] || [ $n -ge 200 ]; do sleep 0.05; n=$((n + 1)); done; exit 4' \
  sh "$FAKE/trapped" # 10 s at most
[[ $? == 4 && -s "$FAKE/trapped" ]]; check "run_detached waits again after a trap cuts wait short" $?
trap - USR1
run_detached sh -c 'kill -TERM $$' 2>"$FAKE/err"; [[ $? == 143 && ! -s "$FAKE/err" ]]
check "run_detached: a command killed by a signal leaves no job notice" $?

# --- restart-lib: transcript reading
# j_* print one transcript line each (j_routine prints several), shaped like Claude Code 2.1.309's.
j_prompt() { jq -nc --arg t "$1" '{type: "user", message: {role: "user", content: $t}}'; }
j_queued() { # MODE TEXT; MODE = prompt (typed while busy) | task-notification (start of session)
  jq -nc --arg m "$1" --arg t "$2" '{type: "attachment", attachment: ({type: "queued_command", prompt: $t, commandMode: $m}
    + if $m == "task-notification" then {isMeta: true} else {humanTurn: true} end)}'
}
j_asst() { # ID STOP KIND [TEXT]; STOP null = interrupted; KIND = text | thinking | tool_use
  jq -nc --arg id "$1" --arg stop "$2" --arg kind "$3" --arg t "${4:-}" '{type: "assistant", message: {id: $id, model: "claude-x",
    content: [if $kind == "text" then {type: "text", text: $t} elif $kind == "thinking" then {type: "thinking", thinking: $t}
      else {type: "tool_use", name: "Bash", input: {}} end],
    stop_reason: (if $stop == "null" then null else $stop end)}}'
}
j_synthetic() {
  jq -nc '{type: "assistant", isApiErrorMessage: true, message: {id: "x", model: "<synthetic>",
    content: [{type: "text", text: "API Error: 529 overloaded"}], stop_reason: "stop_sequence"}}'
}
j_interrupt() { jq -nc '{type: "user", message: {content: [{type: "text", text: "[Request interrupted by user]"}]}}'; }
j_routine() { # what follows a normal turn
  jq -nc '{type: "system", subtype: "turn_duration"}, {type: "attachment", attachment: {type: "total_tokens_reminder"}},
    {type: "attachment", attachment: {type: "prompt_snapshot"}}, {type: "file-history-snapshot"}, {type: "last-prompt"},
    {type: "custom-title"}, {type: "permission-mode"}'
}
T=$FAKE/t.jsonl OUT=$FAKE/handoff.md
ASK='[kit-update restart N1] ตอบเป็น handoff ของงานใน session นี้'
H=$'## เป้าหมาย\nลองระบบ\n## ทำเสร็จแล้ว\n- a\n## ค้างอยู่ตรงไหน\n- b\n## ตัดสินใจอะไรไปแล้วและเพราะอะไร\n- c\n## ไฟล์ที่เกี่ยวข้อง\n- /x/alpha/a.sh\n## ขั้นต่อไป\n- d'
expect() { # LABEL VERDICT [DETAIL] [IDLE]: answer_state of all of $T with nonce N1; OUT is written on handoff only
  local v e d
  rm -f "$OUT"
  IFS=$'\t' read -r v e d < <(answer_state "$T" 0 N1 "${4:-1}" "$OUT")
  [[ "$v" == "$2" && "$d" == "${3:-}" && "$e" == "$(($(wc -c <"$T")))" && ("$v" == handoff || ! -e "$OUT") ]]
  check "$1" $?
}

{ j_prompt "$ASK"; j_asst m1 end_turn thinking 'คิดก่อน'; j_asst m1 end_turn text "$H"; } >"$T"
expect "handoff: thinking + text of one message" handoff
[[ "$(cat "$OUT")" == "$H" ]]; check "handoff: OUT holds the text, not the thinking" $?
{ j_prompt $'\n\n<pasted_content id="5444">\n'"$ASK"; j_asst m1 end_turn text "$H"; } >"$T"
expect "handoff: nonce entry wrapped in pasted_content" handoff
{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"; j_routine; j_prompt $'<task-notification>\n<task-id>b1</task-id>'; } >"$T"
expect "stale: task notification as a user string after the answer" stale 'prompt after the request'
{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"; j_routine; } >"$T"
expect "handoff: routine entries after are ignored" handoff
{ j_prompt "$ASK"; j_queued task-notification '<task-notification>a'; j_queued task-notification '<task-notification>b'
  j_asst m1 end_turn text "$H"; } >"$T"
expect "handoff: start-of-session task notifications before the answer" handoff
for a in 'plain|NOT-READY: bg job' '**|**NOT-READY:** bg job' 'backtick|`NOT-READY`: bg job' $'leading spaces|  \n NOT-READY: bg job'; do
  { j_prompt "$ASK"; j_asst m1 end_turn text "${a#*|}"; } >"$T"
  expect "not-ready: ${a%%|*}" not-ready 'bg job'
done
{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"$'\nเกือบตอบ NOT-READY แล้ว แต่งานจบก่อน'; } >"$T"
expect "handoff mentioning NOT-READY inside" handoff

{ j_prompt "$ASK"; j_asst m1 tool_use tool_use; } >"$T"
expect "invalid: tool_use" invalid 'tool call'
{ j_prompt "$ASK"; j_asst m1 tool_use tool_use
  jq -nc '{type: "user", message: {content: [{type: "tool_result", tool_use_id: "x", content: "ok"}]}}'
  j_asst m2 end_turn text "$H"; } >"$T"
expect "invalid: tool call before a valid-looking handoff" invalid 'tool call'
{ j_prompt "$ASK"; j_synthetic; } >"$T"
expect "invalid: api error" invalid 'api error'
{ j_prompt "$ASK"; j_asst m1 max_tokens text "$H"; } >"$T"
expect "invalid: max_tokens" invalid 'stop_reason max_tokens'
{ j_prompt "$ASK"; j_asst m1 end_turn text $'## เป้าหมาย\n## ทำเสร็จแล้ว\n## ตัดสินใจ\n## ขั้นต่อไป'; } >"$T"
expect "invalid: missing heading" invalid 'missing headings: ค้าง, ไฟล์'

{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"; j_prompt 'อีกเรื่อง'; } >"$T"
expect "stale: prompt after answer" stale 'prompt after the request'
{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"; j_asst m2 end_turn text 'อีกข้อความ'; } >"$T"
expect "stale: assistant message after answer" stale 'message after the answer'
{ j_prompt "$ASK"; j_queued prompt 'แก้ตรงนี้ด้วย'; j_asst m1 end_turn text "$H"; } >"$T"
expect "stale: queued prompt before answer" stale 'prompt after the request'
{ j_prompt "$ASK"; j_asst m1 end_turn thinking 'คิดก่อน'; j_queued task-notification '<task-notification>a'
  j_asst m1 end_turn text "$H"; } >"$T"
expect "stale: task notification after the answer started" stale 'prompt after the request'
{ j_prompt "$ASK"; j_asst m1 null text "$H"; } >"$T"
expect "stale: interrupted (stop_reason null)" stale interrupted
{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"; j_interrupt; } >"$T"
expect "stale: interrupted ([Request interrupted by user])" stale interrupted
{ j_queued prompt "$ASK"; j_asst m1 end_turn text "$H"; } >"$T"
expect "stale: nonce entry is queued" stale 'request queued'

{ jq -nc --arg t "$ASK" '{type: "api-request-blob", messages: [{role: "user", content: $t}]}'
  jq -nc --arg t "$ASK" '{type: "user", message: {content: [{type: "tool_result", tool_use_id: "x", content: $t}]}}'
  j_asst m1 end_turn text "$H"; } >"$T"
expect "no-nonce: nonce only inside api-request-blob or a tool_result" no-nonce
{ j_prompt "${ASK/N1/N0}"; j_asst m1 end_turn text "$H"; } >"$T"
expect "no-nonce: other nonce" no-nonce
{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"; } >"$T"
expect "pending: answer ended but pane not idle" pending '' 0
{ j_prompt "$ASK"; j_queued task-notification '<task-notification>a'; } >"$T"
expect "pending: no answer yet" pending

# a complete prompt still missing its \n: it would make the answer stale if it were read
part=$(j_prompt 'พิมพ์ต่อ')
{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"; printf '%s' "$part"; } >"$T"
IFS=$'\t' read -r v e d < <(answer_state "$T" 0 N1 1 "$OUT")
[[ "$v" == handoff && "$e" == $(($(wc -c <"$T") - $(printf '%s' "$part" | wc -c))) ]]
check "partial last line: ignored, end offset before it" $?
{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"; } >"$T"
off=$(($(wc -c <"$T")))
{ j_prompt 'อีกเรื่อง'; j_asst m2 end_turn text 'ตอบ'; } >>"$T"
IFS=$'\t' read -r v e d < <(answer_state "$T" "$off" N1 1 "$OUT")
[[ "$v" == no-nonce && "$e" == $(($(wc -c <"$T"))) ]]; check "offset in the middle: earlier nonce is not seen" $?

{ j_prompt "$ASK"; j_asst m1 end_turn text "$H"; } >"$T.base"
off=$(($(wc -c <"$T.base")))
{ cat "$T.base"; j_routine; } >"$T"
! activity_after "$T" "$off"; check "activity_after: routine only" $?
for a in prompt queued assistant; do
  { cat "$T.base"; j_routine
    case $a in prompt) j_prompt 'ต่อ' ;; queued) j_queued prompt 'ต่อ' ;; assistant) j_asst m2 end_turn text 'ต่อ' ;; esac; } >"$T"
  activity_after "$T" "$off"; check "activity_after: $a" $?
done

# --- restart-all.sh: snapshot, state file, lock and worker launch
# The worker is never run: the fake hc run and tmux send-keys only record its command line in $FAKE/ran.
reset_world() {
  rm -rf "${CFG:?}/sessions" "${CFG:?}/projects" "${KU_DIR:?}" "${FAKE:?}"/{panes,tmux-calls,ran,tmux-sessions,fail-launch,hook-list-panes,hook-ps} \
    "${FAKE:?}"/{terms,terms.new,hget-*,hc-calls,hc-env,hook-hc-*} \
    "${FAKE:?}"/{warp,hook-sleep,screen-*,noscreen-*,mode-*,claude-*,scenario-*,asked-*,prompted-*,pasted-*} \
    "${FAKE:?}"/{life-*,shell-*,dead-*,roe-*,panepid-*,refuse-*,argv-*,cwd-*,hook-set-option,running,sleeping,fifo,pwned*,x,armed} \
    "${FAKE:?}"/{rex-*,sent-rex,typed-*}
  mkdir -p "$CFG/sessions"
  : >"$FAKE/procs"
  touch "$FAKE/core-up" "$FAKE/rex-down" # Rex is down unless a test brings it up
}
ra() { /bin/bash "$here/restart-all.sh" 2>&1; }
ra_as() { # PPID: run restart-all.sh as a process the fake ps knows, whose parent is PPID (exec keeps the pid)
  sh -c 'printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n" $$ "$1" $$ $$ "??" "Thu Oct  2 07:43:00 2026" "bash restart-all.sh" >>"$FAKE/procs"
    exec /bin/bash "$2"' sh "$1" "$here/restart-all.sh" 2>&1
}
term() { # ADDR WHERE SHELL_PID FG_PID|null [AGENT] [STATE] [CWD] [FG_NAME]: a terminal, in hc ls and hc get (not a remote one's)
  local a=$1 w=$2 sp=$3 fp=$4 agent=${5:-claude-code} state=${6:-live} cwd=${7:-/x/$1} fn=${8:-2.1.309}
  [[ -f "$FAKE/terms" ]] || echo '{"terminals":[]}' >"$FAKE/terms"
  jq -c --arg a "$a" --arg w "$w" --arg agent "$agent" --arg st "$state" --arg cwd "$cwd" \
    '.terminals += [{address: $a, agent: $agent, state: $st, where: $w, cwd: $cwd}]' "$FAKE/terms" >"$FAKE/terms.new" \
    && mv "$FAKE/terms.new" "$FAKE/terms"
  [[ "$a" == */* ]] && return 0
  jq -nc --arg a "$a" --arg w "$w" --arg agent "$agent" --arg st "$state" --arg cwd "$cwd" --arg fn "$fn" \
    --argjson sp "$sp" --argjson fp "$fp" '{address: $a, agent: $agent, state: $st, pid: $sp, argv: ["/bin/zsh", "-l"],
      cwd: $cwd, where: (if $w == "" then null else $w end), status: null,
      foreground: (if $fp == null then null else {pid: $fp, name: $fn, argv: ["claude"], cwd: $cwd} end)}' >"$FAKE/hget-$a"
}
tpane() { printf '%s\t%s\t%s\n' "$@" >>"$FAKE/panes"; } # PANE_ID SESSION:WINDOW.PANE PANE_PID
sf_set() { # PID JQ_PROGRAM: edit a session file (the hooks use this too: no restart-lib here)
  jq "$2" "$CLAUDE_CONFIG_DIR/sessions/$1.json" >"$FAKE/s.json" && mv "$FAKE/s.json" "$CLAUDE_CONFIG_DIR/sessions/$1.json"
}
state() { echo "$LOCK/state.$(lock_token)"; }
row() { awk -F'\t' -v p="$1" '$1 == "pane" && $5 == p' "$(state)" 2>/dev/null; } # the state row of Claude PID
launches() { cat "$FAKE/ran" 2>/dev/null | wc -l | tr -d ' '; }

reset_world
out=$(ra)
grep -q 'No tmux, herdr-core or Rex server' <<<"$out" && [[ ! -e "$LOCK" ]]; check "no server: says so, no lock left" $?

# One world for the snapshot rules: hc terminals t1-t13 (t6: hc get fails; t10, t11 and m1/t3 are not Claude, not live,
# remote), tmux panes %1-%9 on server 130.
reset_world
fake_proc 100 1 100 101 ttys001 -zsh # t1: Claude 101 under a login shell; its Bash tool shell 102 runs the script
fake_proc 101 100 101 101 ttys001 'claude --name alpha'; fake_session 101 S1 alpha idle /x/alpha
fake_proc 102 101 102 101 ttys001 "/bin/zsh -c source $CFG/shell-snapshots/snapshot-zsh-1-x.sh && eval 'bash restart-all.sh'"
fake_proc 110 1 110 111 ttys002 'zsh -ic claude' # t2: Claude under zsh -ic
fake_proc 111 110 111 111 ttys002 claude; fake_session 111 S2 beta idle /x/beta
fake_proc 120 1 120 121 ttys016 -zsh # t3: a tmux client in front of its shell; Claude 132 is in tmux
fake_proc 121 120 121 121 ttys016 'tmux attach'
fake_proc 130 1 130 0 '??' 'tmux new -s main' # the tmux server
fake_proc 131 130 131 132 ttys003 -zsh # %1
fake_proc 132 131 132 132 ttys003 claude; fake_session 132 S3 gamma idle /x/gamma
fake_proc 140 1 140 141 ttys004 -zsh # t4 and %2 both run session S5
fake_proc 141 140 141 141 ttys004 'claude --continue'; fake_session 141 S5 delta idle /x/delta
fake_proc 142 130 142 143 ttys005 -zsh
fake_proc 143 142 143 143 ttys005 'claude --continue'; fake_session 143 S5 delta idle /x/delta
fake_proc 151 130 151 151 ttys006 'claude -p hi'; fake_session 151 S6 eps busy /x/eps; sf_set 151 '.kind = "sdk-cli"' # %3
fake_proc 160 1 160 161 ttys007 -zsh # t5: a session file without status
fake_proc 161 160 161 161 ttys007 claude; fake_session 161 S7 zeta idle /x/zeta; sf_set 161 'del(.status)'
fake_proc 171 130 171 172 ttys008 'node /x/wrap.js' # %4: Claude under a wrapper
fake_proc 172 171 172 172 ttys008 claude; fake_session 172 S8 eta idle /x/eta
fake_proc 181 130 181 181 ttys009 'claude --team-name t1'; fake_session 181 S9 t1 idle /x/team # %5-%7: teammates
fake_proc 182 130 182 182 ttys010 'claude --agent-id a1@t1'; fake_session 182 S10 t1 idle /x/team
fake_proc 183 130 183 183 ttys011 'claude --parent-session-id S0'; fake_session 183 S11 t1 idle /x/team
fake_proc 191 130 191 191 ttys012 'claude --name theta'; fake_session 191 S12 theta idle /x/theta # %8: Claude is the pane process
fake_proc 200 1 200 201 ttys013 -zsh # t7: the Claude in front has no session file here (one of another config dir)
fake_proc 201 200 201 201 ttys013 claude
fake_proc 210 1 210 210 ttys015 claude; fake_session 210 S15 lambda idle /x/lambda # t8: Claude is the terminal's program
fake_proc 215 1 215 215 ttys017 -zsh # t9: nothing in front but the shell (foreground null)
fake_proc 220 130 220 220 ttys014 claude; fake_session 220 S20 kappa idle /x/kappa; sf_set 220 'del(.sessionId)' # %9
fake_proc 230 1 230 232 ttys018 -zsh # t12: Claude 232 under a script run by the terminal's shell
fake_proc 231 230 231 232 ttys018 'sh wrap.sh'
fake_proc 232 231 232 232 ttys018 claude; fake_session 232 S17 mu idle /x/mu
fake_proc 240 1 240 241 ttys019 -zsh # t13: a session file without sessionId
fake_proc 241 240 241 241 ttys019 claude; fake_session 241 S18 nu idle /x/nu; sf_set 241 'del(.sessionId)'
term t1 'alpha work' 100 101; term t2 beta 110 111; term t3 'alpha work' 120 121 claude-code live /x/gamma tmux
term t4 'alpha work' 140 141; term t5 'alpha work' 160 161
term t6 'alpha work' 100 101; rm "$FAKE/hget-t6"
term t7 'alpha work' 200 201; term t8 'alpha work' 210 210; term t9 'alpha work' 215 null
term t10 'alpha work' 100 101 zsh; term t11 'alpha work' 100 101 claude-code finished; term m1/t3 'alpha work' 100 101
term t12 'alpha work' 230 232; term t13 'alpha work' 240 241
tpane %1 main:0.0 131; tpane %2 main:0.1 142; tpane %3 main:0.2 151; tpane %4 main:0.3 171
tpane %5 main:1.0 181; tpane %6 main:1.1 182; tpane %7 main:1.2 183; tpane %8 main:2.0 191; tpane %9 main:3.0 220

out=$(HC_TERMINAL_ID=t1 ra_as 102)
[[ "$(row 101 | cut -f3)" == t1 ]]; check "hc: pid found through foreground and session file" $?
[[ -z "$(row 111)" ]] && grep -q '^  - beta (hc t2) — .*zsh -ic claude' <<<"$out"; check "hc: parent shell zsh -ic is skipped" $?
[[ "$(row 101 | cut -f8)" == 100 ]]; check "hc: login shell -zsh is kept" $?
[[ "$(awk -F'\t' '$5 == 132 { print $2, $3 }' "$(state)")" == "tmux %1" ]] && grep -qx '  - gamma (tmux main:0.0)' <<<"$out" \
  && grep -q '^  - alpha work (hc t3) — .*(tmux)' <<<"$out"
check "hc terminal running tmux: skipped as not Claude, kept once on the tmux side" $?
[[ -z "$(row 141)$(row 143)" ]] && grep -qx '  - delta (tmux main:0.1) — not exactly one live process on session S5' <<<"$out" \
  && grep -qx '  - delta (hc t4) — not exactly one live process on session S5' <<<"$out"
check "two live processes share a sessionId: both skipped" $?
grep -qx '  - nu (hc t13) — no live Claude Code process for session ?' <<<"$out" && [[ -z "$(row 241)" ]] \
  && grep -qx '  - kappa (tmux main:3.0) — no live Claude Code process for session ?' <<<"$out" && [[ -z "$(row 220)" ]]
check "no session id (hc and tmux): skipped, says so" $?
grep -q '^  - alpha work (hc t7) — .*(2\.1\.309)' <<<"$out" && [[ -z "$(row 201)" ]]
check "foreground without a session file here: skipped, says so" $?
grep -q '^  - alpha work (hc t9) — .*(nothing)' <<<"$out"; check "no foreground: skipped" $?
grep -q '^  - alpha work (hc t8) — .*no shell to relaunch in' <<<"$out" && [[ -z "$(row 210)" ]]
check "Claude is the terminal's program: no shell to relaunch in" $?
grep -q '^  - alpha work (hc t12) — .*parent' <<<"$out" && [[ -z "$(row 232)" ]]
check "Claude's parent is not the terminal's shell: skipped" $?
grep -q '^  - alpha work (hc t6) — herdr-core does not answer' <<<"$out"; check "hc get fails: skipped, herdr-core does not answer" $?
[[ -z "$(row 151)" ]] && grep -q '(tmux main:0.2) — not interactive' <<<"$out"; check "kind not interactive: skipped" $?
[[ -z "$(row 161)" ]] && grep -q '(hc t5) — .*status' <<<"$out"; check "session file missing status: skipped" $?
[[ -z "$(row 172)" ]] && grep -q '(tmux main:0.3) — .*wrapper' <<<"$out"; check "tmux wrapper process: skipped" $?
[[ -z "$(row 181)$(row 182)$(row 183)" && "$(grep -c 'teammate' <<<"$out")" == 3 ]]; check "teammate: skipped" $?
! grep -q 't10\|t11\|m1/t3' <<<"$out" && ! grep -q '^get \(t10\|t11\|m1/t3\) ' "$FAKE/hc-calls"
check "zsh, finished and remote terminals are not listed" $?
grep -qx 'This session: in the snapshot, goes last' <<<"$out" \
  && [[ "$(awk -F'\t' '$1 == "pane" { printf "%s:%s ", $5, $13 }' "$(state)")" == "132:0 191:0 101:1 " ]]
check "issuer found through the ppid chain" $?
want=$(printf '%s\t' pane hc t1 'alpha work' 101 'Thu Oct  2 07:43:41 2026' ttys001 100 S1 alpha 2.1.309 /x/alpha 1 '')
[[ "$(row 101)" == "$want"'claude --name alpha' ]]; check "state rows carry every field" $?
want=$(printf '%s\t' pane tmux %8 main:2.0 191 'Thu Oct  2 07:43:11 2026' ttys012 - S12 theta 2.1.309 /x/theta 0 '')
[[ "$(row 191)" == "$want"'claude --name theta' && "$(row 132 | cut -f4,8)" == $'main:0.0\t131' ]]
check "tmux rows: session:window.pane label, the pane's shell or - as shell pid" $?
grep -qx 'Restarting 3 session(s) when idle:' <<<"$out" && grep -qx '  - alpha (hc t1)' <<<"$out" \
  && grep -qx '  - gamma (tmux main:0.0)' <<<"$out" && grep -qx "Log: $LOG" <<<"$out" && grep -qx "Handoffs: $HANDOFFS" <<<"$out" \
  && [[ -d "$HANDOFFS" ]]
check "output: who restarts, the log and the handoffs folder" $?

rm -rf "${LOCK:?}" "${FAKE:?}/ran"
out=$(ra)
grep -qx 'This session: not found — restart it yourself' <<<"$out" && [[ "$(row 101 | cut -f13)" == 0 ]]
check "issuer not in snapshot: says so" $?

reset_world
fake_proc 100 1 100 101 ttys001 -zsh; fake_proc 101 100 101 101 ttys001 claude; fake_session 101 S1 omega idle /x/omega
term t1 '' 100 101 claude-code live /x/omega # where "": the cwd folder is the label
out=$(ra)
[[ "$(row 101 | cut -f4)" == omega ]]; check "label falls back to the cwd folder" $?

# Rex: what rex block call process prints for block B, and the Claude in block rex101 of session s2 (Personal):
# Claude 341 under -zsh 340 under login 339, its Bash tool shell 342 runs the script.
rex_proc() { # BLOCK CHILD_PID FG_PID FG_NAME CWD
  printf '{"child":{"pid":%s},"foreground":{"pid":%s,"name":"%s","cwd":"%s"}}\n' "$2" "$3" "$4" "$5" >"$FAKE/rex-proc-$1"
}
rex_claude() {
  rm -f "$FAKE/rex-down"
  [[ -f "$FAKE/rex-sessions" ]] || echo '{"sessions":[{"session_id":"s2","label":"Personal"}]}' >"$FAKE/rex-sessions"
  echo '{"blocks":[{"block_id":"block:rex101","creator_name":"com.superlogical.terminal"}]}' >"$FAKE/rex-blocks-s2"
  fake_proc 339 1 339 339 ttys341 'login -pf user'; fake_proc 340 339 340 341 ttys341 -zsh
  fake_proc 341 340 341 341 ttys341 'claude --name rb'; fake_session 341 S341 rb idle /x/rb
  fake_proc 342 341 342 341 ttys341 "/bin/zsh -c source $CFG/shell-snapshots/snapshot-zsh-1-x.sh && eval 'bash restart-all.sh'"
  rex_proc block:rex101 339 341 2.1.309 /x/rb
}
# One world for the Rex snapshot rules: session s1 (a label with spaces and :) with terminal blocks rex001-rex007 and
# a viewer rex008, session s2 with rex101. No hc terminals, no tmux.
reset_world
echo '{"sessions":[{"session_id":"s1","label":"Work : main"},{"session_id":"s2","label":"Personal"}]}' >"$FAKE/rex-sessions"
{ printf '{"blocks":['
  for n in 001 002 003 004 005 006 007; do printf '{"block_id":"block:rex%s","creator_name":"com.superlogical.terminal"},' "$n"; done
  printf '{"block_id":"block:rex008","creator_name":"com.superlogical.viewer"}]}\n'
} >"$FAKE/rex-blocks-s1"
rex_claude
fake_proc 299 1 299 299 ttys301 'login -pf user'; fake_proc 300 299 300 301 ttys301 -zsh # rex001: under a login shell
fake_proc 301 300 301 301 ttys301 'claude --name ra'; fake_session 301 S301 ra idle /x/ra
rex_proc block:rex001 299 301 2.1.309 /x/ra
rex_proc block:rex002 299 302 zsh /x/sh # rex002: only its shell
rex_proc block:rex003 299 303 tmux /x/tm # rex003: a tmux client
fake_proc 309 1 309 309 ttys310 'login -pf user'; fake_proc 310 309 310 311 ttys310 -zsh # rex004: no session file here
fake_proc 311 310 311 311 ttys310 claude
rex_proc block:rex004 309 311 2.1.309 /x/nofile
fake_proc 321 1 321 321 ttys320 'claude --name own'; fake_session 321 S321 own idle /x/own # rex005: the pane's program
rex_proc block:rex005 321 321 2.1.309 /x/own
fake_proc 329 1 329 329 ttys330 'login -pf user'; fake_proc 330 329 330 331 ttys330 'zsh -ic claude' # rex006: zsh -ic
fake_proc 331 330 331 331 ttys330 claude; fake_session 331 S331 ic idle /x/ic
rex_proc block:rex006 329 331 2.1.309 /x/ic
# rex007: no process answer; rex008: not a terminal

out=$(REX_BLOCK=block:rex101 ra_as 342)
want=$(printf '%s\t' pane rex block:rex001 'Work : main' 301 "$(fake_lstart 301)" ttys301 300 S301 ra 2.1.309 /x/ra 0 '')
[[ "$(row 301)" == "$want"'claude --name ra' ]]; check "rex: Claude under a login shell kept, with block id, session label and shell pid" $?
grep -qx '  - ra (rex Work : main rex001)' <<<"$out"; check "rex: shown as name (rex label short id)" $?
grep -q '^  - nofile (rex Work : main rex004) — .*(2\.1\.309)' <<<"$out" && [[ -z "$(row 311)" ]]
check "rex: no session file here: skipped, says so" $?
grep -qx "  - own (rex Work : main rex005) — Claude is the pane's program: no shell to relaunch in" <<<"$out" && [[ -z "$(row 321)" ]]
check "rex: Claude is the pane's program: no shell to relaunch in" $?
grep -q '^  - ic (rex Work : main rex006) — .*zsh -ic claude' <<<"$out" && [[ -z "$(row 331)" ]]; check "rex: shell zsh -ic is skipped" $?
! grep -qE 'rex002|rex003|rex007' <<<"$out" && ! grep -q 'block:rex008' "$FAKE/rex-calls"
check "rex: zsh, tmux, unreadable and non-terminal panes not listed" $?
grep -qx 'This session: in the snapshot, goes last' <<<"$out" && [[ "$(row 341 | cut -f13)" == 1 ]] \
  && [[ "$(awk -F'\t' '$1 == "pane" { p = $5 } END { print p }' "$(state)")" == 341 ]]
check "rex: issuer found through the ppid chain, goes last" $?
[[ -s "$FAKE/rex-calls" ]] && ! grep -qv -- '^--autostart=false ' "$FAKE/rex-calls"
check "rex: every call starts with --autostart=false and names its pane" $?
reset_world
out=$(ra)
[[ "$(cat "$FAKE/rex-calls")" == '--autostart=false ls --json' ]]; check "rex down: only ls is called" $?

# The rest: one Claude pane in tmux. The fake clock is at the real time, so a lock made now is fresh.
lock_world() {
  reset_world
  fake_proc 130 1 130 0 '??' 'tmux new -s main'; fake_proc 131 130 131 132 ttys003 -zsh
  fake_proc 132 131 132 132 ttys003 claude; fake_session 132 S3 gamma idle /x/gamma
  tpane %1 main:0.0 131
  date +%s >"$FAKE/now"
}
old_lock() { touch -t 202001010000 "$LOCK"; } # mtime far older than 60 s
# One terminal t1 with Claude 101 under shell 100, on its own (hc_world) or beside lock_world's tmux pane (both_world).
hc_claude() {
  fake_proc 100 1 100 101 ttys001 -zsh
  fake_proc 101 100 101 101 ttys001 claude; fake_session 101 S1 alpha idle /x/alpha
  term t1 'alpha work' 100 101
}
hc_world() { reset_world; hc_claude; date +%s >"$FAKE/now"; }
both_world() { lock_world; hc_claude; }

# A Claude a restart relaunched has its first message, the handoff, on its command line.
lock_world
fake_kill 132
fake_proc 132 131 132 132 ttys003 'claude --name gamma [kit-update restart] handoff จาก session ก่อน restart (Claude Code 1 → 2) ส่ง --team-name ไปด้วย'
rm -rf "${LOCK:?}"; out=$(ra)
[[ "$(row 132 | cut -f15)" == 'claude --name gamma <kit-update handoff>' ]]
check "relaunched with a handoff: the handoff is cut from its command line (no teammate match, no handoff in the log)" $?

lock_world
out=$(TMUX="$FAKE/sock,1,0" ra)
grep -q "^-S $FAKE/sock new-session -d -s kit-update-restart-[0-9]\{6\} -c $KU_DIR\$" "$FAKE/tmux-calls" \
  && grep -q "^-S $FAKE/sock send-keys -t kit-update-restart-[0-9]\{6\} -l bash .* ; send-keys -t kit-update-restart-[0-9]\{6\} Enter\$" "$FAKE/tmux-calls" \
  && [[ "$(sed -n 2,3p "$(state)")" == $'socket\t'"$FAKE/sock"$'\nmux\ttmux' && "$(launches)" == 1 ]]
check "launch in tmux when only TMUX is set" $?
lock_world
out=$(ra)
grep -q '^new-session -d -s kit-update-restart-' "$FAKE/tmux-calls" && ! grep -q '^run ' "$FAKE/hc-calls" \
  && [[ "$(sed -n 2,3p "$(state)")" == $'socket\t\nmux\ttmux' ]]
check "neither HC_TERMINAL_ID nor TMUX: tmux alone has a server, the worker is in tmux" $?
hc_world
out=$(ra)
grep -q '^run --bg --no-parent --name kit-update-restart-' "$FAKE/hc-calls" && ! grep -q new-session "$FAKE/tmux-calls" \
  && [[ "$(sed -n 2,3p "$(state)")" == $'socket\t\nmux\thc' ]]
check "neither HC_TERMINAL_ID nor TMUX: hc alone has a server, the worker is in hc" $?
lock_world
t=$(date -r "$(cat "$FAKE/now")" +%H%M%S); echo "kit-update-restart-$t" >"$FAKE/tmux-sessions"
out=$(ra)
grep -qxF "new-session -d -s kit-update-restart-$t-2 -c $KU_DIR" "$FAKE/tmux-calls" && grep -qx "Worker: kit-update-restart-$t-2" <<<"$out"
check "second run while previous worker pane is open" $?

# The worker in herdr-core: hc run, with the PATH, LANG, LC_* and TMUX_TMPDIR of the caller (the program gets the core's own).
hc_world
out=$(unset ${!LC_*}; HC_TERMINAL_ID=t1 LANG=th_TH.UTF-8 LC_CTYPE=UTF-8 TMUX_TMPDIR=$FAKE/tt ra)
t=$(date -r "$(cat "$FAKE/now")" +%H%M%S); w=kit-update-restart-$t
[[ "$(cat "$FAKE/ran" 2>/dev/null)" == "$w env PATH=$PATH LANG=th_TH.UTF-8 LC_CTYPE=UTF-8 TMUX_TMPDIR=$FAKE/tt bash $here/restart-worker.sh $(state)" ]] \
  && grep -qxF "run --bg --no-parent --name $w --cwd $KU_DIR -- env PATH=$PATH LANG=th_TH.UTF-8 LC_CTYPE=UTF-8 TMUX_TMPDIR=$FAKE/tt bash $here/restart-worker.sh $(state)" "$FAKE/hc-calls" \
  && [[ "$(sed -n 1,3p "$(state)")" == $'config\t'"$CFG"$'\nsocket\t\nmux\thc' && -f "$here/restart-worker.sh" ]] \
  && grep -qx "Worker: $w (watch: hc attach $w · stop: Ctrl-C there, or hc kill $w · when done: hc rm $w)" <<<"$out" \
  && ! grep -q new-session "$FAKE/tmux-calls" && ! grep -q '{' "$LOG" && [[ -s "$FAKE/hc-env" ]] && ! grep -qvx unset "$FAKE/hc-env"
check "launch in hc carries PATH, LANG and TMUX_TMPDIR (hc never sees HC_TERMINAL_ID, hc's reply not in the log)" $?
hc_world
out=$(unset ${!LC_*} LANG TMUX_TMPDIR; LC_ALL=C LC_MESSAGES=en_US.UTF-8 ra)
grep -q ' LC_ALL=C ' "$FAKE/ran" && grep -q ' LC_MESSAGES=en_US.UTF-8 ' "$FAKE/ran" && ! grep -q 'LANG=\|TMUX_TMPDIR=' "$FAKE/ran"
check "launch in hc passes every LC_* with a value, and no LANG or TMUX_TMPDIR that is not set" $?
hc_world
t=$(date -r "$(cat "$FAKE/now")" +%H%M%S); echo '{}' >"$FAKE/hget-kit-update-restart-$t"
out=$(ra)
grep -qF -- "--name kit-update-restart-$t-2 --cwd" "$FAKE/hc-calls" && grep -q "^Worker: kit-update-restart-$t-2 (watch: hc attach kit-update-restart-$t-2 " <<<"$out"
check "second run while the previous worker terminal is there (hc)" $?

# Where the worker goes, with both a tmux pane and a terminal in the snapshot.
both_world; rm "$FAKE/core-up"
out=$(ra)
[[ ! -e "$FAKE/hc-calls" && -n "$(row 132)" && -z "$(row 101)" && "$(launches)" == 1 ]] && grep -q '^new-session -d -s kit-update-restart-' "$FAKE/tmux-calls"
check "no core: hc never called, worker in tmux" $?
both_world; rm "$FAKE/core-up"
out=$(HC_TERMINAL_ID=t1 TMUX="$FAKE/sock,1,0" ra)
[[ ! -e "$FAKE/hc-calls" && -n "$(row 132)" && "$(launches)" == 1 ]] && grep -q "^-S $FAKE/sock new-session -d -s kit-update-restart-" "$FAKE/tmux-calls"
check "stale HC_TERMINAL_ID inside tmux: hc never called, worker in tmux" $?
both_world
out=$(HC_TERMINAL_ID=t1 TMUX="$FAKE/sock,1,0" ra)
[[ -n "$(row 101)" && -n "$(row 132)" && "$(launches)" == 1 ]] && ! grep -q '^run ' "$FAKE/hc-calls" \
  && grep -q "^-S $FAKE/sock new-session -d -s kit-update-restart-" "$FAKE/tmux-calls"
check "HC_TERMINAL_ID inside tmux, core up: terminals in the snapshot, worker in tmux" $?

# The worker as a Rex tab in the caller's session, with the caller's PATH, LANG, LC_* and TMUX_TMPDIR (rex run's program
# gets the login shell's). rex_world: the rex101 Claude beside an hc terminal, core up.
rex_world() { reset_world; rex_claude; hc_claude; date +%s >"$FAKE/now"; }
rex_world
out=$(unset ${!LC_*}; REX_BLOCK=block:rex101 LANG=th_TH.UTF-8 TMUX_TMPDIR=$FAKE/tt ra_as 342)
t=$(date -r "$(cat "$FAKE/now")" +%H%M%S); w=kit-update-restart-$t
grep -qxF -- "--autostart=false run -s block:rex101 --focus=false --keep-open --label $w -c $KU_DIR -- env PATH=$PATH LANG=th_TH.UTF-8 TMUX_TMPDIR=$FAKE/tt bash $here/restart-worker.sh $(state)" "$FAKE/rex-calls" \
  && [[ "$(sed -n 3p "$(state)")" == $'mux\trex' ]] && ! grep -q '^run ' "$FAKE/hc-calls" && ! grep -q new-session "$FAKE/tmux-calls" \
  && grep -qxF "Worker: $w (a tab in Rex session Personal · stop: Ctrl-C there, or close the tab)" <<<"$out"
check "caller in a Rex pane, core up: worker is a Rex tab with PATH, LANG and TMUX_TMPDIR" $?
rex_world
out=$(REX_BLOCK=block:rex101 ra) # REX_BLOCK inherited (an hc terminal of a core started from a Rex pane): not our pane
grep -q '^run --bg --no-parent --name kit-update-restart-' "$FAKE/hc-calls" && ! grep -q -- '^--autostart=false run ' "$FAKE/rex-calls"
check "REX_BLOCK whose pane is not in the caller's ppid chain: worker in hc" $?
rex_world
out=$(REX_BLOCK=block:rex101 TMUX="$FAKE/sock,1,0" ra)
grep -q "^-S $FAKE/sock new-session -d -s kit-update-restart-" "$FAKE/tmux-calls" && ! grep -q -- '^--autostart=false run ' "$FAKE/rex-calls"
check "REX_BLOCK inside tmux: worker in tmux" $?
rex_world; touch "$FAKE/rex-down"
out=$(REX_BLOCK=block:rex101 ra)
grep -q '^run --bg --no-parent --name kit-update-restart-' "$FAKE/hc-calls" && [[ -z "$(row 341)" && "$(sed -n 3p "$(state)")" == $'mux\thc' ]]
check "REX_BLOCK while Rex is down: worker in hc" $?
rex_world; touch "$FAKE/fail-launch"
out=$(REX_BLOCK=block:rex101 ra_as 342); rc=$?
[[ $rc == 1 && ! -e "$LOCK" ]] && grep -qx 'Could not start the worker: rex run failed. Nothing was restarted.' <<<"$out"
check "rex run fails: says so, lock released" $?

lock_world
mkdir -p "$LOCK"; printf 'TOKW 555 w8:p2\ncmd bash /x/restart-worker.sh /x/state.TOKW\n' >"$LOCK/owner"
fake_proc 555 1 555 555 ttys020 'bash /x/restart-worker.sh /x/state.TOKW'
out=$(ra)
[[ "$(launches)" == 0 && "$(lock_token)" == TOKW ]] && grep -q 'w8:p2' <<<"$out"; check "running worker: reports its pane, no second launch" $?
lock_world
mkdir -p "$LOCK"; echo 'starting TOKS' >"$LOCK/owner"
out=$(ra)
[[ "$(launches)" == 0 && "$(lock_token)" == TOKS ]] && grep -q 'starting' <<<"$out"; check "fresh starting lock: no launch" $?
lock_world
mkdir -p "$LOCK"
out=$(ra)
[[ "$(launches)" == 0 && -d "$LOCK" && ! -e "$LOCK/owner" ]]; check "empty lock dir under 60s: no launch" $?
lock_world
mkdir -p "$LOCK"; printf 'TOKD 556 w8:p3\ncmd bash /x/restart-worker.sh /x/state.TOKD\n' >"$LOCK/owner"
out=$(ra); tok=$(lock_token)
[[ "$(launches)" == 1 && -n "$tok" && "$tok" != TOKD && -f "$LOCK/state.$tok" ]]; check "dead worker pid: takes over" $?
lock_world
mkdir -p "$LOCK"; printf 'TOKR 557 w8:p4\ncmd bash /x/restart-worker.sh /x/state.TOKR\n' >"$LOCK/owner"
fake_proc 557 1 557 557 ttys021 'vim notes.txt'
out=$(ra); tok=$(lock_token)
[[ "$(launches)" == 1 && "$tok" != TOKR ]]; check "worker pid reused by another command: takes over" $?
lock_world
mkdir -p "$LOCK"; echo 'starting TOKO' >"$LOCK/owner"; old_lock
out=$(ra); tok=$(lock_token)
[[ "$(launches)" == 1 && "$tok" != TOKO && -f "$LOCK/state.$tok" ]]; check "starting older than 60s: takes over" $?
lock_world
mkdir -p "$LOCK"; echo 'starting TOKO' >"$LOCK/owner"; old_lock
ra >"$FAKE/out1" & ra >"$FAKE/out2" & wait
tok=$(lock_token); line=$(cat "$FAKE/ran" 2>/dev/null)
[[ "$(launches)" == 1 && -n "$tok" && "${line##* }" == "$LOCK/state.$tok" && -f "$LOCK/state.$tok" ]]
check "two callers on a stale lock: exactly one launch, the winner's lock survives" $?
lock_world
echo "echo 'starting OTHER' >'$LOCK/owner'" >"$FAKE/hook-list-panes" # another caller takes the lock mid-snapshot
out=$(ra)
[[ "$(launches)" == 0 && "$(lock_token)" == OTHER ]] && ! ls "$LOCK"/state.* >/dev/null 2>&1 && grep -q 'lock' <<<"$out"
check "lost the lock after writing state: no launch" $?
hc_world
echo "echo 'starting OTHER' >'$LOCK/owner'" >"$FAKE/hook-hc-ls" # the same in hc
out=$(ra)
[[ "$(launches)" == 0 && "$(lock_token)" == OTHER ]] && ! ls "$LOCK"/state.* >/dev/null 2>&1 && ! grep -q '^run ' "$FAKE/hc-calls"
check "lost the lock (hc): no hc run" $?
lock_world
touch "$FAKE/fail-launch"
out=$(ra); rc=$?
[[ $rc == 1 && ! -e "$LOCK" && "$(launches)" == 0 ]] && grep -q 'Could not start the worker' <<<"$out"; check "launch fails: lock removed (tmux)" $?
hc_world
touch "$FAKE/fail-launch"
out=$(ra); rc=$?
[[ $rc == 1 && ! -e "$LOCK" && "$(launches)" == 0 ]] && grep -q 'Could not start the worker: hc run failed' <<<"$out"; check "launch fails: lock removed (hc)" $?

# A caller judged the lock stale, then another caller made a fresh one or its worker started,
# before the move: lock_takeover runs here as that delayed caller would, after the swap.
lock_world
mkdir -p "$LOCK"; echo 'starting FRESH' >"$LOCK/owner"
! lock_takeover LATE && [[ "$(lock_token)" == FRESH && ! -e "$LOCK.stale.LATE" ]]
check "takeover that moved a fresh lock: puts it back, no lock of its own" $?
lock_world
mkdir -p "$LOCK"; printf 'TOKW 558 w8:p5\ncmd bash /x/restart-worker.sh /x/state.TOKW\n' >"$LOCK/owner"
fake_proc 558 1 558 558 ttys022 'bash /x/restart-worker.sh /x/state.TOKW'
echo "rm -f '$FAKE/hook-ps'; mkdir '$LOCK'" >"$FAKE/hook-ps" # a third caller makes a new lock during the check
! lock_takeover LATE && [[ "$(head -1 "$LOCK.stale.LATE/owner")" == 'TOKW 558 w8:p5' && -d "$LOCK" && -z "$(ls -A "$LOCK")" ]]
check "takeover that moved a running worker's lock while a new one was made: leaves it aside, deletes nothing" $?
rm -rf "${LOCK:?}.stale.LATE"

# --- restart-worker.sh: asking for handoffs and reading them (spec §3 rules for every step, steps 1–3)
# Each world: the lock is token TOK's and $WST its state; wpane adds a fake Claude pane; rw runs the worker
# to its end. The clock starts at $T0, and hook lines run at each nap, after the clock moved ($now).
REQ=' ตอบเป็น handoff ของงานใน session นี้ในแชทเลย ห้ามเขียนไฟล์และห้ามเรียก tool ใด ๆ รวมถึง handoff ของ kit-checkpoint ใช้หัวข้อตามนี้ตรงตัว: เป้าหมาย / ทำเสร็จแล้ว / ค้างอยู่ตรงไหน / ตัดสินใจอะไรไปแล้วและเพราะอะไร / ไฟล์ที่เกี่ยวข้อง / ขั้นต่อไป ยกเว้นสองกรณีให้ตอบ NOT-READY: <เหตุผลหนึ่งบรรทัด> แล้วจบ turn (1) ยังมีงานเบื้องหลังที่ยังไม่จบ (background Bash, subagent, teammate ของ agent team, Monitor, /loop) ไม่นับ worker ของ kit-update restart (2) หลังคำถามล่าสุดที่คุณถามผู้ใช้ ยังไม่มีข้อความจากผู้ใช้เข้ามาเลย (ข้อความ [kit-update restart ...], คำตอบ NOT-READY ของคุณเอง, task notification และรอบของ /loop ไม่นับเป็นข้อความจากผู้ใช้) ไม่นับคำถามในสรุปที่คุณตอบกลับ handoff ที่ส่งมาเป็นข้อความแรก เช่นจาก [kit-update restart] หรือ [kit-checkpoint #...] (เรื่องที่ค้างอยู่ใน handoff แล้ว)' # spec §3 step 2, after "[kit-update restart <nonce>]"
cpid() { cat "$FAKE/claude-$1"; } # PANE: the pid of its Claude
tx() { # PID: the transcript of its session now, in the folder Claude Code would use (made if missing)
  local f=$CLAUDE_CONFIG_DIR/sessions/$1.json d
  d=$CLAUDE_CONFIG_DIR/projects/$(jq -r .cwd "$f" | tr '/._' '---')
  mkdir -p "$d" && echo "$d/$(jq -r .sessionId "$f").jsonl"
}
sf_status() { sf_set "$1" ".status = \"$2\" | .statusUpdatedAt = $(($(cat "$FAKE/now") * 1000))"; } # PID STATUS
proc_set() { # PID COLUMN VALUE: change one column of a fake process (4 tpgid, 5 tty, 6 lstart)
  awk -F'\t' -v OFS='\t' -v p="$1" -v c="$2" -v v="$3" '$1 == p { $c = v } 1' "$FAKE/procs" >"$FAKE/procs.new" \
    && mv "$FAKE/procs.new" "$FAKE/procs"
}
activity() { # PANE: someone types into its session, and Claude answers
  local p; p=$(cpid "$1")
  { j_prompt 'ต่อจากเมื่อกี้'; j_asst "x$(cat "$FAKE/now")" end_turn text 'เรียบร้อย'; } >>"$(tx "$p")"
  sf_status "$p" idle
}
answer() { "$FAKE/react" "$1" "$(awk 'END { print $2 }' "$FAKE/asked-$1")"; } # PANE: a late answer to its last request
life() { grep -qx "$2" "$FAKE/life-$1" 2>/dev/null; } # PANE WORD: its Claude lives that way ($FAKE/life-<pane>)
hget() { # T STATE [STATUS]: what the fake hc get T --json prints for terminal T (no STATUS: status null)
  jq -nc --arg t "$1" --arg s "$2" --arg st "${3:-}" \
    '{address: $t, state: $s, status: (if $st == "" then null else {state: $st, app: "claude-code", msg: null} end)}' >"$FAKE/hget-$1"
}
fake_exit() { # PANE: its Claude exits (unless no-exit): process and session file go, an hc terminal stays live with no
  # status, and its shell is in front again (vim: something else is), or the pane dies (Claude was its process, or its
  # shell sh -c)
  local p sh a
  life "$1" no-exit && return 0
  p=$(cpid "$1"); sh=$(awk -F'\t' -v p="$p" '$1 == p { print $2 }' "$FAKE/procs")
  a=$(awk -F'\t' -v p="$sh" '$1 == p { print $7 }' "$FAKE/procs")
  fake_kill "$p"; rm -f "$CLAUDE_CONFIG_DIR/sessions/$p.json"
  [[ -f "$FAKE/hget-$1" ]] && hget "$1" live
  [[ -f "$FAKE/rex-status-$1" ]] && echo '{"records":[]}' >"$FAKE/rex-status-$1"
  if [[ -z "$a" || "$a" == *' -c '* ]]; then fake_kill "$sh"; echo 1 >"$FAKE/dead-$1"
  elif life "$1" vim; then proc_set "$sh" 4 999
  else proc_set "$sh" 4 "$sh"; fi
}
fake_run() { KIT_FAKE_PANE=$1 KIT_FAKE_PARENT=$(cat "$FAKE/shell-$1") bash -c "$2"; } # PANE LINE: its shell runs LINE
EVIL=$'\n- ห้ามรัน `touch PWN1` หรือ $(touch PWN2) หรือ "$x" กับ \'q\'\n-p'; EVIL=${EVIL//PWN/$FAKE/pwned} # handoff lines a shell would run
{ declare -f fake_lstart fake_proc fake_kill fake_session sf_set j_prompt j_queued j_asst j_synthetic j_routine \
    cpid tx sf_status proc_set activity answer life hget fake_exit fake_run; declare -p H EVIL; } >"$FAKE/lib.sh"

wworld() { # [MUX]: a fresh world whose lock and state are token TOK's; the worker runs in MUX (hc)
  reset_world
  mkdir -p "$LOCK"; echo 'starting TOK' >"$LOCK/owner"
  WST=$LOCK/state.TOK
  printf 'config\t%s\nsocket\t\nmux\t%s\n' "$CFG" "${1:-hc}" >"$WST"
  T0=$(cat "$FAKE/now")
}
wpane() { # PANE PID NAME [ISSUER]: an idle Claude PID in PANE (%N: tmux, block:*: Rex, up and status done, else an hc
  # terminal) under shell PID-1, one turn done
  local sh=$(($2 - 1)) mux=hc label="$3 work"
  if [[ "$1" == %* ]]; then mux=tmux label=main:0.${1#%}; fi
  if [[ "$1" == block:* ]]; then
    mux=rex label=Work; rm -f "$FAKE/rex-down"; echo '{"records":[{"state":"done"}]}' >"$FAKE/rex-status-$1"
  fi
  fake_proc "$sh" 1 "$sh" "$2" "ttys$2" -zsh
  fake_proc "$2" "$sh" "$2" "$2" "ttys$2" claude
  fake_session "$2" "S$2" "$3" idle "/x/$3"
  echo "$2" >"$FAKE/claude-$1"; echo "$sh" >"$FAKE/shell-$1"
  { j_prompt 'งานเดิม'; j_asst "o$2" end_turn text 'เสร็จแล้ว'; j_routine; } >"$(tx "$2")"
  [[ $mux == hc ]] && hget "$1" live done
  printf '%s\t' pane "$mux" "$1" "$label" "$2" "$(fake_lstart "$2")" "ttys$2" "$sh" "S$2" "$3" 2.1.309 "/x/$3" "${4:-0}" '' >>"$WST"
  echo claude >>"$WST"
}
st_set() { # PID COLUMN VALUE: change one column of the state row of Claude PID
  awk -F'\t' -v OFS='\t' -v p="$1" -v c="$2" -v v="$3" '$1 == "pane" && $5 == p { $c = v } 1' "$WST" >"$WST.new" \
    && mv "$WST.new" "$WST"
}
scen() { local p=$1; shift; printf '%s\n' "$@" >"$FAKE/scenario-$p"; } # PANE SCENARIO...: its answers, in order
hook() { { echo "T0=$T0"; printf '%s\n' "$@"; } >"$FAKE/hook-sleep"; } # LINE...: bash run at each nap
rw() { KIT_FAKE_REAL_SLEEP=0 /bin/bash "$here/restart-worker.sh" "$WST" >"$FAKE/wout" 2>&1; }
asks() { cat "$FAKE/asked-$1" 2>/dev/null | wc -l | tr -d ' '; }                          # PANE: requests that reached it
ask_at() { sed -n "${2:-1}p" "$FAKE/asked-$1" 2>/dev/null | cut -d' ' -f1; }             # PANE [N]: when request N got there
handoff() { ls "$HANDOFFS"/*-"$1".md 2>/dev/null; }                                     # NAME-PANE, sanitized: its handoff file
skipped() { grep -qF -- "    - $1 — $2" "$FAKE/wout"; }                                 # SHOWN REASON: a Summary line
restarted() { grep -qxF -- "    - $1" "$FAKE/wout"; }                                    # SHOWN [— NOTE]: a Summary line

wworld; wpane t1 101 alpha
size=$(($(wc -c <"$(tx 101)")))
rw
n=$(awk '{ print $2 }' "$FAKE/asked-t1" 2>/dev/null)
f=$HANDOFFS/$(date -r $((T0 + 10)) +%Y%m%d-%H%M%S)-alpha-t1.md
[[ "$(asks t1)" == 1 && "$n" =~ ^[0-9a-f]{16}$ && "$(cat "$FAKE/prompted-t1")" == "[kit-update restart $n]$REQ" ]] \
  && grep -qxF "send t1 [kit-update restart $n]$REQ" "$FAKE/hc-calls" \
  && [[ "$(cat "$f" 2>/dev/null)" == "$H" ]] && grep -q "request $n, its transcript read from byte $size)" "$LOG"
check "idle hc terminal: request sent, handoff file written" $?
grep -qx 'Summary  restarted: 1 · skipped: 0' "$FAKE/wout" && restarted 'alpha (hc t1)' \
  && grep -qx 'Summary  restarted: 1 · skipped: 0' "$LOG" && [[ ! -e "$LOCK" ]]
check "Summary in the pane and the log, lock released at the end" $?

wworld tmux; wpane %1 101 alpha
rw
n=$(awk '{ print $2 }' "$FAKE/asked-%1" 2>/dev/null)
grep -qxF "load-buffer -b kit-update-$n $LOCK/request-$n.txt ; paste-buffer -b kit-update-$n -p -d -t %1 ; send-keys -t %1 Enter" \
  "$FAKE/tmux-calls" && cmp -s "$FAKE/pasted-%1" <(printf '%s' "[kit-update restart $n]$REQ") && [[ -n "$(handoff alpha-_1)" ]]
check "idle tmux pane: named buffer, paste -p, Enter in the same call" $?

# Once a turn ends, Claude Code suggests a next prompt: dim text after ❯ (hc-screen.pl and tmux capture-pane -e bytes
# below). It isn't typed: the pane stays sendable, so its answer is read and it goes on to /exit.
printf '⏺ done\n❯\xc2\xa0\e[0m\e[2mคำรหัสของ session นี้คืออะไร\e[0m\n\e[0m\n' >"$FAKE/sugg-hc"
printf '⏺ done\n\e[39m❯\xc2\xa0\e[2mคำรหัสของ session นี้คืออะไร\e[0m\n' >"$FAKE/sugg-tmux"
wworld; echo 600 >"$FAKE/warp"; wpane t1 101 alpha; wpane %2 111 beta
hook 'cp "$FAKE/sugg-hc" "$FAKE/screen-t1"; cp "$FAKE/sugg-tmux" "$FAKE/screen-%2"' # from the first nap: after the request
LC_ALL=C rw # as in a tmux server started without LANG: the no-break space after ❯ must still read as a space
[[ "$(asks t1)" == 1 && -n "$(handoff alpha-t1)" ]] && restarted 'alpha (hc t1)'
check "hc: dim suggestion in the prompt after the answer: handoff read, restarted" $?
[[ "$(asks %2)" == 1 && -n "$(handoff beta-_2)" ]] && restarted 'beta (tmux main:0.2)'
check "tmux: dim suggestion in the prompt after the answer: handoff read, restarted" $?
wworld; echo 600 >"$FAKE/warp"; wpane t1 101 alpha; wpane %2 111 beta
printf '❯\xc2\xa0\e[38;5;2mแก้ต่อ\e[39m\n' >"$FAKE/screen-t1"; printf '\e[39m❯\xc2\xa0\e[38;2;2;90;200mแก้ต่อ\e[39m\n' >"$FAKE/screen-%2"
LC_ALL=C rw
[[ "$(asks t1) $(asks %2)" == '0 0' ]] && skipped 'alpha (hc t1)' 'prompt not empty or not found, gave up after 4 h' \
  && skipped 'beta (tmux main:0.2)' 'prompt not empty or not found, gave up after 4 h'
check "typed (not dim, colour 2) text in the prompt: never asked" $?

held() { # LABEL PANE WHY HOOK: PANE takes no keys (the log says "waiting: WHY") until HOOK runs at T0+60, then is asked
  hook "((now == T0 + 60)) && { $4; }"
  rw
  [[ "$(ask_at "$2")" == $((T0 + 60)) && -n "$(ls "$HANDOFFS" 2>/dev/null)" ]] && grep -qF "waiting: $3" "$LOG"
  check "$1" $?
}
wworld; wpane t1 101 alpha; sf_set 101 '.status = "busy"'
held "busy then idle: asked only after idle" t1 busy 'sf_status 101 idle'
wworld; wpane t1 101 alpha
fake_proc 150 101 150 101 ttys101 "/bin/zsh -c source $CFG/shell-snapshots/snapshot-zsh-1-x.sh && eval 'sleep 300'"
held "background shell child: waits without asking" t1 'background process still running' 'fake_kill 150'
wworld; wpane t1 101 alpha
proc_set 101 4 100; printf '~/x/alpha\n❯ \n' >"$FAKE/screen-t1" # Ctrl+Z: its shell is in front, and its prompt starts with ❯
held "suspended (pgid != tpgid) with ❯ screen: no keys" t1 'not in front' 'proc_set 101 4 101'
wworld tmux; wpane %1 101 alpha; echo 1 >"$FAKE/mode-%1"
held "tmux copy mode: no keys until it leaves, then asked" %1 'in copy mode' 'echo 0 >"$FAKE/mode-%1"'
wworld; wpane t1 101 alpha; touch "$FAKE/noscreen-t1"
held "screen unreadable: no keys until readable" t1 'screen unreadable' 'rm "$FAKE/noscreen-t1"'
wworld; wpane t1 101 alpha; sf_set 101 '.status = "shell"'
held "status shell (background shell): waits without asking" t1 'background process still running' 'sf_status 101 idle'

wworld; wpane t1 101 alpha; echo 600 >"$FAKE/warp"; hget t1 live blocked
rw
[[ "$(asks t1)" == 0 ]] && ! grep -q '^send ' "$FAKE/hc-calls" && skipped 'alpha (hc t1)' 'waiting on a question' \
  && grep -q '4 h' "$FAKE/wout" && (($(cat "$FAKE/now") - T0 >= 14400))
check "blocked until the cap: skipped, no keys" $?
wworld; wpane t1 101 alpha; hget t1 live error # a turn that ended in an error: the screen decides
rw
[[ "$(asks t1)" == 1 ]] && restarted 'alpha (hc t1)'; check "status error with an idle screen: asked" $?

wworld; wpane t1 101 alpha; echo 'starting OTHER' >"$LOCK/owner"
rw; rc=$?
[[ $rc == 0 && ! -e "$FAKE/hc-calls" && ! -e "$FAKE/tmux-calls" && "$(cat "$LOCK/owner")" == 'starting OTHER' && ! -e "$LOG" ]]
check "token mismatch: worker exits without touching panes" $?

wworld; wpane t1 101 alpha
hook "cp '$LOCK/owner' '$FAKE/owner-seen'"
HC_TERMINAL_ID=t9 KIT_FAKE_REAL_SLEEP=0 sh -c 'echo $$ >"$FAKE/wpid"
  printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n" $$ 1 $$ $$ "??" "Thu Oct  2 07:43:00 2026" "bash restart-worker.sh state.TOK" >>"$FAKE/procs"
  exec /bin/bash "$1" "$2"' sh "$here/restart-worker.sh" "$WST" >"$FAKE/wout" 2>&1
[[ "$(cat "$FAKE/owner-seen" 2>/dev/null)" == "TOK $(cat "$FAKE/wpid") t9"$'\ncmd bash restart-worker.sh state.TOK' ]]
check "owner: token, pid, pane and command line of the worker" $?
restarted 'alpha (hc t1)' && grep -qx 'send t1 /exit' "$FAKE/hc-calls" && [[ -s "$FAKE/hc-env" ]] && ! grep -qvx unset "$FAKE/hc-env"
check "worker: hc never sees HC_TERMINAL_ID" $?

wworld; wpane t1 101 alpha; sf_set 101 '.status = "busy"'
hook "((now == T0 + 20)) && echo 'starting OTHER' >'$LOCK/owner'" '((now == T0 + 40)) && sf_status 101 idle'
rw # it must stop at T0+20, on the tick itself, not at T0+40 when it would type
[[ "$(asks t1)" == 0 && "$(cat "$LOCK/owner" 2>/dev/null)" == 'starting OTHER' && "$(cat "$FAKE/now")" == $((T0 + 20)) ]] \
  && grep -q 'lost the lock' "$LOG"
check "lost the lock mid-run: stops without keys" $?

wworld
wpane t1 101 alpha; proc_set 101 6 'Fri Oct  3 01:02:03 2026' # pid 101 now belongs to another process
wpane t2 111 beta; proc_set 111 5 ttys999
wpane t3 121 gamma; rm "$FAKE/hget-t3"
wpane t4 131 delta; hget t4 finished
rw
[[ "$(asks t1)" == 0 ]] && skipped 'alpha (hc t1)' gone; check "pid reused (procStart differs): gone" $?
[[ "$(asks t2)" == 0 ]] && skipped 'beta (hc t2)' gone; check "tty differs: gone" $?
[[ "$(asks t3)" == 0 ]] && skipped 'gamma (hc t3)' gone; check "hc terminal gone (not_found): gone" $?
[[ "$(asks t4)" == 0 ]] && skipped 'delta (hc t4)' gone; check "hc terminal finished: gone" $?

wworld; echo 150 >"$FAKE/warp"
wpane t1 101 alpha; scen t1 not-ready handoff # 5 min after the request, only its statusUpdatedAt moves
wpane t2 111 beta; scen t2 not-ready handoff  # at 40 min, only its transcript moves
wpane t3 121 gamma; scen t3 not-ready handoff # /clear after its NOT-READY
wpane t4 131 delta; scen t4 not-ready         # only another session in its folder moves
hook '((now == T0 + 300)) && sf_status 101 idle' '((now == T0 + 2400)) && j_prompt "ต่อ" >>"$(tx 111)"' \
  '((now == T0 + 450)) && sf_set 121 ".sessionId = \"S121b\""' \
  '((now == T0 + 450)) && j_prompt "อีก session" >>"$CLAUDE_CONFIG_DIR/projects/-x-delta/S999.jsonl"' \
  '((now == T0 + 3000)) && fake_kill 131'
rw
a1=$(ask_at t1) a2=$(ask_at t1 2) b2=$(ask_at t2 2) c1=$(ask_at t3) c2=$(ask_at t3 2)
((a1 == T0 && a2 - a1 == 1800 && b2 >= T0 + 2400)) && [[ -n "$(handoff alpha-t1)" && -n "$(handoff beta-t2)" ]]
check "not-ready: no re-ask before activity and 30 min" $?
grep -qF 'alpha (hc t1) — NOT-READY: background Bash ยังรันอยู่' "$LOG"; check "not-ready: reason is in the log" $?
((c2 - c1 == 1800)) && [[ -n "$(handoff gamma-t3)" ]]; check "not-ready then /clear: new sessionId counts as activity" $?
[[ "$(asks t4)" == 1 ]] && skipped 'delta (hc t4)' gone
check "activity of another session in the same folder does not count" $?

wworld; wpane t1 101 alpha; rm -f "$(tx 101)"
rw
[[ "$(asks t1)" == 1 && -n "$(handoff alpha-t1)" ]] && grep -q 'transcript read from byte 0)' "$LOG"
check "new session without a transcript yet: offset 0, answer read" $?

wworld; wpane t1 101 alpha; mkdir -p "$HANDOFFS"; chmod 500 "$HANDOFFS"
rw; chmod 700 "$HANDOFFS"
skipped 'alpha (hc t1)' 'could not write its handoff' && ! grep -q '/exit' "$FAKE/hc-calls"
check "handoff file not written: skipped, never ready" $?

wworld; echo 180 >"$FAKE/warp"
wpane t1 101 alpha; scen t1 not-ready
hook 'activity t1' '((now >= T0 + 7200)) && fake_kill 101'
rw
awk 'NR > 1 && $1 - p < 1800 { bad = 1 } { p = $1 } END { exit bad || NR < 4 }' "$FAKE/asked-t1" 2>/dev/null
check "/loop activity every 3 min: asked at most every 30 min" $?

wworld; echo 60 >"$FAKE/warp"
wpane t1 101 alpha; scen t1 queued-after handoff
rw
s1=$(ask_at t1) s2=$(ask_at t1 2)
((s2 - s1 == 1800)) && [[ -n "$(handoff alpha-t1)" ]]; check "stale (queued prompt): re-asked after 30 min without activity" $?

wworld; echo 60 >"$FAKE/warp"
wpane t1 101 alpha; scen t1 tool api-error max-tokens
wpane t2 111 beta; scen t2 no-heading
rw
awk 'NR > 1 && $1 - p < 300 { bad = 1 } { p = $1 } END { exit bad || NR != 3 }' "$FAKE/asked-t1" 2>/dev/null \
  && [[ "$(asks t2)" == 3 ]] && skipped 'alpha (hc t1)' 'no valid handoff' && skipped 'beta (hc t2)' 'no valid handoff' \
  && grep -q 'tool call' "$LOG" && grep -q 'api error' "$LOG" && grep -q 'stop_reason max_tokens' "$LOG" \
  && grep -q 'missing headings' "$LOG" && ! grep -q /exit "$FAKE/hc-calls" && [[ -z "$(ls "$HANDOFFS" 2>/dev/null)" ]]
check "invalid x3: skipped no valid handoff, 5 min apart, never /exit" $?

wworld
wpane t1 101 alpha; scen t1 silent
wpane t2 111 beta; sf_set 111 '.status = "busy"' # keeps the worker going after alpha is given up
hook '((now == T0 + 120)) && sf_status 111 idle'
rw
[[ "$(asks t1)" == 1 && "$(grep -c '^send t1 ' "$FAKE/hc-calls")" == 1 ]] \
  && skipped 'alpha (hc t1)' 'request not submitted' \
  && awk '/alpha .*skipped: request not submitted/ { s = NR } /beta .*asked/ { b = NR } END { exit !(s && b && s < b) }' "$LOG"
check "request not submitted: no nonce in 30s, then no more keys" $?

wworld; wpane t1 101 alpha; scen t1 busy-silent handoff
hook '((now == T0 + 60)) && answer t1'
rw
[[ "$(asks t1)" == 1 && -n "$(handoff alpha-t1)" ]] && ! grep -q 'not submitted' "$LOG"
check "busy after send: keeps waiting past 30s" $?

wworld; wpane t1 101 alpha; scen t1 busy-silent handoff
hook '((now == T0 + 20)) && sf_set 101 ".sessionId = \"S101b\" | .status = \"idle\""'
rw
[[ "$(asks t1)" == 2 && "$(ask_at t1 2)" == $((T0 + 30)) && -n "$(handoff alpha-t1)" ]] && ! grep -q 'no valid handoff' "$LOG"
check "sessionId changes while asked: back to wait, not a failure" $?

wworld
wpane t1 101 alpha; sf_set 101 '.status = "busy"' # waiting, so it holds no slot
wpane t2 111 beta; wpane t3 121 gamma; wpane t4 131 delta
hook '((now == T0 + 30)) && sf_status 101 idle'
rw
[[ "$(ask_at t2) $(ask_at t3) $(ask_at t4) $(ask_at t1)" == "$T0 $T0 $((T0 + 10)) $((T0 + 30))" ]]
check "three idle panes: at most two asked at once" $?

wworld; wpane t1 101 alpha 1; wpane t2 111 beta
rw
[[ "$(ask_at t2) $(ask_at t1)" == "$T0 $((T0 + 10))" && -n "$(handoff alpha-t1)" ]]; check "issuer goes last" $?

wworld; echo 600 >"$FAKE/warp"
wpane t1 101 alpha; scen t1 not-ready
wpane t2 111 beta; fake_proc 150 111 150 111 ttys111 "/bin/zsh -c source $CFG/shell-snapshots/snapshot-zsh-1-x.sh && eval 'npm run dev'"
wpane t3 121 gamma 1
rw
[[ -n "$(handoff gamma-t3)" ]] && skipped 'alpha (hc t1)' 'NOT-READY: background Bash'
check "issuer still runs while another pane is NOT-READY forever" $?
[[ -n "$(handoff gamma-t3)" && "$(asks t2)" == 0 ]] && skipped 'beta (hc t2)' 'background process still running'
check "issuer still runs while another pane has a background shell forever" $?

wworld
wpane t1 101 cee; sf_set 101 '.status = "busy"' # idle at T0+30, while both slots are still taken
wpane t2 111 ay; scen t2 busy-silent handoff  # these two hold the slots until T0+30
wpane t3 121 bee; scen t3 busy-silent handoff
wpane t4 131 me 1
hook '((now == T0 + 30)) && { sf_status 101 idle; answer t2; answer t3; }'
rw # me also waits for the panes past /exit: ay and bee until done at T0+60, then cee (asked T0+40) until T0+80
[[ "$(ask_at t1) $(ask_at t4)" == "$((T0 + 40)) $((T0 + 80))" ]]; check "issuer does not jump a pane waiting for a slot" $?

wworld
wpane t2 111 beta; wpane %3 121 gamma; wpane t4 131 delta
long=a-very-long-session-name-that-goes-on-and-on-and-on
st_set 111 10 ''; st_set 111 4 'งาน ทดลอง/1'                 # no session name: the terminal's label
st_set 121 10 ''                                              # tmux, no session name: the tmux session
st_set 131 10 "$long"
rw
[[ -n "$(handoff __________1-t2)" && -n "$(handoff main-_3)" && -n "$(handoff "${long:0:40}-t4")" ]] \
  && restarted 'งาน ทดลอง/1 (hc t2)' && restarted 'main (tmux main:0.3)'
check "state rows with empty name fields: columns stay in place, names fall back" $?

# --- restart-worker.sh: /exit, relaunch, confirm, signals (spec §2 "หยุด worker", §3 steps 4–6)
# Each pane's tick times: asked at T0, its handoff read at T0+10, /exit at T0+20, relaunched at T0+30, done at T0+40.
HEAD='[kit-update restart] handoff จาก session ก่อน restart (Claude Code 2.1.309 → 2.1.310)' # spec §3 step 5
FOOT='ห้ามแก้อะไร สรุปสั้น ๆ ว่าค้างตรงไหนและรอให้ผู้ใช้ตัดสินใจเรื่องอะไร แล้วรอ'
start_of() { ls "$HANDOFFS"/*-"$1".start.md 2>/dev/null; }                          # NAME-PANE, sanitized: its start file
relaunch_of() { echo "claude --name $1 \"\$(cat $(printf %q "$(start_of "$2")"))\""; } # NAME NAME-PANE: its relaunch command
argv() { # PANE: A = the argv of its new claude, padded with empty ones to 4 (set -u)
  local a; A=()
  while IFS= read -r -d '' a; do A+=("$a"); done 2>/dev/null <"$FAKE/argv-$1"
  while ((${#A[@]} < 4)); do A+=(''); done
}
at() { grep -nxF -- "$2" "$FAKE/$1-calls" 2>/dev/null | head -1 | cut -d: -f1; } # tmux|hc CALL: its line, if it was made
inorder() { local p=0 x; for x; do [[ -n "$x" ]] && ((x > p)) || return 1; p=$x; done; } # LINE...: all made, in this order
respawn_call() { echo "respawn-pane -t $1 -c $2 /bin/sh -c exec claude --name \"\$1\" \"\$(cat \"\$2\")\" sh $3 $4"; } # PANE DIR NAME FILE
pane_proc() { mkdir -p "$1"; st_set 101 12 "$1"; st_set 101 8 -; proc_set 101 2 1; } # DIR: Claude 101 is its pane's process, in DIR
await() { local k; for ((k = 0; k < 200; k++)); do [[ -e "$1" ]] && return 0; sleep 0.05; done; return 1; } # FILE: 10 s at most
# A shell started as a background job (cmd & in a script) has SIGINT ignored, and bash can't trap a signal it was
# started with ignored: the INT cases only mean something where Ctrl-C would reach the worker. Elsewhere they say so.
check_int() { # LABEL STATUS: check, if INT can be trapped here
  if /bin/bash -c 'trap "exit 0" INT; kill -INT $$; exit 1'; then check "$@"
  else echo "skip $1 (SIGINT is ignored in this shell: run the test in the foreground)"; fi
}
rw_bg() { # REAL_SLEEP OUT: start the worker in a process group of its own, as in its pane; WP is its pid and pgid
  set -m; KIT_FAKE_REAL_SLEEP=$1 /bin/bash "$here/restart-worker.sh" "$WST" >"$2" 2>&1 & WP=$!; set +m
}

wworld; wpane t1 101 alpha
rw
s=$(start_of alpha-t1); argv t1
[[ -n "$s" && "$(cat "$s")" == "$HEAD"$'\n\n'"$H"$'\n\n'"$FOOT" ]] \
  && inorder "$(at hc 'send t1 /exit')" "$(at hc "send t1 $(relaunch_of alpha alpha-t1)")" \
  && [[ "${#A[@]} ${A[*]:0:3}" == "4 claude --name alpha" && "${A[3]}" == "$(cat "$s")" ]] \
  && grep -qF "relaunch command: $(relaunch_of alpha alpha-t1) (it was started as: claude)" "$LOG" \
  && grep -qx 'Summary  restarted: 1 · skipped: 0' "$FAKE/wout" && restarted 'alpha (hc t1)' && [[ ! -e "$LOCK" ]] \
  && ! grep -q '^{' "$LOG"
check "hc full restart: handoff, /exit, relaunch, Summary restarted, no hc reply in the log" $?

wworld; wpane t1 101 alpha; scen t1 hostile
bad='งาน/ก'\''ข "ค" $x'; st_set 101 10 "$bad"
rw
s=$(ls "$HANDOFFS"/*.start.md 2>/dev/null); argv t1
[[ -n "$s" && "${#A[@]} ${A[1]}" == '4 --name' && "${A[2]}" == "$bad" && "${A[3]}" == "$(cat "$s")" && "${A[3]}" == *"$EVIL"$'\n\n'"$FOOT" ]] \
  && ! ls "$FAKE"/pwned* >/dev/null 2>&1 && restarted "$bad (hc t1)"
check "relaunch argv survives hostile name and handoff" $?

wworld; wpane t1 101 alpha; huge=$(printf 'a%.0s' {1..1100}); st_set 101 10 "$huge"
rw
skipped "$huge (hc t1)" 'relaunch command too long' && ! grep -q -e /exit -e '^send t1 claude' "$FAKE/hc-calls" \
  && grep -qF "relaunch command: claude --name $huge" "$LOG"
check "relaunch line over 1024 bytes: skipped before /exit" $?

wworld tmux; wpane %1 101 alpha
rw
argv %1
inorder "$(at tmux 'show-options -p -v -t %1 remain-on-exit')" "$(at tmux 'set-option -p -t %1 remain-on-exit on')" \
  "$(at tmux 'send-keys -t %1 -l /exit ; send-keys -t %1 Enter')" \
  "$(at tmux "send-keys -t %1 -l $(relaunch_of alpha alpha-_1) ; send-keys -t %1 Enter")" \
  "$(at tmux 'set-option -pu -t %1 remain-on-exit')" && [[ ! -e "$FAKE/roe-%1" ]] && restarted 'alpha (tmux main:0.1)'
check "tmux: remain-on-exit set before /exit and restored with -pu" $?
[[ "${A[*]:0:3}" == "claude --name alpha" && "${A[3]}" == "$(cat "$(start_of alpha-_1)")" ]] && ! grep -q respawn-pane "$FAKE/tmux-calls"
check "tmux shell alive: send-keys line and Enter in one call" $?

wworld tmux; wpane %1 101 alpha; echo failed >"$FAKE/roe-%1"
rw
inorder "$(at tmux 'set-option -p -t %1 remain-on-exit on')" "$(at tmux 'send-keys -t %1 -l /exit ; send-keys -t %1 Enter')" \
  "$(at tmux 'set-option -p -t %1 remain-on-exit failed')" && [[ "$(cat "$FAKE/roe-%1")" == failed ]] && ! grep -q -- -pu "$FAKE/tmux-calls"
check "tmux: previous pane value restored" $?

wworld tmux; wpane %1 101 alpha; echo no-exit >"$FAKE/life-%1"
rw
inorder "$(at tmux 'send-keys -t %1 -l /exit ; send-keys -t %1 Enter')" "$(at tmux 'set-option -pu -t %1 remain-on-exit')" \
  && [[ ! -e "$FAKE/roe-%1" ]] && skipped 'alpha (tmux main:0.1)' 'did not exit'
check "restored on did not exit" $?
[[ "$(cat "$FAKE/now")" == $((T0 + 80)) ]] && ! grep -q -e 'send-keys -t %1 -l claude' -e respawn-pane "$FAKE/tmux-calls"
check "did not exit within 60s" $?

wworld tmux; wpane %1 101 alpha
echo '[[ "$*" == *" remain-on-exit on" ]] && kill -TERM $PPID' >"$FAKE/hook-set-option" # stopped right after setting it
rw
inorder "$(at tmux 'set-option -p -t %1 remain-on-exit on')" "$(at tmux 'set-option -pu -t %1 remain-on-exit')" \
  && ! grep -q /exit "$FAKE/tmux-calls" && [[ ! -e "$FAKE/roe-%1" && ! -e "$LOCK" ]] && skipped 'alpha (tmux main:0.1)' stopped
check "restored when stopped after setting it" $?

wworld tmux; wpane %1 101 alpha; pane_proc "$FAKE/x/alpha"
rw
s=$(start_of alpha-_1); argv %1
inorder "$(at tmux 'set-option -p -t %1 remain-on-exit on')" "$(at tmux "$(respawn_call %1 "$FAKE/x/alpha" alpha "$s")")" \
  "$(at tmux 'set-option -pu -t %1 remain-on-exit')" \
  && [[ "${A[*]:0:3}" == "claude --name alpha" && "${A[3]}" == "$(cat "$s")" && "$(cat "$FAKE/panepid-%1")" == "$(cpid %1)" ]] \
  && ! grep -q 'send-keys -t %1 -l claude' "$FAKE/tmux-calls" && restarted 'alpha (tmux main:0.1)'
check "tmux pane died with claude: respawn-pane argv with exec" $?

wworld tmux; wpane %1 101 alpha; mkdir -p "$FAKE/x/alpha"; st_set 101 12 "$FAKE/x/alpha"; proc_set 100 7 'sh -c claude'
rw
[[ -n "$(at tmux "$(respawn_call %1 "$FAKE/x/alpha" alpha "$(start_of alpha-_1)")")" ]] && restarted 'alpha (tmux main:0.1)'
check "tmux pane whose shell is sh -c: respawned" $?

wworld tmux; wpane %1 101 alpha; pane_proc "$FAKE/x/my work"; touch "$FAKE/refuse-%1"
rw
[[ "$(cat "$FAKE/cwd-%1" 2>/dev/null)" == "$(cd "$FAKE/x/my work" && pwd)" ]] && restarted 'alpha (tmux main:0.1)' # pwd: no // of TMPDIR
check "respawn uses cwd with spaces" $?
[[ "$(grep -c '^respawn-pane ' "$FAKE/tmux-calls")" == 2 ]] && restarted 'alpha (tmux main:0.1)'
check "respawn-pane refused once: tried again, once" $?

wworld; wpane t1 101 alpha; echo vim >"$FAKE/life-t1"
rw
skipped 'alpha (hc t1)' 'shell not in front' && ! grep -q '^send t1 claude' "$FAKE/hc-calls" \
  && grep -qF "relaunch it yourself: $(relaunch_of alpha alpha-t1)" "$LOG" && [[ "$(cat "$FAKE/now")" == $((T0 + 40)) ]]
check "shell not in front for 10s (vim): no relaunch keys, command logged" $?
wworld; wpane t1 101 alpha; echo vim >"$FAKE/life-t1"
hook '((now == T0 + 33)) && proc_set 100 4 100'
rw
[[ "$(grep -c '^send t1 claude ' "$FAKE/hc-calls")" == 1 ]] && restarted 'alpha (hc t1)'
check "shell back in front after 3s: relaunched" $?
wworld tmux; wpane %1 101 alpha
hook '((now == T0 + 30)) && echo 1 >"$FAKE/mode-%1"' # copy mode between /exit and the relaunch
rw
skipped 'alpha (tmux main:0.1)' 'in copy mode' && ! grep -q 'send-keys -t %1 -l claude' "$FAKE/tmux-calls"
check "tmux copy mode after /exit: no relaunch keys" $?

gone_after_exit() { # LABEL HOOK: HOOK runs at T0+30, after /exit; then the terminal is gone and gets no relaunch keys
  wworld; wpane t1 101 alpha; hook "((now == T0 + 30)) && { $2; }"
  rw
  skipped 'alpha (hc t1)' gone && grep -qF 'alpha (hc t1) — gone: its terminal closed after /exit' "$LOG" \
    && ! grep -q '^send t1 claude' "$FAKE/hc-calls" && grep -qF "relaunch it yourself: $(relaunch_of alpha alpha-t1)" "$LOG"
  check "$1" $?
}
relaunched_after_exit() { # LABEL HOOK: HOOK runs at T0+30, after /exit; hc says nothing for sure, so it is relaunched
  wworld; wpane t1 101 alpha; hook "((now == T0 + 30)) && { $2; }"
  rw
  [[ "$(grep -c '^send t1 claude ' "$FAKE/hc-calls")" == 1 ]] && restarted 'alpha (hc t1)'
  check "$1" $?
}
gone_after_exit "terminal closed after /exit: gone, no relaunch keys" 'rm "$FAKE/hget-t1"'
gone_after_exit "terminal finished after /exit: gone" 'hget t1 finished'
relaunched_after_exit "hc get broken JSON after /exit: still relaunched" 'echo "{\"state\":\"live\",\"status\":" >"$FAKE/hget-t1"'
relaunched_after_exit "hc get fails (exit 1) after /exit: still relaunched" 'echo "exit 1" >"$FAKE/hook-hc-get"'

wworld; wpane t1 101 alpha
hook '((now == T0 + 30)) && { wc -l <"$FAKE/hc-calls" >"$FAKE/hc-n"; rm "$FAKE/core-up"; }' # herdr-core stops after /exit, the pane's shell stays
rw
[[ "$(tail -n +$(($(tr -d ' ' <"$FAKE/hc-n") + 1)) "$FAKE/hc-calls" | wc -l | tr -d ' ')" == 0 ]] && ! skipped 'alpha (hc t1)' gone \
  && skipped 'alpha (hc t1)' 'relaunch failed' && grep -qF "relaunch it yourself: $(relaunch_of alpha alpha-t1)" "$LOG"
check "herdr-core stops after /exit, shell alive: no hc call at all (it would start one), relaunch failed, command logged" $?

wworld; wpane t1 101 alpha; echo exit-fails >"$FAKE/life-t1"
rw
[[ -s "$FAKE/argv-t1" ]] && restarted 'alpha (hc t1)'
check "/exit send fails but claude exits: still relaunched" $?

wworld; wpane t1 101 alpha; echo dialog >"$FAKE/life-t1"
rw
grep -qx 'Summary  restarted: 1 · skipped: 0' "$FAKE/wout" && restarted 'alpha (hc t1) — started, waiting on screen' \
  && grep -q 'alpha (hc t1) — started, waiting on screen' "$LOG"
check "dialog on first start: started, waiting on screen" $?
wworld; wpane t1 101 alpha; echo nostart >"$FAKE/life-t1"
rw
skipped 'alpha (hc t1)' 'relaunch failed' && grep -qF "relaunch it yourself: $(relaunch_of alpha alpha-t1)" "$LOG" \
  && [[ "$(grep -c '^send t1 claude ' "$FAKE/hc-calls") $(cat "$FAKE/now")" == "1 $((T0 + 90))" ]] # 60 s after the relaunch
check "nothing started: relaunch failed with the command" $?

wworld; wpane t1 101 alpha
hook '((now == T0 + 20)) && { activity t1; echo 60 >"$FAKE/warp"; }' # typed into after its handoff was read
rw
r2=$(grep -n '^send t1 \[kit-update restart ' "$FAKE/hc-calls" | sed -n 2p | cut -d: -f1)
[[ "$(asks t1) $(grep -c '^send t1 /exit$' "$FAKE/hc-calls")" == '2 1' ]] && (($(ask_at t1 2) >= T0 + 1800)) \
  && inorder "$r2" "$(at hc 'send t1 /exit')" && restarted 'alpha (hc t1)'
check "activity after the handoff: no /exit, asked again later" $?

wworld; echo 600 >"$FAKE/warp"
wpane t1 101 alpha; sf_set 101 '.status = "busy"'; echo no-exit >"$FAKE/life-t1"
hook '((now == T0 + 12600)) && sf_status 101 idle' '((now == T0 + 14400)) && { rm "$FAKE/life-t1"; fake_exit t1; }'
rw # asked at T0+12600, /exit at T0+13800, exits at the cap
[[ "$(ask_at t1)" == $((T0 + 12600)) ]] && (($(cat "$FAKE/now") > T0 + 14400)) && ! grep -q '4 h' "$LOG" && restarted 'alpha (hc t1)'
check "cap reached while exiting: relaunch still completes" $?

wworld tmux; wpane %1 101 alpha; wpane %2 111 me 1
hook '((now == T0 + 20)) && echo 1 >"$FAKE/mode-%1"' '((now == T0 + 60)) && echo 600 >"$FAKE/warp"' # alpha: copy mode once ready
rw
[[ "$(ask_at %2)" == $((T0 + 10)) ]] && restarted 'me (tmux main:0.2)' && skipped 'alpha (tmux main:0.1)' 'in copy mode, gave up after 4 h' \
  && ! grep -q 'send-keys -t %1 -l /exit' "$FAKE/tmux-calls"
check "pane stuck in ready (copy mode) does not hold the issuer back, skipped at the cap" $?

wworld; wpane t1 101 alpha; st_set 101 10 ''
rw
argv t1
[[ "${A[2]}" == 'alpha work' && -n "$(start_of alpha_work-t1)" ]] && restarted 'alpha work (hc t1)'
check "unnamed session: label fallback" $?

wworld; wpane t1 101 alpha; echo vim >"$FAKE/life-t1" # its relaunch waits 10 s in the T0+30 tick
wpane t2 111 beta; sf_set 111 '.status = "busy"'; scen t2 silent
hook '((now == T0 + 30)) && sf_status 111 idle'
rw # beta is asked after that wait, at T0+40: not submitted 30 s later, at T0+70
[[ "$(ask_at t2) $(cat "$FAKE/now")" == "$((T0 + 40)) $((T0 + 70))" ]] && skipped 'beta (hc t2)' 'request not submitted'
check "a relaunch's 10 s wait does not shorten the next pane's 30 s for its request" $?
wworld; wpane t1 101 alpha; echo vim >"$FAKE/life-t1"
wpane t2 111 beta; sf_set 111 '.status = "busy"'; echo no-exit >"$FAKE/life-t2"
hook '((now == T0 + 10)) && sf_status 111 idle'
rw # beta gets /exit after alpha's wait, at T0+40: did not exit 60 s later, at T0+100
[[ "$(cat "$FAKE/now")" == $((T0 + 100)) ]] && skipped 'beta (hc t2)' 'did not exit'
check "a relaunch's 10 s wait does not shorten the next pane's 60 s to exit" $?

wworld; wpane t1 101 alpha; echo no-exit >"$FAKE/life-t1"
echo '[[ -e "$FAKE/armed" && "$*" == *" -p 101" ]] && { rm -f "$FAKE/hook-ps" "$FAKE/armed"; exit 1; }' >"$FAKE/hook-ps"
hook '((now == T0 + 30)) && touch "$FAKE/armed"' # the first ps of Claude after its /exit fails
rw
skipped 'alpha (hc t1)' 'did not exit' && ! grep -q '^send t1 claude' "$FAKE/hc-calls"
check "ps failing once while exiting: read again, not taken as exited" $?

wworld tmux; wpane %1 101 alpha; echo '[[ "$*" == *" remain-on-exit on" ]] && exit 1' >"$FAKE/hook-set-option"
rw
skipped 'alpha (tmux main:0.1)' 'could not set remain-on-exit' && ! grep -q /exit "$FAKE/tmux-calls" && [[ ! -e "$FAKE/roe-%1" ]]
check "remain-on-exit cannot be set: skipped before /exit" $?

wworld; wpane t1 101 alpha; mv "$FAKE/hget-t1" "$FAKE/hget-ok"; echo '{"state":"live","status":' >"$FAKE/hget-t1"
hook '((now == T0 + 20)) && mv "$FAKE/hget-ok" "$FAKE/hget-t1"'
rw
[[ "$(ask_at t1)" == $((T0 + 20)) ]] && grep -qF 'alpha (hc t1) — waiting: herdr-core does not answer' "$LOG" \
  && restarted 'alpha (hc t1)'
check "hc get unreadable: waits, not gone" $?

wworld tmux; wpane %1 101 alpha; st_set 101 8 -; proc_set 101 2 1; echo 101 >"$FAKE/panepid-%1" # Claude is the pane's
hook '((now == T0 + 30)) && fake_session 101 S101 alpha idle /x/alpha' # process; its session file is left behind
rw # respawn-pane fails (no /x/alpha here), and the dead pane's pid has a session file
skipped 'alpha (tmux main:0.1)' 'relaunch failed' && [[ "$(grep -c '^respawn-pane ' "$FAKE/tmux-calls")" == 2 ]]
check "session file of a dead pid after a failed respawn: relaunch failed, not restarted" $?

# Signals go to the worker's whole process group, as Ctrl-C or a closed pane send them. The nap after alpha's
# /exit, while it is exiting, takes 1 s for real (KIT_FAKE_REAL_SLEEP=1); $FAKE/sleeping marks it.
signal_nap() { hook "((now == T0 + 30)) && { KIT_FAKE_REAL_SLEEP=1; touch '$FAKE/sleeping'; }" "$@"; } # [LINE...]
wworld; wpane t1 101 alpha; wpane t2 111 beta; sf_set 111 '.status = "busy"'
signal_nap '((now == T0 + 40)) && sf_status 111 idle'
rw_bg 0 "$FAKE/wout"
await "$FAKE/sleeping" && kill -INT -"$WP"; wait "$WP" 2>/dev/null; rc=$?
[[ $rc == 0 && "$(asks t2)" == 0 && ! -e "$LOCK" ]] && skipped 'beta (hc t2)' stopped && restarted 'alpha (hc t1)' \
  && grep -qx 'Summary  restarted: 1 · skipped: 1' "$LOG"
check_int "INT to the worker group while sleeping: trap runs, waiting panes stopped, exiting pane finishes, lock released" $?

wworld; wpane t1 101 alpha; echo slow-run >"$FAKE/life-t1"
rw_bg 0 "$FAKE/wout"
await "$FAKE/running" && kill -INT -"$WP"; wait "$WP" 2>/dev/null; rc=$?
[[ $rc == 0 && "$(grep -c '^send t1 claude ' "$FAKE/hc-calls")" == 1 && -s "$FAKE/argv-t1" ]] && restarted 'alpha (hc t1)'
check_int "INT while hc send of the relaunch is in flight: the command completes and is not sent twice" $?

wworld; wpane t1 101 alpha # TERM (not INT: see check_int) while its background shells are read, before it is asked
echo '[[ "$*" == "-A -o pid=,ppid=,args=" ]] && { rm -f "$FAKE/hook-ps"; kill -TERM -"$(ps -o pgid= -p $$ | tr -d " ")"; }' >"$FAKE/hook-ps"
rw_bg 0 "$FAKE/wout"; wait "$WP" 2>/dev/null; rc=$?
[[ $rc == 0 && "$(asks t1)" == 0 && ! -e "$LOCK" ]] && ! grep -q '^send ' "$FAKE/hc-calls" && skipped 'alpha (hc t1)' stopped
check "stop signal while a pane is checked: no request, stopped" $?

wworld; wpane t1 101 alpha; signal_nap
mkfifo "$FAKE/fifo"; cat "$FAKE/fifo" >"$FAKE/wout" & cp=$! # the worker's pane: closing it closes stdout
rw_bg 0 "$FAKE/fifo"
await "$FAKE/sleeping" && kill -HUP -"$WP"; kill "$cp" 2>/dev/null; wait "$cp" 2>/dev/null; wait "$WP" 2>/dev/null; rc=$?
[[ $rc == 0 && -s "$FAKE/argv-t1" && ! -e "$LOCK" ]] && grep -qx 'Summary  restarted: 1 · skipped: 0' "$LOG"
check "HUP with stdout closed: worker keeps going and finishes the relaunch" $?

# --- restart-worker.sh: Rex panes (the block id names the session too: -s B -b B)
B=block:rex001
wworld rex; rm -f "$FAKE/rex-down"
echo '{"records":[{"id":"sub/1","state":"working"},{"state":"done"}]}' >"$FAKE/rex-status-$B"
o=$(rex_term "$B"); r1=$?
touch "$FAKE/rex-gone-$B"; rex_term "$B" >/dev/null; r2=$?; rm "$FAKE/rex-gone-$B"
touch "$FAKE/rex-down"; rex_term "$B" >/dev/null; r3=$?; rm "$FAKE/rex-down"
echo '{"records":' >"$FAKE/rex-status-$B"; rex_term "$B" >/dev/null; r4=$?
echo '{}' >"$FAKE/rex-status-$B"; o5=$(rex_term "$B"); r5=$?
[[ "$o $r1 $r2 $r3 $r4 [$o5] $r5" == "done 0 1 2 2 [] 0" ]]
check "rex_term: live with the root record's state (none without records), gone on exit 3, unknown otherwise" $?
touch "$FAKE/rex-sendfail-$B"
rex_type "$B" hello; r=$?
((r != 0)) && ! grep -q '<enter>' "$FAKE/sent-rex" 2>/dev/null; check "rex_type: Enter only after the text went in" $?

wworld rex; wpane "$B" 101 alpha
rw
n=$(awk '{ print $2 }' "$FAKE/asked-$B" 2>/dev/null); argv "$B"
want=$(printf '%s\n' "$B [kit-update restart $n]$REQ" "$B <enter>" "$B /exit" "$B <enter>" \
  "$B $(relaunch_of alpha alpha-block_rex001)" "$B <enter>")
[[ -n "$n" && "$(cat "$FAKE/sent-rex")" == "$want" && "${A[*]:0:3}" == 'claude --name alpha' \
  && "${A[3]}" == "$(cat "$(start_of alpha-block_rex001)")" ]] && restarted 'alpha (rex Work rex001)' \
  && ! grep -qv -- '^--autostart=false ' "$FAKE/rex-calls" && [[ ! -e "$FAKE/tmux-calls" ]]
check "rex full restart: request then Enter, handoff, /exit, relaunch typed into its shell, Summary restarted" $?
wworld rex; wpane "$B" 101 alpha; st_set 101 4 'Work : main'
rw
restarted 'alpha (rex Work : main rex001)'; check "rex label with spaces and colon: Summary line keeps it" $?
wworld rex; wpane "$B" 101 alpha; st_set 101 10 ''; st_set 101 12 '' # no name, and the session file had no cwd
rw
argv "$B"
restarted 'claude (rex Work rex001)' && [[ "${A[*]:0:3}" == 'claude --name claude' ]]
check "rex Claude with no name and no cwd: relaunched as claude" $?

rst() { echo "echo '{\"records\":[{\"state\":\"$1\"}]}' >\"\$FAKE/rex-status-$B\""; } # STATE: a line that sets B's status
wworld rex; wpane "$B" 101 alpha; eval "$(rst working)"
held "rex working: no keys until it is done" "$B" busy "$(rst done)"
wworld rex; wpane "$B" 101 alpha; eval "$(rst blocked)"
held "rex blocked: no keys until answered" "$B" 'waiting on a question' "$(rst done)"
wworld rex; wpane "$B" 101 alpha; echo '❯ half typed' >"$FAKE/screen-$B"
held "rex half-typed prompt: no keys until empty" "$B" 'prompt not empty or not found' "rm \"\$FAKE/screen-$B\""
grep -q "^$B \[kit-update restart " "$FAKE/sent-rex" && [[ ! -e "$FAKE/tmux-calls" ]]
check "rex half-typed prompt: then asked through rex send, never tmux" $?

wworld rex; wpane "$B" 101 alpha; touch "$FAKE/rex-gone-$B"
rw
skipped 'alpha (rex Work rex001)' gone && [[ ! -e "$FAKE/sent-rex" ]]; check "rex pane gone (block not found): gone, no keys" $?
wworld rex; wpane "$B" 101 alpha; touch "$FAKE/rex-down"
hook '((now == T0 + 20)) && rm "$FAKE/rex-down"'
rw
[[ "$(ask_at "$B")" == $((T0 + 20)) ]] && grep -qF 'alpha (rex Work rex001) — waiting: Rex does not answer' "$LOG" \
  && restarted 'alpha (rex Work rex001)'
check "Rex does not answer: waits, not gone" $?
wworld rex; wpane "$B" 101 alpha
hook "((now == T0 + 30)) && touch \"\$FAKE/rex-gone-$B\""
rw
skipped 'alpha (rex Work rex001)' gone && grep -qF 'alpha (rex Work rex001) — gone: its terminal closed after /exit' "$LOG" \
  && grep -qF "relaunch it yourself: $(relaunch_of alpha alpha-block_rex001)" "$LOG" && ! grep -q "^$B claude --name" "$FAKE/sent-rex"
check "rex pane closed after /exit: gone, no relaunch keys, command logged" $?
wworld rex; wpane "$B" 101 alpha
hook '((now == T0 + 30)) && touch "$FAKE/rex-down"'
rw
skipped 'alpha (rex Work rex001)' 'relaunch failed' && grep -qF "relaunch it yourself: $(relaunch_of alpha alpha-block_rex001)" "$LOG" \
  && ! grep -q "^$B claude --name" "$FAKE/sent-rex"
check "Rex stops after /exit, shell alive: relaunch failed, command logged" $?
wworld rex; wpane "$B" 101 alpha; touch "$FAKE/rex-keyfail-$B"
rw
skipped 'alpha (rex Work rex001)' 'request not submitted' && [[ "$(wc -l <"$FAKE/sent-rex" | tr -d ' ')" == 1 ]] \
  && grep -q "^$B \[kit-update restart " "$FAKE/sent-rex"
check "rex Enter fails: request not submitted, no more keys" $?

wworld rex; wpane "$B" 101 alpha
hook "cp '$LOCK/owner' '$FAKE/owner-seen'"
REX_BLOCK=block:w9 KIT_FAKE_REAL_SLEEP=0 sh -c 'echo $$ >"$FAKE/wpid"
  printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n" $$ 1 $$ $$ "??" "Thu Oct  2 07:43:00 2026" "bash restart-worker.sh state.TOK" >>"$FAKE/procs"
  exec /bin/bash "$1" "$2"' sh "$here/restart-worker.sh" "$WST" >"$FAKE/wout" 2>&1
[[ "$(cat "$FAKE/owner-seen" 2>/dev/null)" == "TOK $(cat "$FAKE/wpid") block:w9"$'\ncmd bash restart-worker.sh state.TOK' ]]
check "owner (rex): the worker's REX_BLOCK" $?

! test -e "$FAKE/real-hc-called"; check "the real hc is never called" $?
! test -e "$FAKE/real-rex-called"; check "the real rex is never called" $?

((fails)) && { echo "$fails failed"; exit 1; }
echo "all passed"
