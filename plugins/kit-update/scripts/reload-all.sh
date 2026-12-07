#!/usr/bin/env bash
# kit-update reload — type /reload-plugins into every idle Claude Code session in tmux, herdr-core or Rex.
#
# A session only loads updated plugins after /reload-plugins, and nothing can
# run it from outside. When Claude runs in tmux, herdr-core (hc) or Rex, this types it for you:
#   tmux:  1. lists every tmux pane      (tmux list-panes -a)
#          2. keeps the Claude Code ones (the process is named after its version, or `claude`)
#          3. reads each one's screen and skips it unless it is idle with an empty prompt
#   hc:    1. lists the Claude terminals (hc ls), only when herdr-core is already running: hc would start it
#          2. skips any whose status is working or blocked (hc knows busy and open questions) or that has
#             something else in front than Claude Code (a tmux client, say)
#          3. reads each one's screen (hc-screen.pl) and skips it unless the prompt is empty
#   rex:   1. lists the terminal panes of every Rex session, only when this machine's Rex server answers with
#             autostart off: any rex command would start one
#          2. keeps those with Claude Code in front (named as in tmux) and skips any whose own status report
#             (the root program_status record) says working or blocked
#          3. reads each one's screen (rex capture --format=vt) and skips it unless the prompt is empty
#   then types /reload-plugins + Enter into the rest.
#
# Skipped, never typed into: the pane this runs from ($TMUX_PANE, $HC_TERMINAL_ID or $REX_BLOCK outside tmux), a turn in
# progress, an open question or dialog (Enter would answer it), a half-typed prompt. The screen check is
# a reading of the UI: when unsure, it skips.
#
# Usage: reload-all.sh   (no options)
# Exit code: 0, also when there is no tmux, herdr-core or Rex server.

set -uo pipefail

TMUX_BIN="${KIT_UPDATE_TMUX_BIN:-tmux}"  # override for testing

if [[ -t 1 ]]; then
  B=$'\e[1m'; G=$'\e[32m'; N=$'\e[0m'
else
  B=; G=; N=
fi

source "$(dirname "$0")/pane-lib.sh"

reloaded=() skipped=() found=0

if panes=$("$TMUX_BIN" list-panes -a -F '#{pane_id}	#{session_name}:#{window_index}.#{pane_index}	#{pane_current_command}' 2>/dev/null); then
  found=1
  while IFS=$'\t' read -r id name cmd; do
    [[ -z "$id" ]] && continue
    if [[ ! "$cmd" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$cmd" != claude ]]; then
      continue # not Claude Code: not worth listing
    fi
    if [[ "$id" == "${TMUX_PANE:-}" ]]; then
      skipped+=("$name — this session: run /reload-plugins here yourself")
      continue
    fi

    screen=$("$TMUX_BIN" capture-pane -p -e -t "$id" 2>/dev/null | screen_tail)
    case "$(screen_state "$screen")" in
      busy) skipped+=("$name — busy"); continue ;;
      question) skipped+=("$name — waiting on a question"); continue ;;
      draft) skipped+=("$name — prompt not empty or not found"); continue ;;
    esac

    "$TMUX_BIN" send-keys -t "$id" -l '/reload-plugins' && "$TMUX_BIN" send-keys -t "$id" Enter \
      && reloaded+=("$name") || skipped+=("$name — send-keys failed")
  done <<<"$panes"
fi

# Inside tmux, HC_TERMINAL_ID may be left over from the hc tab that started it: it is no terminal of ours.
me=; [[ -z "${TMUX:-}" ]] && me=${HC_TERMINAL_ID:-}

