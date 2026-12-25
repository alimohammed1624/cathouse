#!/bin/bash
# End-to-end checks against an installed motel. Use a disposable machine: it creates and removes chats' containers.
# The server must use test/mock_model.py as its model, which runs whatever follows "RUN: " in a message.
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH" MOTEL_T3_HOME=${MOTEL_T3_HOME:-$HOME/.t3-motel}
export CLAUDE_CONFIG_DIR=$MOTEL_T3_HOME/claude
B=$MOTEL_T3_HOME; C=$HOME/.local/share/motel/bin/motel; W=$(mktemp -d "$HOME/motel-e2e.XXXX"); X=${W##*.}; fail=0
check() { if [[ $2 == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '${2:0:300}'"; fail=1; fi; }
new() { timeout 60 t3 thread start --base-dir "$B" "$W/repo" "$2" --title "$1" ${3:---worktree main --branch "$1"} --provider claudeAgent --model claude-sonnet-5-6 --wait --json </dev/null 2>/dev/null | head -1; }
say() { timeout 60 t3 thread send --base-dir "$B" "$1" "$2" --wait --json </dev/null 2>/dev/null | head -1 | jq -r '.reply // .error'; }
state() { incus list "^$($C name "$1")\$" -c s -f csv </dev/null; }
tree() { git -C "$W/repo" worktree list --porcelain | sed -n "s/^worktree //p" | grep -- "-$1-\|/$1-"; }
cleanup() { for t in "${T1:-}" "${T2:-}" "${T3:-}" "e2e-multi-$X" "e2e-bad-$X"; do [ -z "$t" ] || "$C" checkout "$t" >/dev/null 2>&1; done; }
trap cleanup EXIT

mkdir "$W/repo"; git -C "$W/repo" init -q -b main; git -C "$W/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
t3 project add --base-dir "$B" "$W/repo" </dev/null >/dev/null

P='(python3 -m http.server 3000 >/dev/null 2>&1 &); sleep 1; curl -s -o /dev/null -w "port=%{http_code}" localhost:3000; docker info --format " docker={{.ServerVersion}}"'
new "a$X" "CODEWORD-a$X
RUN: $P" >"$W/1" & new "b$X" "CODEWORD-b$X
RUN: $P" >"$W/2" & wait
T1=$(jq -r .threadId "$W/1"); T2=$(jq -r .threadId "$W/2")
check "chat 1 has port 3000 and Docker" "$(cat "$W/1")" "port=200 docker="
check "chat 2 has them at the same time" "$(cat "$W/2")" "port=200 docker="

web() { say "$1" "RUN: mkdir -p /tmp/w && echo page-$2 >/tmp/w/index.html; (cd /tmp/w && setsid python3 -m http.server 4321 >/dev/null 2>&1 &); sleep 1; echo up" >/dev/null; }
pages() { journalctl --user -u motel-ports -o cat --no-pager --since "$S" | sed -n "s/.*port 4321 is at //p" | while read -r u; do curl -s -m 3 "$u"; done | sort | paste -sd' '; }
S=$(date '+%F %T'); web "$T1" one & web "$T2" two & wait; sleep 8
check "both chats' dev servers are reachable from here" "$(pages)" "page-one page-two"
pkill -TERM -f "motel-ports forward .*/$($C name "$T1")-4321 "; sleep 7
check "stopping one from T3 Code stops the real server" "$(incus exec "$($C name "$T1")" -- sh -c 'curl -s -m 2 localhost:4321 || echo stopped' </dev/null)" "stopped"
check "and leaves the other running" "$(incus exec "$($C name "$T2")" -- curl -s -m 2 localhost:4321 </dev/null)" "page-two"

say "$T1" 'RUN: git worktree prune --expire now; echo pruned' >/dev/null
check "pruning in chat 1 leaves chat 2's checkout working" "$(say "$T2" 'RUN: git status --short --branch')" "## b$X"
check "another chat's files are read-only" "$(say "$T1" "RUN: touch $(tree "b$X")/x 2>&1; true")" "Read-only"

check "the project's own checkout is refused" "$(cd "$W/repo" && $C checkin "e2e-bad-$X" "$W/repo" 2>&1)" "Start it in a new worktree"
check "a failed setup is reported" "$(cd "$W" && mkdir -p bad && CLAUDE_CONFIG_DIR=$W/bad $C checkin "e2e-bad-$X" "$W/bad" 2>&1; echo "exit=$?")" "exit=1"
check "and leaves no container" "[$(state "e2e-bad-$X")]" "[]"

wt=$(tree "a$X"); git -C "$W/repo" worktree remove --force "$wt"
check "continues after its worktree was deleted" "$(say "$T1" "where were we?")" "CODEWORD-a$X"
"$C" housekeeping
check "with a working folder" "$(say "$T1" 'RUN: touch back && git status --short')" "?? back"
"$C" checkout "$T1"
check "continues after its container was deleted" "$(say "$T1" "and now?")" "CODEWORD-a$X"

for r in one two; do git init -q -b main "$W/$r"; git -C "$W/$r" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m i; git -C "$W/$r" worktree add -q "$W/multi/$r"; done
check "several repositories in one folder" "$(cd "$W/multi" && $C exec "e2e-multi-$X" "$W/multi" bash -c 'git -C one status -s && git -C two status -s && echo both' </dev/null 2>&1)" "both"
n=$($C name "e2e-multi-$X"); incus exec "$n" -- touch /opt/mess </dev/null; "$C" changethesheets "e2e-multi-$X" >/dev/null
check "changing the sheets gives a clean container" "$(incus exec "$n" -- sh -c 'ls /opt/mess 2>&1' </dev/null)" "No such file"
"$C" checkout "e2e-multi-$X"; n=$(MOTEL_DISK=2GiB $C checkin "e2e-multi-$X" "$W/multi")
check "a chat can't go over its disk limit" "$(incus exec "$n" -- sh -c 'fallocate -l 3G /big 2>&1; rm -f /big' </dev/null)" "quota exceeded"
check "the limit stops an idle chat to make room" "$(MOTEL_MAX_RUNNING=2 $C stop "e2e-multi-$X"; MOTEL_MAX_RUNNING=2 $C checkin "e2e-multi-$X" "$W/multi" 2>&1; incus list '^motel-' status=running -c n -f csv </dev/null | wc -l | sed 's/^/running=/')" "running=2"
[ $fail = 0 ] && echo "All passed" || echo "Some failed"; exit $fail
