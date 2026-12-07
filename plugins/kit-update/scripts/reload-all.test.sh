#!/usr/bin/env bash
# Self-check for reload-all.sh against a fake tmux and a fake hc: which panes and terminals get keys, which are skipped;
# and for pane-lib.sh's prompt_empty on single input lines and esc on escape codes.
# Run: bash plugins/kit-update/scripts/reload-all.test.sh

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
FAKE=$(mktemp -d "${TMPDIR:-/tmp}/kit-reload-test.XXXXXX")
trap 'rm -rf "$FAKE"' EXIT
# the herdr-core terminal this runs in must not leak into the runs below
unset HC_TERMINAL_ID TMUX TMUX_PANE
# nor the Rex pane: with these, a real rex would find the real server and panes
unset REX_BLOCK REX_SESSION REX_SERVER

cat >"$FAKE/tmux" <<'EOF'
#!/usr/bin/env bash
# fake tmux: panes from $FAKE/panes, screens from $FAKE/screen-<id> (escape codes only with -e, as tmux), keys logged to $FAKE/sent
case "$1" in
  list-panes) [[ -f "$FAKE/panes" ]] && cat "$FAKE/panes" ;;
  capture-pane) # capture-pane -p [-e] -t ID
    if [[ " $* " == *" -e "* ]]; then cat "$FAKE/screen-${!#}"; else sed $'s/\e\\[[0-9;:]*m//g' "$FAKE/screen-${!#}"; fi ;;
  send-keys) shift; echo "$*" >>"$FAKE/sent" ;;
esac
EOF
cat >"$FAKE/hc" <<'EOF'
#!/usr/bin/env bash
# fake hc: ls --json prints $FAKE/terms (no file = exit 1), get T --json prints $FAKE/hget-T (else a Claude in front;
# exit 1 with $FAKE/getfail-T), send T TEXT logs "T TEXT" to $FAKE/sent-hc (exit 1 with $FAKE/sendfail-T), connect
# (the default screen reader) leaves $FAKE/connected and exits 1; every call logs HC_TERMINAL_ID to $FAKE/hc-env
echo "${HC_TERMINAL_ID-unset}" >>"$FAKE/hc-env"
case "$1" in
  ls) [[ -f "$FAKE/terms" ]] && cat "$FAKE/terms" ;;
  get)
    [[ -f "$FAKE/getfail-$2" ]] && exit 1
    if [[ -f "$FAKE/hget-$2" ]]; then cat "$FAKE/hget-$2"; else echo '{"state":"live","foreground":{"name":"2.1.309","pid":1}}'; fi ;;
  send) [[ -f "$FAKE/sendfail-$2" ]] && exit 1; echo "$2 $3" >>"$FAKE/sent-hc" ;;
  connect) touch "$FAKE/connected"; exit 1 ;;
esac
EOF
cat >"$FAKE/pgrep" <<'EOF'
#!/usr/bin/env bash
# fake pgrep for herdr-core: exit 2 with $FAKE/pgrep-broken, 0 with $FAKE/core-up, else 1
[[ -f "$FAKE/pgrep-broken" ]] && exit 2
[[ -f "$FAKE/core-up" ]]
EOF
cat >"$FAKE/screen" <<'EOF'
#!/usr/bin/env bash
# fake hc-screen.pl: what the reader prints for terminal $1, from $FAKE/hscreen-<t> (no file = unreadable)
cat "$FAKE/hscreen-$1"
EOF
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
# a hc on PATH is the real one: nothing here may reach it
mkdir "$FAKE/guard"
printf '#!/usr/bin/env bash\necho "$*" >>"$FAKE/real-hc-called"\nexit 1\n' >"$FAKE/guard/hc"
printf '#!/usr/bin/env bash\necho "$*" >>"$FAKE/real-rex-called"\nexit 1\n' >"$FAKE/guard/rex" # nor the real rex
chmod +x "$FAKE/tmux" "$FAKE/hc" "$FAKE/pgrep" "$FAKE/screen" "$FAKE/guard/hc" "$FAKE/rex" "$FAKE/guard/rex"
export FAKE PATH="$FAKE/guard:$PATH" KIT_UPDATE_TMUX_BIN="$FAKE/tmux" KIT_UPDATE_HC_BIN="$FAKE/hc" \
  KIT_UPDATE_PGREP_BIN="$FAKE/pgrep" KIT_UPDATE_SCREEN_BIN="$FAKE/screen" KIT_UPDATE_REX_BIN="$FAKE/rex"
