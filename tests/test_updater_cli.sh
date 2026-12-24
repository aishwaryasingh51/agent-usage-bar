#!/bin/bash
# End-to-end checks of the self-updater engine. Never touches ~/Applications or the real
# ~/Library/Application Support/AgentUsageBar: everything runs against temp dirs.
#
#   tests/test_updater_cli.sh <test-build.app> <normal-build.app> [source-repo-with-tag] [tag]
#
# <test-build.app>   built with   AUB_TEST_BUILD=1 INSTALL_DIR=<dir> ./build.sh
# <normal-build.app> built with   INSTALL_DIR=<dir> ./build.sh
# source-repo        a local clone that has the tag (default ~/Documents/agent-usage-bar, tag v<VERSION file>)
set -u
TESTAPP="${1:?test-build .app}"; NORMAL="${2:?normal-build .app}"
SRC="${3:-$HOME/Documents/agent-usage-bar}"; TAG="${4:-v$(sed -n 1p "$(dirname "$0")/../VERSION")}"
TB="$TESTAPP/Contents/MacOS/AgentUsageBar"; NB="$NORMAL/Contents/MacOS/AgentUsageBar"
W="$(mktemp -d "${TMPDIR:-/tmp}/aub-cli-test.XXXXXX")"; W="$(cd "$W" && pwd -P)"
trap 'for p in $(pgrep -f "$(basename "$W")" 2>/dev/null); do kill "$p" 2>/dev/null; done; rm -rf "$W"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   $*"; }
bad() { fail=$((fail + 1)); echo "FAIL $*"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

# --- basics on both builds
for b in "$TB" "$NB"; do
  check "$(basename "$(dirname "$(dirname "$(dirname "$b")")")") --version" '[ "$("$b" --version)" = "Agent Usage Bar $(sed -n 1p "$(dirname "$0")/../VERSION")" ]'
  out="$("$b" --selftest 2>&1)"; check "selftest ($out)" 'echo "$out" | grep -Eq "selftest: ([0-9]+)/\1 passed"'
  check "--check-icons" '"$b" --check-icons | grep -q "claude:"'
done

# --- --help / -h print usage and exit 0 without starting the GUI (guarded: kill after 10s)
for flag in --help -h; do
  for b in "$TB" "$NB"; do
    "$b" "$flag" >"$W/help.out" 2>&1 & hp=$!
    ( sleep 10; kill -9 $hp 2>/dev/null ) & wd=$!
    wait $hp; rc=$?
    pkill -P $wd 2>/dev/null; kill $wd 2>/dev/null; wait $wd 2>/dev/null
    [ "$b" = "$TB" ] && lbl=test || lbl=normal
    check "$lbl build $flag: usage, exit 0" '[ $rc = 0 ] && grep -q "^Usage: AgentUsageBar" "$W/help.out"'
  done
done

# --- release build has no test hooks compiled in (and its CLI ignores them)
# (Short literals such as AUB_SUPPORT_DIR are stored inline by Swift, so only longer ones are greppable;
# the behavioural check below covers AUB_UPDATE_REPO and --fake-version.)
for s in AUB_OPEN_CMD AUB_SETTLE_SECONDS update-swap-test AUB_REMOTE_BASE_DIR AUB_FAKE_ANSWERS_FILE; do
  check "test build contains '$s'" 'strings "$TB" | grep -q -- "$s"'
  check "normal build does not contain '$s'" '! strings "$NB" | grep -q -- "$s"'
done
out="$(AUB_UPDATE_REPO=evil/repo "$NB" --update-check --fake-version 0.0.1 2>&1)"
check "normal build ignores AUB_UPDATE_REPO and --fake-version" 'echo "$out" | grep -q "repo: ohmygodjim/agent-usage-bar" && ! echo "$out" | grep -q "current: 0.0.1"'

# --- update check against the real repo (network)
out="$("$TB" --update-check 2>&1)"; echo "$out" | sed 's/^/     /'
check "update-check: reports a latest tag" 'echo "$out" | grep -Eq "^latest: v[0-9]+\.[0-9]+\.[0-9]+"'
out="$("$TB" --update-check --fake-version 0.2.1 2>&1)"
check "update-check with --fake-version 0.2.1: newer yes" 'echo "$out" | grep -q "newer: yes"'

# --- git follows a moved repository (network; a long-renamed public repo) with the updater's hermetic settings,
# and origin keeps the old URL, so the checkout guard still matches an existing checkout.
mgit() { env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 git -c core.hooksPath=/dev/null -c credential.helper= -c protocol.allow=never -c protocol.https.allow=always "$@"; }
OLD=https://github.com/zeit/ms.git
check "moved repo: clone through the redirect" 'mgit clone --quiet -- "$OLD" "$W/moved"'
check "moved repo: fetch in the existing checkout" 'mgit -C "$W/moved" fetch --quiet --tags --force origin'
check "moved repo: origin still the old URL" '[ "$(mgit -C "$W/moved" config --get remote.origin.url)" = "$OLD" ]'

# --- dry-run with a hostile global git setup: must pass twice in a row
H="$W/home"; mkdir -p "$H/hooks"
cat >"$H/hooks/post-checkout" <<'EOF'
#!/bin/sh
echo "GLOBAL HOOK RAN" >&2
exit 1
EOF
chmod +x "$H/hooks/post-checkout"
cat >"$H/.gitconfig" <<EOF
[url "git@github.com:"]
	insteadOf = https://github.com/
[url "ssh://nowhere.invalid/"]
	insteadOf = $SRC
[core]
	hooksPath = $H/hooks
	fsmonitor = true
[credential]
	helper = !echo password=leaked
EOF
S="$W/support"
for n in 1 2; do
  out="$(HOME="$H" AUB_SUPPORT_DIR="$S" "$TB" --update-dry-run --update-tag "$TAG" --update-source "$SRC" 2>&1)"
  echo "$out" | grep -E "^(stage|RESULT|tag)" | sed 's/^/     /'
  check "dry-run $n (hostile global git config) succeeds" 'echo "$out" | grep -q "^RESULT: ok tag=$TAG"'
  check "dry-run $n: global hook did not run" '! grep -q "GLOBAL HOOK RAN" "$S/logs/update.log"'
  check "dry-run $n: lock released" '[ ! -e "$S/update.lock" ]'
done
check "dry-run: staged app is verified $TAG" '"$S/staging/AgentUsageBar.app/Contents/MacOS/AgentUsageBar" --version | grep -q "${TAG#v}"'
check "dry-run: checkout remote is the raw configured path" '[ "$(git -C "$S/src" config --get remote.origin.url)" = "$SRC" ]'

# --- the account is renamed: canned check answers and local repositories stand in for GitHub
R="$W/remotes"; A="$W/answers"; SM="$W/support-move"; CO="$SM/src"
# A 0.3.4-style app still set to the old account name, following the rename.
OLDS=aishwaryasingh51/agent-usage-bar; NEWS=ohmygodjim/agent-usage-bar
git clone --quiet --bare "$SRC" "$R/$OLDS.git"; git clone --quiet --bare "$SRC" "$R/$NEWS.git"
tagloc() { echo "https://github.com/$1/releases/tag/$TAG"; }
moved_answers() { printf '/%s/releases/latest 301 https://github.com/%s/releases/latest\n/%s/releases/latest 302 %s\n' "$OLDS" "$NEWS" "$NEWS" "$(tagloc $NEWS)" >"$A"; rm -f "$A.requests"; }
dry() { AUB_SUPPORT_DIR="$SM" AUB_REMOTE_BASE_DIR="$R" AUB_FAKE_ANSWERS_FILE="$A" AUB_UPDATE_REPO="$1" "$TB" --update-dry-run 2>&1; }
pinned() { /usr/libexec/PlistBuddy -c 'Print :AUBUpdateRepo' "$SM/staging/AgentUsageBar.app/Contents/Info.plist"; }
origin() { git -C "$CO" config --get remote.origin.url; }
printf '/%s/releases/latest 302 %s\n' "$OLDS" "$(tagloc $OLDS)" >"$A"
out="$(dry $OLDS)"
check "before the move: builds and stays on the old name" 'echo "$out" | grep -q "^RESULT: ok" && [ "$(pinned)" = $OLDS ] && [ "$(origin)" = "$R/$OLDS.git" ]'
moved_answers
echo note >"$CO/local.txt"; out="$(dry $OLDS)"
check "moved, dirty checkout: refused, origin unchanged" 'echo "$out" | grep -q "has local changes" && [ "$(origin)" = "$R/$OLDS.git" ]'
rm "$CO/local.txt"; git -C "$CO" remote set-url origin "$R/other/agent-usage-bar.git"; out="$(dry $OLDS)"
check "moved, foreign origin: refused, origin unchanged" 'echo "$out" | grep -q "different repository" && [ "$(origin)" = "$R/other/agent-usage-bar.git" ]'
git -C "$CO" remote set-url origin "$R/$OLDS.git"; mv "$SM/staging/.aub-staging" "$W/marker"; out="$(dry $OLDS)"
check "moved, update fails after migrating: origin already new" 'echo "$out" | grep -q "RESULT: FAILED" && [ "$(origin)" = "$R/$NEWS.git" ]'
mv "$W/marker" "$SM/staging/.aub-staging"; out="$(dry $OLDS)"
check "moved, retry from the old app succeeds" 'echo "$out" | grep -q "^RESULT: ok"'
check "moved: new build is pinned to the new name" '[ "$(pinned)" = $NEWS ]'
check "moved: migration is logged" 'grep -q "moved from $OLDS to $NEWS" "$SM/logs/update.log"'
printf '/%s/releases/latest 302 %s\n' "$NEWS" "$(tagloc $NEWS)" >"$A"; rm -f "$A.requests"; rm -rf "$R/$OLDS.git"
out="$(dry $NEWS)"
check "second update: works on the new name alone" 'echo "$out" | grep -q "^RESULT: ok" && [ "$(pinned)" = $NEWS ] && [ "$(origin)" = "$R/$NEWS.git" ]'
check "second update: nothing asked of the old name" '[ -s "$A.requests" ] && ! grep -q aishwaryasingh51 "$A.requests"'

# --- a staging dir the updater did not create is never deleted
S2="$W/support2"; mkdir -p "$S2/staging"; echo keep >"$S2/staging/precious.txt"
out="$(AUB_SUPPORT_DIR="$S2" "$TB" --update-dry-run --update-tag "$TAG" --update-source "$SRC" 2>&1)"
check "foreign staging folder: refused and kept" 'echo "$out" | grep -q "RESULT: FAILED" && [ -f "$S2/staging/precious.txt" ]'

# --- a stale lock is cleared, a live one blocks
S3="$W/support3"; mkdir -p "$S3/update.lock"; echo 999999 >"$S3/update.lock/pid"
out="$(AUB_SUPPORT_DIR="$S3" "$TB" --update-dry-run --update-tag v9.9.9 --update-source "$SRC" 2>&1)"
check "stale lock cleared (fails later on the missing tag, not on the lock)" 'echo "$out" | grep -q "RESULT: FAILED" && ! echo "$out" | grep -q "already running"'
sleep 60 & LP=$!
mkdir -p "$S3/update.lock"; echo $LP >"$S3/update.lock/pid"
out="$(AUB_SUPPORT_DIR="$S3" "$TB" --update-dry-run --update-tag "$TAG" --update-source "$SRC" 2>&1)"
check "live lock blocks a second update" 'echo "$out" | grep -q "already running"'
check "blocked run leaves the holder's lock intact" '[ "$(cat "$S3/update.lock/pid")" = "$LP" ]'
mkdir -p "$S3/update.lock"; rm -f "$S3/update.lock/pid"
out="$(AUB_SUPPORT_DIR="$S3" "$TB" --update-dry-run --update-tag "$TAG" --update-source "$SRC" 2>&1)"
check "fresh lock with no pid yet counts as live" 'echo "$out" | grep -q "already running" && [ -d "$S3/update.lock" ]'
rmdir "$S3/update.lock" 2>/dev/null
kill $LP 2>/dev/null

# --- swap launched by the app (test build) hands the right arguments to the helper
mkfake() { mkdir -p "$1/Contents/MacOS"; cp /bin/sleep "$1/Contents/MacOS/AgentUsageBar"; codesign --force --sign - "$1/Contents/MacOS/AgentUsageBar" >/dev/null 2>&1; echo "$2" >"$1/TAG"; touch "$1/GOOD"; }
cat >"$W/open.sh" <<'EOF'
#!/bin/bash
[ -e "$1/GOOD" ] && { nohup "$1/Contents/MacOS/AgentUsageBar" 600 >/dev/null 2>&1 & }
exit 0
EOF
chmod +x "$W/open.sh"
S4="$W/support4"; INST="$W/Apps/AgentUsageBar.app"; STG="$W/stg/AgentUsageBar.app"
mkdir -p "$W/Apps"; cp -R "$TESTAPP" "$INST"; echo old >"$INST/TAG"; mkfake "$STG" new
AUB_SUPPORT_DIR="$S4" AUB_OPEN_CMD="$W/open.sh" AUB_SETTLE_SECONDS=1 "$INST/Contents/MacOS/AgentUsageBar" --update-swap-test "$STG" >/dev/null 2>&1
sleep 8
check "app-launched swap: new installed, old backed up in support/previous" '[ "$(cat "$INST/TAG")" = new ] && [ "$(cat "$S4/previous/AgentUsageBar.app/TAG")" = old ]'
check "app-launched swap: log says complete" 'grep -q "update complete" "$S4/logs/update.log"'
pkill -f -- "$W/Apps" 2>/dev/null

# --- running from the backup copy: the app refuses to update, nothing deleted
for where in "$S4/previous/AgentUsageBar.app" "$W/Apps/AgentUsageBar.previous.app"; do
  [ -d "$where" ] || { mkdir -p "$(dirname "$where")"; cp -R "$TESTAPP" "$where"; }
  mkfake "$W/stg2/AgentUsageBar.app" new2
  out="$(AUB_SUPPORT_DIR="$S4" "$where/Contents/MacOS/AgentUsageBar" --update-swap-test "$W/stg2/AgentUsageBar.app" 2>&1)"
  check "backup copy ($(basename "$where")): update refused" 'echo "$out" | grep -q "This is the backup copy"'
  check "backup copy ($(basename "$where")): nothing deleted" '[ -d "$where" ] && [ -d "$W/stg2/AgentUsageBar.app" ]'
done

echo "updater CLI tests: $pass passed, $fail failed"
[ "$fail" = 0 ]
