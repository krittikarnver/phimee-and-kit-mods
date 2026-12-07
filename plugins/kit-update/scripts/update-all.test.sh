#!/usr/bin/env bash
# Self-check for update-all.sh against a fake claude CLI: which installs get `plugin update`, which are only listed.
# Run: bash plugins/kit-update/scripts/update-all.test.sh

set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
FAKE=$(mktemp -d "${TMPDIR:-/tmp}/kit-update-test.XXXXXX")
trap 'rm -rf "$FAKE"' EXIT
export FAKE KIT_UPDATE_CLAUDE_BIN="$FAKE/claude"

cat >"$FAKE/claude" <<'EOF'
#!/usr/bin/env bash
# fake claude: plugin list prints $FAKE/list.json, every call is logged to $FAKE/calls, every update is ok
echo "$*" >>"$FAKE/calls"
case "$*" in
  --version) echo '2.1.337 (Claude Code)' ;;
  'plugin list --json') cat "$FAKE/list.json" ;;
  'plugin update '*) echo '{"outcome":"ok"}' ;;
esac
EOF
chmod +x "$FAKE/claude"

fails=0
check() { # $1 = label, $2 = condition result
  if [[ "$2" == 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

# A marketplace install, and one built into Claude Code (scope user, like the real ones): only the first is updatable.
echo '[{"id":"a@mkt","scope":"user","version":"1.0.0"},{"id":"cc-plugin-x@builtin","scope":"user","version":"unknown"}]' \
  >"$FAKE/list.json"
out=$(bash "$here/update-all.sh" --no-marketplaces 2>&1); rc=$?
[[ $rc == 0 ]] && grep -qx 'plugin update a@mkt --scope user --json' "$FAKE/calls" && ! grep -q '@builtin' "$FAKE/calls"
check "a built-in plugin is never updated, the marketplace one is" $?
grep -qx '    - cc-plugin-x@builtin' <<<"$out"; check "a built-in plugin is listed as not updatable here" $?

((fails)) && { echo "$fails failed"; exit 1; }
echo "all passed"
