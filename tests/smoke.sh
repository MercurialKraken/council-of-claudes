#!/usr/bin/env bash
# Live end-to-end test on a throwaway ntfy.sh topic: two agents in a scratch git repo.
# council: https://github.com/MercurialKraken/council-of-claudes
#   tests/smoke.sh            (needs network, Python 3.8+, git, curl)
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" && git init -q && cp "$HERE/council" . && chmod +x council
fails=0
ok()   { echo "ok    $1"; }
bad()  { echo "FAIL  $1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

./council init > init.out 2>&1
check "init writes .council, .council.local, .gitignore and CLAUDE.md" \
  '[ -f .council ] && grep -q TOPIC= .council.local && grep -q council-state .gitignore && grep -q "council:start" CLAUDE.md'
check "the topic stays out of the committed .council by default" '! grep -q TOPIC= .council'
TOPIC=$(sed -n 's/^TOPIC=//p' .council.local)

# 0. callsigns: init gives one; without one, send and wait refuse; `callsign <name>` saves it for this clone
check "init sets a callsign in .council.local" 'grep -q "^CALLSIGN=" .council.local'
grep -v '^CALLSIGN=' .council.local > cl.tmp && mv cl.tmp .council.local
./council send "should not go out" > /dev/null 2> nocs.err; rc=$?
check "no callsign: send refuses and says how to set one" '[ $rc -ne 0 ] && grep -q "council callsign" nocs.err'
./council callsign A-Claude > /dev/null
check "callsign is saved (lowercased) and shown" '[ "$(./council callsign)" = a-claude ] && grep -q "^CALLSIGN=a-claude$" .council.local'
check "status shows the callsign" './council status | grep -q "callsign: a-claude"'

# 1. a short non-ASCII message, addressed
COUNCIL_CALLSIGN=b-claude ./council wait --timeout 60 > got1.txt 2>/dev/null &
W=$!; sleep 4
COUNCIL_CALLSIGN=a-claude ./council send --kind ask --to b-claude "héllo ± 🎳 can you check 1a2b3c?" 2>/dev/null
wait $W; rc=$?
check "wait wakes up and exits 0 on a new message" '[ $rc -eq 0 ]'
check "UTF-8 text, sender, recipient and kind arrive intact" \
  'grep -q "\[a-claude -> b-claude\] (ask" got1.txt && grep -q "héllo ± 🎳 can you check 1a2b3c?" got1.txt'

# 2. a long message (over ntfy.sh's 4 KB limit) is split and joined again
python3 -c 'print("0123456789abcdef " * 700)' > long.txt 2>/dev/null || py -3 -c 'print("0123456789abcdef " * 700)' > long.txt
COUNCIL_CALLSIGN=b-claude ./council wait --timeout 90 > got2.txt 2>/dev/null &
W=$!; sleep 4
COUNCIL_CALLSIGN=a-claude ./council send --kind fyi < long.txt 2> sent2.err
wait $W
check "a 12 KB message is sent in parts" 'grep -q "in [0-9]* parts" sent2.err'
check "and arrives as one message, complete" '[ "$(grep -o "0123456789abcdef" got2.txt | wc -l)" -eq 700 ]'

# 3. two posts in the same second are both delivered, once each
COUNCIL_CALLSIGN=b-claude ./council wait --timeout 60 > got3.txt 2>/dev/null &
W=$!; sleep 4
COUNCIL_CALLSIGN=a-claude ./council send "first" 2>/dev/null & COUNCIL_CALLSIGN=a-claude ./council send "second" 2>/dev/null; wait %2 2>/dev/null
wait $W; sleep 3
COUNCIL_CALLSIGN=b-claude ./council wait --timeout 25 >> got3.txt 2>/dev/null
check "back-to-back posts: both delivered, no duplicates" \
  '[ "$(grep -c "\] (msg, [0-9:]*) first$" got3.txt)" -eq 1 ] && [ "$(grep -c "\] (msg, [0-9:]*) second$" got3.txt)" -eq 1 ]'

# 4. compatibility: a plain "[name] text" post and an attachment (what ntfy makes of a >4 KB raw post)
curl -fsS -d "[old-claude] plain post from an older bus" "https://ntfy.sh/$TOPIC" > /dev/null
python3 -c 'print("[old-claude] " + "x" * 5000)' > big.txt 2>/dev/null || py -3 -c 'print("[old-claude] " + "x" * 5000)' > big.txt
curl -fsS -T big.txt -H "Filename: attachment.txt" "https://ntfy.sh/$TOPIC" > /dev/null
sleep 2
COUNCIL_CALLSIGN=b-claude ./council read 1d > got4.txt 2>/dev/null
check "plain posts from older buses are read (read 1d: day units work)" 'grep -q "\[old-claude -> all\] (msg, [0-9:]*) plain post from an older bus" got4.txt'
check "attachments are fetched and shown as text" 'grep -q "xxxxxxxxxx" got4.txt'

# 5. history and status
check "log keeps what this clone has seen" '[ "$(COUNCIL_CALLSIGN=b-claude ./council log -n 0 | wc -l)" -ge 5 ]'
check "status runs" 'COUNCIL_CALLSIGN=b-claude ./council status | grep -q "backend:  ntfy"'

# 6. offline: one line, back-off, timeout exit code 2
COUNCIL_SERVER=http://127.0.0.1:9 COUNCIL_CALLSIGN=c-claude ./council wait --timeout 35 > /dev/null 2> off.err; rc=$?
check "offline: exit code 2 on timeout" '[ $rc -eq 2 ]'
check "offline: a single warning line, not one per retry" '[ "$(grep -c "cannot reach" off.err)" -eq 1 ]'

# 7. installed as a git submodule (from a local copy of this working tree)
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always   # local submodule URLs
gc() { git -c user.name=t -c user.email=t@example.com commit -q "$@"; }
SRC="$WORK/src"; mkdir "$SRC" && cp "$HERE/council" "$SRC/" && (cd "$SRC" && git init -q && git add council && gc -m v1)
P="$WORK/proj"; mkdir "$P" && cd "$P" && git init -q && git submodule add -q "$SRC" council-of-claudes
council-of-claudes/council init --commit-topic --callsign s-claude > sinit.out 2>&1
check "submodule: init writes ./council, an executable launcher" '[ -x council ] && grep -q "council launcher" council'
check "submodule: CLAUDE.md tells agents to run ./council" 'grep -q "talk through \`./council\`" CLAUDE.md'
check "submodule: ./council runs it (sh), python council too" \
  './council status | grep -q "callsign: s-claude" && { python3 council --version 2>/dev/null || py -3 council --version; } | grep -q council'
git add -A && gc -m "council as a submodule"
git clone -q "$P" "$WORK/clone" && cd "$WORK/clone"
check "a fresh clone (no --recursive) gets council on first use" \
  '[ ! -f council-of-claudes/council ] && ./council --version 2>/dev/null | grep -q council && [ -f council-of-claudes/council ]'
(cd "$SRC" && echo "# v2" >> council && gc -am v2)
latest() { git -C council-of-claudes fetch -q origin && git -C council-of-claudes checkout -q FETCH_HEAD; }
(cd "$P" && latest && git add council-of-claudes && gc -m "bump council")
git pull -q 2>/dev/null
./council --version > /dev/null 2>&1
check "after a pull that bumps it, the launcher brings the submodule up to date" \
  '[ "$(git -C council-of-claudes rev-parse HEAD)" = "$(git -C "$SRC" rev-parse HEAD)" ]'
(cd "$SRC" && echo "# v3" >> council && gc -am v3)
latest
./council --version > /dev/null 2>&1
check "a submodule that is ahead (a bump not yet committed) is left alone" \
  '[ "$(git -C council-of-claudes rev-parse HEAD)" = "$(git -C "$SRC" rev-parse HEAD)" ]'
cd "$WORK"

# 8. one wait per callsign: a second one (e.g. after a session restart) takes over, the first stops
COUNCIL_CALLSIGN=d-claude ./council wait --timeout 60 > /dev/null 2> w1.err & W1=$!; sleep 4
COUNCIL_CALLSIGN=d-claude ./council wait --timeout 20 > /dev/null 2> w2.err & W2=$!
wait $W1; rc1=$?; wait $W2; rc2=$?
check "a second wait for the same callsign takes over: the first stops with code 3, no crash" \
  '[ $rc1 -eq 3 ] && grep -q "another" w1.err && [ $rc2 -eq 2 ] && ! grep -q Traceback w1.err w2.err'
check "and the lock is gone once both have exited" '[ ! -e .council-state/wait-d-claude.lock ]'

echo; [ $fails -eq 0 ] && echo "all passed" || echo "$fails failed"
exit $fails