touch "$FAKE/core-up" "$FAKE/rex-down" # Rex stays down until its own section

fails=0
check() { # $1 = label, $2 = condition result
  if [[ "$2" == 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

# pane-lib: prompt_empty, in this locale and in C (a tmux server started without LANG has no UTF-8 locale).
# Claude Code 2.1.309's input line: tmux 3.8 capture-pane -e writes ESC[39m ❯ NBSP <typed>, a herdr-core first paint
# ❯ NBSP ESC[0m ESC[2m <suggestion> ESC[0m \r. The tmux suggestion is built the same way (none captured yet).
source "$here/pane-lib.sh"
pe() { # LABEL empty|draft LINE
  local loc r
  for loc in '' C; do
    (if [[ -n "$loc" ]]; then export LC_ALL=$loc; fi; prompt_empty "$3"); r=$?
    [[ ("$2" == empty && $r == 0) || ("$2" == draft && $r == 1) ]]; check "prompt_empty${loc:+ (LC_ALL=$loc)}: $1" $?
  done
}
e=$'\e' nb=$'\xc2\xa0' sg='คำรหัสของ session นี้คืออะไร'
pe "tmux empty line behind its colour code" empty "$e[39m❯$nb"
pe "tmux typed line behind its colour code" draft "$e[39m❯${nb}abc"
pe "tmux suggestion" empty "$e[39m❯$nb$e[2m$sg$e[0m"
pe "hc suggestion" empty "❯$nb$e[0m$e[2m$sg$e[0m"$'\r'
pe "dim set by a combined 0;2" empty "$e[39m❯$nb$e[0;2m$sg$e[0m"
pe "typed after 22 ends the dim" draft "$e[39m❯$nb$e[2m$sg$e[22mabc"
pe "typed after a dim run" draft "$e[39m❯$nb$e[2m$sg$e[0m abc"

# esc: two-character escapes (the reset a first paint starts with) go too, while CSI and OSC stay with their own rules
for loc in '' C; do
  got=$(if [[ -n "$loc" ]]; then export LC_ALL=$loc; fi; screen_awk '{ print esc($0) }' <<<$'\e[?1l\e>\e(B\e[9G\eH\e[17G\eHtext\e7\e8')
  [[ "$got" == text ]]; check "esc drops two-character escapes${loc:+ (LC_ALL=$loc)}" $?
done
got=$(screen_awk '{ print esc($0) }' <<<$'\e[!p\e[=0;1u\e[3g\e]7;file://h/x\e\\text\e]2;t\a\e[1m')
[[ "$got" == text ]]; check "esc still drops CSI and ST- or BEL-terminated OSC" $?
# a Rex VT capture draws some spaces as cursor-forward (ESC[nC): they must stay gaps between words
[[ $(screen_state $'\u273b Percolating\u2026\e[1C(esc\e[1Cto\e[1Cinterrupt)\n\u276f ') == busy ]]; check "esc: cursor-forward gaps keep 'esc to interrupt' busy" $?
[[ $(screen_state $'\e[1CDo\e[1Cyou\e[1Cwant\e[1Cto\e[2Cproceed?\n\e[1C\u276f 1. Yes') == question ]]; check "esc: cursor-forward gaps keep 'Do you want' a question" $?

# neither tmux nor herdr-core
out=$(bash "$here/reload-all.sh")
grep -q 'No tmux, herdr-core or Rex server' <<<"$out"; check "no server: says so" $?

# herdr-core only
live='"agent":"claude-code","state":"live"'
jq -sc '{terminals: .}' >"$FAKE/terms" <<EOF
{"address":"t1",$live,"status":"idle","name":"alpha","cwd":"/x/alpha"}
{"address":"t2",$live,"status":"done","where":"beta / 1","cwd":"/x/beta"}
{"address":"t3",$live,"status":"working","cwd":"/x/busy"}
{"address":"t4",$live,"status":"blocked","cwd":"/x/ask"}
{"address":"t5",$live,"status":"idle","cwd":"/x/draft"}
{"address":"t6",$live,"status":"idle","cwd":"/x/self"}
{"address":"t7","agent":"zsh","state":"live","cwd":"/x/shell"}
{"address":"t8",$live,"status":"error","cwd":"/x/err"}
{"address":"t9",$live,"status":"idle","cwd":"/x/paint"}
{"address":"t10",$live,"cwd":"/x/spin"}
{"address":"t11",$live,"status":"idle","cwd":"/x/typed"}
{"address":"t12",$live,"status":"idle","cwd":"/x/nofile"}
{"address":"t13","agent":"claude-code","state":"finished","status":"done","cwd":"/x/gone"}
{"address":"m1/t3",$live,"status":"idle","cwd":"/x/slash"}
{"address":"t14",$live,"status":"idle","where":"","cwd":"/x/gamma"}
{"address":"t15",$live,"status":"idle","cwd":"/x/sendfail"}
{"address":"t16",$live,"status":"idle","cwd":"/x/blank"}
{"address":"t17",$live,"status":"idle","cwd":"/x/pad"}
{"address":"t18",$live,"status":"done","cwd":"/x/front"}
EOF
printf '⏺ done\n❯ \n  ⏵⏵ auto mode on\n' >"$FAKE/hscreen-t1"
printf '❯ Try "how does <filepath> work?"\n' >"$FAKE/hscreen-t2"
printf '❯ \n⏺ answer\n❯ half typed\n' >"$FAKE/hscreen-t5"
for t in t6 t8 t14 t15 t18; do printf '❯ \n' >"$FAKE/hscreen-$t"; done
# a first paint as hc-screen.pl prints it: the reset codes stick to the first row, the suggestion is dim, no \r
printf '\e[?1l\e>\e(B\e[H\e[2J\e[9G\eH\e[17G\eH⏺ done\n\n❯\xc2\xa0\e[0m\e[2mคำรหัสของ session นี้คืออะไร\e[0m\n' >"$FAKE/hscreen-t9"
printf '✻ Percolating… (esc to interrupt)\n❯ \n' >"$FAKE/hscreen-t10"
printf '❯\xc2\xa0\e[38;5;2mhalf typed\e[39m\n' >"$FAKE/hscreen-t11" # colour 2 (green) is not dim
: >"$FAKE/hscreen-t16" # read fine, nothing on it
{ printf '❯\xc2\xa0\n'; for i in {1..20}; do printf '\e[0m\xc2\xa0\n'; done; } >"$FAKE/hscreen-t17" # blank lines
touch "$FAKE/sendfail-t15"
printf '{"state":"live","foreground":{"name":"tmux","pid":2}}\n' >"$FAKE/hget-t18"

out=$(HC_TERMINAL_ID=t6 bash "$here/reload-all.sh")
sent=$(cat "$FAKE/sent-hc" 2>/dev/null)

! grep -q 'No tmux, herdr-core or Rex server' <<<"$out"; check "hc only: no 'no server' message" $?
for t in t1 t2 t8 t9 t14 t17; do
  grep -qx "$t /reload-plugins" <<<"$sent"; check "hc $t gets /reload-plugins" $?
done
for t in t3 t4 t5 t6 t7 t10 t11 t12 t13 m1/t3 t15 t16 t18; do
  ! grep -q "^$t " <<<"$sent"; check "no text sent to hc $t" $?
done
grep -q 'alpha (hc t1)' <<<"$out"; check "hc terminal shown by its name" $?
grep -q 'beta / 1 (hc t2)' <<<"$out"; check "hc terminal shown by where without a name" $?
grep -q 'gamma (hc t14)' <<<"$out"; check "hc empty where counts as none: shown by its folder" $?
grep -q 'busy (hc t3) — busy' <<<"$out"; check "hc working is reported busy" $?
grep -q 'ask (hc t4) — waiting on a question' <<<"$out"; check "hc blocked is reported" $?
grep -q 'draft (hc t5) — prompt not empty or not found' <<<"$out"; check "hc half-typed prompt is reported" $?
grep -q 'self (hc t6) — this session' <<<"$out"; check "hc own terminal is reported" $?
grep -q 'spin (hc t10) — busy' <<<"$out"; check "hc without a status: the screen says busy" $?
grep -q 'typed (hc t11) — prompt not empty' <<<"$out"; check "hc typed (not dim) text is a draft" $?
grep -q 'nofile (hc t12) — screen unreadable' <<<"$out"; check "hc unreadable screen is reported" $?
grep -q 'sendfail (hc t15) — hc send failed' <<<"$out"; check "hc send failure is reported" $?
grep -q 'blank (hc t16) — prompt not empty or not found' <<<"$out"; check "hc screen that reads but holds nothing is not idle" $?
grep -q 'front (hc t18) — Claude Code is not in front (tmux)' <<<"$out"; check "hc terminal with tmux in front is reported" $?
! grep -qE 'shell|gone|slash' <<<"$out"; check "hc non-Claude, finished and nested terminals are not listed" $?
grep -q 'reloaded: 6 · skipped: 10' <<<"$out"; check "hc summary counts" $?
[[ -s "$FAKE/hc-env" ]] && ! grep -qvx unset "$FAKE/hc-env"; check "hc never sees HC_TERMINAL_ID" $?
rm -f "$FAKE/sent-hc" "$FAKE/hc-env"

# when hc may be called at all (pgrep finds herdr-core or not); the terminals above are still listed
rm "$FAKE/core-up"
out=$(bash "$here/reload-all.sh")
grep -q 'No tmux, herdr-core or Rex server' <<<"$out"; check "no core: says so" $?
! test -e "$FAKE/hc-env"; check "no core: hc never called" $?
out=$(HC_TERMINAL_ID=t6 bash "$here/reload-all.sh")
! test -e "$FAKE/hc-env"; check "core down, HC_TERMINAL_ID set outside tmux: hc never called" $?
out=$(HC_TERMINAL_ID=t6 TMUX=/x/tmux,1,0 bash "$here/reload-all.sh")
! test -e "$FAKE/hc-env"; check "stale HC_TERMINAL_ID inside tmux: hc never called" $?
touch "$FAKE/pgrep-broken"
out=$(HC_TERMINAL_ID=t6 bash "$here/reload-all.sh")
grep -q 'self (hc t6) — this session' <<<"$out" && grep -q 'reloaded: 6 · skipped: 10' <<<"$out"; check "pgrep unusable, HC_TERMINAL_ID set: still lists" $?
out=$(HC_TERMINAL_ID=t6 KIT_UPDATE_PGREP_BIN="$FAKE/no-such-pgrep" bash "$here/reload-all.sh")
grep -q 'self (hc t6) — this session' <<<"$out" && grep -q 'reloaded: 6 · skipped: 10' <<<"$out"; check "no pgrep, HC_TERMINAL_ID set: still lists" $?
rm -f "$FAKE/hc-env"
out=$(bash "$here/reload-all.sh")
! test -e "$FAKE/hc-env"; check "pgrep unusable, no HC_TERMINAL_ID: hc never called" $?
rm -f "$FAKE/pgrep-broken" "$FAKE/sent-hc"
touch "$FAKE/core-up"
out=$(HC_TERMINAL_ID=t6 TMUX=/x/tmux,1,0 bash "$here/reload-all.sh")
! grep -q 'this session' <<<"$out"; check "HC_TERMINAL_ID inside tmux, core up: t6 is not this session" $?
grep -qx 't6 /reload-plugins' "$FAKE/sent-hc"; check "HC_TERMINAL_ID inside tmux, core up: t6 is reloaded" $?

# hc get fails
printf '{"terminals":[{"address":"t1",%s,"status":"idle","cwd":"/x/alpha"}]}\n' "$live" >"$FAKE/terms"
rm -f "$FAKE/sent-hc"
touch "$FAKE/getfail-t1"
out=$(bash "$here/reload-all.sh")
grep -q 'alpha (hc t1) — herdr-core does not answer' <<<"$out"; check "hc get failure is reported" $?
! test -e "$FAKE/sent-hc"; check "hc get failure: nothing sent" $?
rm -f "$FAKE/getfail-t1"

# the default reader (hc-screen.pl) runs against the fake hc; its failure is an unreadable screen
rm -f "$FAKE/hc-env"
out=$(env -u KIT_UPDATE_SCREEN_BIN bash "$here/reload-all.sh")
test -e "$FAKE/connected"; check "default reader: runs hc-screen.pl against KIT_UPDATE_HC_BIN" $?
grep -q 'alpha (hc t1) — screen unreadable' <<<"$out"; check "default reader: its failure is unreadable" $?
rm -f "$FAKE/terms" "$FAKE/sent-hc" "$FAKE/hc-env"

# tmux only
tab=$'\t'
{
  echo "%1${tab}idle:0.0${tab}2.1.302"
  echo "%2${tab}hint:0.0${tab}claude"
  echo "%3${tab}busy:0.0${tab}2.1.302"
  echo "%4${tab}ask:0.0${tab}2.1.302"
  echo "%5${tab}draft:0.0${tab}2.1.302"
  echo "%6${tab}self:0.0${tab}2.1.302"
  echo "%7${tab}shell:0.0${tab}zsh"
  echo "%8${tab}sugg:0.0${tab}2.1.309"
  echo "%9${tab}typed:0.0${tab}2.1.309"
  echo "%10${tab}spin:0.0${tab}2.1.309"
} >"$FAKE/panes"
printf '❯ old prompt\n⏺ done\n❯ \n  ⏵⏵ auto mode on\n' >"$FAKE/screen-%1"
printf '❯ Try "how does <filepath> work?"\n' >"$FAKE/screen-%2"
printf '● Percolating… (30s · ↓ 2.5k tokens)\n❯ \n' >"$FAKE/screen-%3"
printf ' Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Esc to cancel\n' >"$FAKE/screen-%4"
printf '❯ \n⏺ answer\n❯ half typed\n' >"$FAKE/screen-%5"
printf '❯ \n' >"$FAKE/screen-%6"
printf '❯ \n' >"$FAKE/screen-%7"
# tmux -e bytes of the input line: ESC[39m ❯ NBSP, then a suggested prompt (dim) or typed text
printf '⏺ done\n\e[39m❯\xc2\xa0\e[2mคำรหัสของ session นี้คืออะไร\e[0m\n' >"$FAKE/screen-%8"
printf '\e[39m❯\xc2\xa0\e[38;2;2;90;200mhalf typed\e[39m\n' >"$FAKE/screen-%9" # red 2 of a true colour is not dim
printf '✻ Percolating… \e[2m(esc to \e[1minterrupt)\e[0m\n\e[39m❯\xc2\xa0\e[2mคำรหัส\e[0m\n' >"$FAKE/screen-%10" # dim busy line

out=$(TMUX_PANE=%6 LC_ALL=C bash "$here/reload-all.sh") # C: as in a tmux server started without LANG
sent=$(cat "$FAKE/sent" 2>/dev/null)

grep -q -- '-t %1 -l /reload-plugins' <<<"$sent"; check "idle pane gets /reload-plugins" $?
grep -q -- '-t %1 Enter' <<<"$sent"; check "idle pane gets Enter" $?
grep -q -- '-t %2 -l /reload-plugins' <<<"$sent"; check "empty prompt showing a hint counts as idle" $?
grep -q -- '-t %8 -l /reload-plugins' <<<"$sent"; check "dim suggestion in the prompt counts as idle" $?
for id in %3 %4 %5 %6 %7 %9 %10; do
  ! grep -q -- "-t $id " <<<"$sent"; check "no keys sent to $id" $?
done
grep -q 'busy:0.0 — busy' <<<"$out"; check "busy is reported" $?
grep -q 'ask:0.0 — waiting on a question' <<<"$out"; check "open question is reported" $?
grep -q 'draft:0.0 — prompt not empty' <<<"$out"; check "half-typed prompt is reported" $?
grep -q 'self:0.0 — this session' <<<"$out"; check "own pane is reported" $?
grep -q 'typed:0.0 — prompt not empty' <<<"$out"; check "typed (not dim) text is a draft" $?
grep -q 'spin:0.0 — busy' <<<"$out"; check "dim 'esc to interrupt' still reads busy" $?
! grep -q 'shell' <<<"$out"; check "non-Claude pane is not listed" $?
grep -q 'reloaded: 3 · skipped: 6' <<<"$out"; check "summary counts" $?

# Rex only: the tmux section left its panes behind; hc has no terminals by now
rm -f "$FAKE/panes" "$FAKE/sent" "$FAKE/rex-down" "$FAKE/rex-calls"
term=com.superlogical.terminal
printf '{"sessions":[{"session_id":"s1","label":"Work"},{"session_id":"s2","label":"Personal"}]}\n' >"$FAKE/rex-sessions"
{
  printf '{"blocks":['
  for n in 001 002 003 004 005 006 007 008 010 011 012 014; do printf '{"block_id":"block:rex%s","creator_name":"%s"},' "$n" "$term"; done
  printf '{"block_id":"block:rex013","creator_name":"com.superlogical.viewer"}]}\n'
} >"$FAKE/rex-blocks-s1"
printf '{"blocks":[{"block_id":"block:rex101","creator_name":"%s"},{"block_id":"block:rex102","creator_name":"%s"}]}\n' "$term" "$term" >"$FAKE/rex-blocks-s2"
proc() { printf '{"foreground":{"pid":1,"name":"%s","cwd":"/x/%s"}}\n' "$2" "$3" >"$FAKE/rex-proc-block:rex$1"; } # N NAME FOLDER
st() { printf '{"records":[{"state":"%s","app":"claude-code","effective_app":"claude-code"}]}\n' "$2" >"$FAKE/rex-status-block:rex$1"; }
proc 001 2.1.336 alpha # a child record (a subagent, say) is working; the root record decides
printf '{"records":[{"id":"sub/1","state":"working"},{"state":"idle","app":"claude-code"}]}\n' >"$FAKE/rex-status-block:rex001"
proc 002 claude hint; st 002 done
proc 003 2.1.336 busy; st 003 working
proc 004 2.1.336 ask; st 004 blocked
proc 005 2.1.336 draft; st 005 idle
proc 006 2.1.336 self; st 006 idle
proc 007 zsh shell
proc 008 2.1.336 nofile; st 008 idle
proc 010 2.1.336 spin # no records: the screen decides
proc 011 2.1.336 sendfail; st 011 idle; touch "$FAKE/rex-sendfail-block:rex011"
proc 012 2.1.336 err; st 012 error
proc 014 2.1.336 dialog; st 014 done # a status that doesn't say blocked: the screen must
proc 101 2.1.337 beta; st 101 idle
proc 102 2.1.336 mute; touch "$FAKE/rex-statusfail-block:rex102"
for n in 001 006 011 012 101; do printf '⏺ done\n\e[39m❯\xc2\xa0\n' >"$FAKE/rex-screen-block:rex$n"; done
printf '❯ Try "how does <filepath> work?"\n' >"$FAKE/rex-screen-block:rex002"
printf '❯ \n⏺ answer\n❯ half typed\n' >"$FAKE/rex-screen-block:rex005"
printf '✻ Percolating…\e[1C(esc\e[1Cto\e[1Cinterrupt)\n❯ \n' >"$FAKE/rex-screen-block:rex010" # gaps as Rex draws them
printf '\e[1CDo\e[1Cyou\e[1Cwant\e[1Cto\e[1Cproceed?\n\e[1C❯ 1. Yes\n\e[3C2. No\n' >"$FAKE/rex-screen-block:rex014"

out=$(REX_BLOCK=block:rex006 bash "$here/reload-all.sh")
sent=$(cat "$FAKE/sent-rex" 2>/dev/null)

! grep -q 'No tmux' <<<"$out"; check "rex only: no 'no server' message" $?
for n in 001 002 012 101; do
  grep -qx "block:rex$n /reload-plugins" <<<"$sent" && grep -qx "block:rex$n <enter>" <<<"$sent"; check "rex $n gets /reload-plugins + Enter" $?
done
for n in 003 004 005 006 007 008 010 011 013 014 102; do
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
grep -q 'dialog (rex Work rex014) — waiting on a question' <<<"$out"; check "rex dialog drawn with cursor-forward gaps is a question" $?
grep -q 'mute (rex Personal rex102) — Rex does not answer' <<<"$out"; check "rex status failure" $?
! grep -qE 'shell|rex013' <<<"$out"; check "rex non-Claude and non-terminal panes not listed" $?
! grep -q 'block:rex013' "$FAKE/rex-calls"; check "rex non-terminal block never called" $?
grep -q 'reloaded: 4 · skipped: 9' <<<"$out"; check "rex summary counts" $?
[[ -s "$FAKE/rex-calls" ]] && ! grep -qv -- '^--autostart=false ' "$FAKE/rex-calls"; check "every rex call starts with --autostart=false (and names its pane)" $?

rm -f "$FAKE/sent-rex"
out=$(REX_BLOCK=block:rex006 TMUX=/x/tmux,1,0 bash "$here/reload-all.sh")
grep -qx 'block:rex006 /reload-plugins' "$FAKE/sent-rex" && ! grep -q 'this session' <<<"$out"; check "REX_BLOCK inside tmux is not this session" $?

rm -f "$FAKE/sent-rex" "$FAKE/rex-calls"; touch "$FAKE/rex-down"
out=$(bash "$here/reload-all.sh")
grep -q 'No tmux, herdr-core or Rex server' <<<"$out"; check "rex down: says no server" $?
[[ $(wc -l <"$FAKE/rex-calls") -eq 1 ]] && ! test -e "$FAKE/sent-rex"; check "rex down: one ls, nothing else" $?

# outside a Rex pane rex isn't on PATH: rex_call falls back to the CLI the Rex app installs under HOME
# (PATH here is the system's only, and HOME a fake one, so the real rex is out of reach)
mkdir -p "$FAKE/home/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
printf '#!/usr/bin/env bash\necho "$*" >>"$FAKE/app-rex-called"\n' >"$FAKE/home/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
chmod +x "$FAKE/home/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
(unset KIT_UPDATE_REX_BIN; HOME="$FAKE/home" PATH=/usr/bin:/bin; rex_call ls --json)
grep -qx -- '--autostart=false ls --json' "$FAKE/app-rex-called" 2>/dev/null; check "rex not on PATH: the app's CLI is used" $?
(unset KIT_UPDATE_REX_BIN; HOME="$FAKE/nohome" PATH=/usr/bin:/bin; rex_call ls --json 2>/dev/null); r=$?
((r != 0)); check "no rex anywhere: rex_call fails (Rex is skipped)" $?

! test -e "$FAKE/real-hc-called"; check "the real hc is never called" $?
! test -e "$FAKE/real-rex-called"; check "the real rex is never called" $?

((fails)) && { echo "$fails failed"; exit 1; }
echo "all passed"