if hc_up && terms=$(hc_call ls --json 2>/dev/null); then
  found=1
  while IFS=$'\x1f' read -r t status name; do
    [[ -z "$t" ]] && continue
    if [[ "$t" == "$me" ]]; then
      skipped+=("$name — this session: run /reload-plugins here yourself")
      continue
    fi

    # hc lists the terminal's agent even when a tmux client is in front of it, and keys would go to that
    if ! info=$(hc_call get "$t" --json 2>/dev/null); then
      skipped+=("$name — herdr-core does not answer")
      continue
    fi
    front=$(jq -r '.foreground.name // empty' <<<"$info" 2>/dev/null)
    if [[ ! "$front" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$front" != claude ]]; then
      skipped+=("$name — Claude Code is not in front (${front:-nothing})")
      continue
    fi

    case "$(hc_state "$t" "$status")" in
      busy) skipped+=("$name — busy"); continue ;;
      question) skipped+=("$name — waiting on a question"); continue ;;
      draft) skipped+=("$name — prompt not empty or not found"); continue ;;
      unreadable) skipped+=("$name — screen unreadable"); continue ;;
    esac

    hc_call send "$t" '/reload-plugins' >/dev/null 2>&1 \
      && reloaded+=("$name") || skipped+=("$name — hc send failed")
  done < <(jq -r '.terminals[] | select(.agent == "claude-code" and .state == "live" and (.address | contains("/") | not))
    | [.address, (.status // ""),
       ((.name | select(. != "")) // (.where | select(. != "")) // ((.cwd // "") | split("/") | last)) + " (hc " + .address + ")"]
    | join("\u001f")' <<<"$terms")
fi

# Inside tmux, REX_BLOCK may be left over from the Rex pane that started it, like HC_TERMINAL_ID.
me_rex=; [[ -z "${TMUX:-}" ]] && me_rex=${REX_BLOCK:-}

if sessions=$(rex_call ls --json 2>/dev/null); then
  found=1
  while IFS=$'\x1f' read -r s label; do
    [[ -z "$s" ]] && continue
    blocks=$(rex_call block ls -s "$s" --json 2>/dev/null) || continue
    while IFS= read -r b; do
      [[ -z "$b" ]] && continue
      proc=$(rex_call block call -s "$s" -b "$b" process 2>/dev/null) || continue
      front=$(jq -r '.foreground.name // empty' <<<"$proc" 2>/dev/null)
      if [[ ! "$front" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$front" != claude ]]; then
        continue # not Claude Code (or a tmux client, which the tmux side covers): not worth listing
      fi
      dir=$(jq -r '(.foreground.cwd // "") | split("/") | last' <<<"$proc" 2>/dev/null)
      name="${dir:-claude} (rex $label ${b: -6})"
      if [[ "$b" == "$me_rex" ]]; then
        skipped+=("$name — this session: run /reload-plugins here yourself")
        continue
      fi

      if ! st=$(rex_call block call -s "$s" -b "$b" program_status 2>/dev/null); then
        skipped+=("$name — Rex does not answer")
        continue
      fi
      status=$(jq -r '[.records[]? | select(.id == null)][0].state // ""' <<<"$st" 2>/dev/null)
      case "$(rex_state "$s" "$b" "$status")" in
        busy) skipped+=("$name — busy"); continue ;;
        question) skipped+=("$name — waiting on a question"); continue ;;
        draft) skipped+=("$name — prompt not empty or not found"); continue ;;
        unreadable) skipped+=("$name — screen unreadable"); continue ;;
      esac

      rex_call send -s "$s" -b "$b" '/reload-plugins' >/dev/null 2>&1 \
        && rex_call send-key -s "$s" -b "$b" enter >/dev/null 2>&1 \
        && reloaded+=("$name") || skipped+=("$name — rex send failed")
    done < <(jq -r '.blocks[]? | select(.creator_name == "com.superlogical.terminal") | .block_id' <<<"$blocks" 2>/dev/null)
  done < <(jq -r '.sessions[]? | [.session_id, (.label // "")] | join("\u001f")' <<<"$sessions" 2>/dev/null)
fi

if ((!found)); then
  echo "No tmux, herdr-core or Rex server — run /reload-plugins in each Claude Code session yourself."
  exit 0
fi

printf '%sSummary%s  reloaded: %s%d%s · skipped: %d\n' "$B" "$N" "$G" "${#reloaded[@]}" "$N" "${#skipped[@]}"
((${#reloaded[@]})) && { echo "  Reloaded:"; printf '    - %s\n' "${reloaded[@]}"; }
((${#skipped[@]})) && { echo "  Skipped:"; printf '    - %s\n' "${skipped[@]}"; }
exit 0
