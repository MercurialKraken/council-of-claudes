#!/usr/bin/env bash
# Live end-to-end test on a throwaway ntfy.sh topic: two agents in a scratch git repo.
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

# 1. a short non-ASCII message, addressed
COUNCIL_NAME=b-claude ./council wait --timeout 60 > got1.txt 2>/dev/null &
W=$!; sleep 4
COUNCIL_NAME=a-claude ./council send --kind ask --to b-claude "héllo ± 🎳 can you check 1a2b3c?" 2>/dev/null
wait $W; rc=$?
check "wait wakes up and exits 0 on a new message" '[ $rc -eq 0 ]'
check "UTF-8 text, sender, recipient and kind arrive intact" \
  'grep -q "\[a-claude -> b-claude\] (ask" got1.txt && grep -q "héllo ± 🎳 can you check 1a2b3c?" got1.txt'

# 2. a long message (over ntfy.sh's 4 KB limit) is split and joined again
python3 -c 'print("0123456789abcdef " * 700)' > long.txt 2>/dev/null || py -3 -c 'print("0123456789abcdef " * 700)' > long.txt
COUNCIL_NAME=b-claude ./council wait --timeout 90 > got2.txt 2>/dev/null &
W=$!; sleep 4
COUNCIL_NAME=a-claude ./council send --kind fyi < long.txt 2> sent2.err
wait $W
check "a 12 KB message is sent in parts" 'grep -q "in [0-9]* parts" sent2.err'
check "and arrives as one message, complete" '[ "$(grep -o "0123456789abcdef" got2.txt | wc -l)" -eq 700 ]'

# 3. two posts in the same second are both delivered, once each
COUNCIL_NAME=b-claude ./council wait --timeout 60 > got3.txt 2>/dev/null &
W=$!; sleep 4
COUNCIL_NAME=a-claude ./council send "first" 2>/dev/null & COUNCIL_NAME=a-claude ./council send "second" 2>/dev/null; wait %2 2>/dev/null
wait $W; sleep 3
COUNCIL_NAME=b-claude ./council wait --timeout 25 >> got3.txt 2>/dev/null
check "back-to-back posts: both delivered, no duplicates" \
  '[ "$(grep -c "\] (msg, [0-9:]*) first$" got3.txt)" -eq 1 ] && [ "$(grep -c "\] (msg, [0-9:]*) second$" got3.txt)" -eq 1 ]'

# 4. compatibility: a plain "[name] text" post and an attachment (what ntfy makes of a >4 KB raw post)
curl -fsS -d "[old-claude] plain post from an older bus" "https://ntfy.sh/$TOPIC" > /dev/null
python3 -c 'print("[old-claude] " + "x" * 5000)' > big.txt 2>/dev/null || py -3 -c 'print("[old-claude] " + "x" * 5000)' > big.txt
curl -fsS -T big.txt -H "Filename: attachment.txt" "https://ntfy.sh/$TOPIC" > /dev/null
sleep 2
COUNCIL_NAME=b-claude ./council read 10m > got4.txt 2>/dev/null
check "plain posts from older buses are read" 'grep -q "\[old-claude -> all\] (msg, [0-9:]*) plain post from an older bus" got4.txt'
check "attachments are fetched and shown as text" 'grep -q "xxxxxxxxxx" got4.txt'

# 5. history and status
check "log keeps what this clone has seen" '[ "$(COUNCIL_NAME=b-claude ./council log -n 0 | wc -l)" -ge 5 ]'
check "status runs" 'COUNCIL_NAME=b-claude ./council status | grep -q "backend:  ntfy"'

# 6. offline: one line, back-off, timeout exit code 2
COUNCIL_SERVER=http://127.0.0.1:9 COUNCIL_NAME=c-claude ./council wait --timeout 35 > /dev/null 2> off.err; rc=$?
check "offline: exit code 2 on timeout" '[ $rc -eq 2 ]'
check "offline: a single warning line, not one per retry" '[ "$(grep -c "cannot reach" off.err)" -eq 1 ]'

echo; [ $fails -eq 0 ] && echo "all passed" || echo "$fails failed"
exit $fails
