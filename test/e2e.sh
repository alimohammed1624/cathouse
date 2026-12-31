#!/bin/bash
# End-to-end checks against an installed cathouse. Use a disposable machine: it creates and removes chats' containers.
# The server must use test/mock_model.py as its model, which runs whatever follows "RUN: " in a message.
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH" CATHOUSE_T3_HOME=${CATHOUSE_T3_HOME:-$HOME/.t3-cathouse}
export CLAUDE_CONFIG_DIR=$CATHOUSE_T3_HOME/claude
B=$CATHOUSE_T3_HOME; C=$HOME/.local/share/cathouse/bin/cathouse; W=$(mktemp -d "$HOME/cathouse-e2e.XXXX"); X=${W##*.}; fail=0
[ -x "$C" ] || { echo "Some failed: cathouse isn't installed"; exit 1; }
check() { if [ -n "$3" ] && [[ $2 == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '${2:0:300}'"; fail=1; fi; }
D=${CATHOUSE_TEST_TIMEOUT:-90}   # seconds for each turn; raise it on a slow computer
new() { timeout $D t3 thread start --base-dir "$B" "$W/repo" "$2" --title "$1" ${3:---worktree main --branch "$1"} --provider claudeAgent --model claude-sonnet-5-6 --wait --json </dev/null 2>/dev/null | head -1; }
say() { timeout $D t3 thread send --base-dir "$B" "$1" "$2" --wait --json </dev/null 2>/dev/null | head -1 | jq -r '.reply // .error'; }
up() { for _ in {1..80}; do pgrep -f "^incus exec $($C name "folder:$1") " >/dev/null && return; sleep .5; done; }   # until a command is running there
state() { incus list "^$($C name "$1")\$" -c s -f csv </dev/null; }
tree() { git -C "$W/repo" worktree list --porcelain | sed -n "s/^worktree //p" | grep -- "-$1-\|/$1-"; }
cleanup() { for t in "${T1:-}" "${T2:-}" "${T3:-}" "${T4:-}" "e2e-int-$X" "e2e-multi-$X" "e2e-bad-$X"; do [ -z "$t" ] || "$C" rm "$t" >/dev/null 2>&1 & done; wait; }
trap 'cleanup; rm -rf "${W:?}"' EXIT

mkdir "$W/repo"; git -C "$W/repo" init -q -b main; git -C "$W/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
t3 project add --base-dir "$B" "$W/repo" </dev/null >/dev/null

P='(python3 -m http.server 3000 >/dev/null 2>&1 &); curl -s --retry 15 --retry-delay 1 --retry-connrefused -o /dev/null -w "port=%{http_code}" localhost:3000; docker info --format " docker={{.ServerVersion}}"'
new "a$X" "CODEWORD-a$X
RUN: $P" >"$W/1" & new "b$X" "CODEWORD-b$X
RUN: $P" >"$W/2" & wait
T1=$(jq -r .threadId "$W/1"); T2=$(jq -r .threadId "$W/2")
check "chat 1 has port 3000 and Docker" "$(cat "$W/1")" "port=200 docker="
check "chat 2 has them at the same time" "$(cat "$W/2")" "port=200 docker="

web() { say "$1" "RUN: mkdir -p /tmp/w && echo page-$2 >/tmp/w/index.html; (cd /tmp/w && setsid python3 -m http.server 4321 >/dev/null 2>&1 &); sleep 1; echo up" >/dev/null; }
pages() { journalctl --user -u cathouse-ports -o cat --no-pager --since "$S" | sed -n "s/.*port 4321 is at //p" | while read -r u; do curl -s -m 3 "$u"; done | sort | paste -sd' '; }
S=$(date '+%F %T'); web "$T1" one & web "$T2" two & wait
for _ in {1..60}; do [[ $(pages) == *"page-one page-two"* ]] && break; sleep .5; done
check "both chats' dev servers are reachable from here" "$(pages)" "page-one page-two"
pkill -TERM -f "cathouse-ports forward .*/$($C name "$T1")-4321 "
for _ in {1..12}; do
  journalctl --user -u cathouse-ports -o cat --no-pager --since "$S" | grep -q "$($C name "$T1"): port 4321 stopped" && break
  sleep .5
done
check "stopping one from T3 Code stops the real server" "$(incus exec "$($C name "$T1")" -- sh -c 'curl -s -m 2 localhost:4321 || echo stopped' </dev/null)" "stopped"
check "and leaves the other running" "$(incus exec "$($C name "$T2")" -- curl -s -m 2 localhost:4321 </dev/null)" "page-two"

say "$T1" 'RUN: git worktree prune --expire now; echo pruned' >/dev/null
check "pruning in chat 1 leaves chat 2's checkout working" "$(say "$T2" 'RUN: git status --short --branch')" "## b$X"
check "and can't see another chat's files" "$(say "$T1" "RUN: ls $(tree "b$X") 2>&1; true")" "No such file"

check "the project's own checkout is refused" "$(cd "$W/repo" && $C start "e2e-bad-$X" "$W/repo" 2>&1)" "Start it in a new worktree"
check "a failed setup is reported" "$(cd "$W" && mkdir -p bad && CATHOUSE_DISK=nonsense $C start "e2e-bad-$X" "$W/bad" 2>&1; echo "exit=$?")" "exit=1"
check "and leaves no container" "[$(state "e2e-bad-$X")]" "[]"

wt=$(tree "a$X"); git -C "$W/repo" worktree remove --force "$wt"
check "continues after its worktree was deleted" "$(say "$T1" "where were we?")" "CODEWORD-a$X"
"$C" clean
check "with a working folder" "$(say "$T1" 'RUN: touch back && git status --short')" "?? back"
"$C" rm "$T1"
check "continues after its container was deleted" "$(say "$T1" "and now?")" "CODEWORD-a$X"

for r in one two; do git init -q -b main "$W/$r"; git -C "$W/$r" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m i; git -C "$W/$r" worktree add -q "$W/multi/$r"; done
check "several repositories in one folder" "$(cd "$W/multi" && $C exec "e2e-multi-$X" "$W/multi" bash -c 'git -C one status -s && git -C two status -s && echo both' </dev/null 2>&1)" "both"
n=$($C name "e2e-multi-$X"); incus exec "$n" -- touch /opt/mess </dev/null; "$C" freshenup "e2e-multi-$X" >/dev/null
check "freshening up gives a clean container" "$(incus exec "$n" -- sh -c 'ls /opt/mess 2>&1' </dev/null)" "No such file"
"$C" rm "e2e-multi-$X"; n=$(CATHOUSE_DISK=2GiB $C start "e2e-multi-$X" "$W/multi")
check "a chat can't go over its disk limit" "$(incus exec "$n" -- sh -c 'fallocate -l 3G /big 2>&1; rm -f /big' </dev/null)" "quota exceeded"
check "the limit stops an idle chat to make room" "$(CATHOUSE_MAX_RUNNING=2 $C stop "e2e-multi-$X"; CATHOUSE_MAX_RUNNING=2 $C start "e2e-multi-$X" "$W/multi" 2>&1; incus list '^cathouse-' status=running -c n -f csv </dev/null | wc -l | sed 's/^/running=/')" "running=2"
"$C" overnight "$n"; CATHOUSE_IDLE=0 "$C" clean >/dev/null; check "an overnight session isn't stopped when idle" "$(incus config get "$n" user.cathouse.keep </dev/null) $(state "e2e-multi-$X")" "true RUNNING"; "$C" overnight "$n" off
check "a shell opens inside the container" "$(echo 'hostname; exit' | "$C" visit "$n" 2>/dev/null)" "$n"
"$C" rm "e2e-multi-$X"
mkdir "$W/plain"; p=$($C name "folder:$W/plain")
check "runs on a plain folder, outside T3 Code" "$($C run "$W/plain" sh -c 'touch made; uname -n' </dev/null) $(ls "$W/plain")" "$p made"
check "runs Claude from the terminal" "$($C run "$W/plain" claude -p 'RUN: echo "at-$(uname -n)"' --dangerously-skip-permissions </dev/null 2>&1)" "at-$p"
[ ! -x "$HOME/.local/share/cathouse/bin/codex-real" ] || check "runs Codex from the terminal" "$($C run "$W/plain" codex exec --skip-git-repo-check -s danger-full-access 'RUN: echo "at-$(uname -n)"' </dev/null 2>&1)" "at-$p"
$C run "$W/plain" sh -c 'mkdir -p ~/.local/bin; printf "#!/bin/sh\necho found-it" >~/.local/bin/newtool; chmod +x ~/.local/bin/newtool; echo kept >/tmp/kept' </dev/null
check "finds what an agent installed" "$($C run "$W/plain" claude -p 'RUN: newtool' --dangerously-skip-permissions </dev/null 2>&1)" "found-it"
$C stop "$W/plain"; check "/tmp survives a stop" "$($C run "$W/plain" cat /tmp/kept </dev/null 2>&1)" "kept"
check "Git LFS stores a pointer" "$($C run "$W/plain" sh -c 'git init -q /tmp/lfs; cd /tmp/lfs; echo "*.bin filter=lfs" >.gitattributes; echo big >a.bin; git add .; git show :a.bin' </dev/null 2>&1)" "git-lfs.github.com/spec"
term() { python3 -I -c 'import os, pty, sys, time
pid, end = pty.fork()
if not pid: os.execvp("sh", ["sh", "-c", sys.argv[2]])
time.sleep(float(sys.argv[1])); os.close(end)' "$@"; }   # seconds before its window is closed, command
term 15 "'$C' run '$W/plain' claude -p 'RUN: echo piped' --dangerously-skip-permissions 2>&1 | cat >'$W/piped'"
check "output can be piped from a terminal, without waiting for input" "[$(head -1 "$W/piped")" "[RESULT: piped"
TERM=nosuch LANG=xx_YY.UTF-8 term 5 "'$C' run '$W/plain' sh -c 'echo \$TERM \$LANG >known'"
check "an unknown terminal and language are replaced" "$(cat "$W/plain/known")" "xterm-256color C.UTF-8"
term 5 "'$C' visit '$W/plain'"; "$C" clean >/dev/null
check "a closed window doesn't keep a session going" "[$(pgrep -fc "^incus exec $p -t")]" "[0]"
$C run "$W/plain" sleep 15 </dev/null & sleep 2; CATHOUSE_IDLE=0 "$C" clean >/dev/null
check "keeps running while a command is going" "$(incus list "^$p\$" -c s -f csv </dev/null)" "RUNNING"
wait $!; sleep 1; CATHOUSE_IDLE=0 "$C" clean >/dev/null
check "stops when idle" "$(incus list "^$p\$" -c s -f csv </dev/null)" "STOPPED"
python3 -I "$(dirname "$0")/mock_model.py" 127.0.0.1 4655 >/dev/null 2>&1 & gw=$!; sleep 1
cp "$HOME/.config/cathouse/env" "$W/env"; sed -i 's#^ANTHROPIC_BASE_URL=.*#ANTHROPIC_BASE_URL=http://localhost:4655#' "$W/env"
[ -e /etc/cathouse-mac ] || # there, localhost is the Mac, which this can't reach to start one
check "reaches a gateway at localhost" "$(CATHOUSE_ENV=$W/env $C run "$W/plain" claude -p 'RUN: echo "via-localhost"' --dangerously-skip-permissions </dev/null 2>&1)" "via-localhost"
check "a gateway isn't listed as a dev server" "[$(sleep 4; journalctl --user -u cathouse-ports -o cat --no-pager --since -30s | grep -c 'port 4655')]" "[0]"
kill $gw
python3 -I "$(dirname "$0")/mock_model.py" ::1 4656 >/dev/null 2>&1 & gw=$!; sleep 1
for h in localhost '[::1]'; do
  [ -e /etc/cathouse-mac ] || { sed "s#^ANTHROPIC_BASE_URL=.*#ANTHROPIC_BASE_URL=http://$h:4656#; /^ANTHROPIC_AUTH_TOKEN/d" "$HOME/.config/cathouse/env" >"$W/env"
  check "and one that's only on IPv6 and needs no key, as $h" "$(CATHOUSE_ENV=$W/env $C run "$W/plain" claude -p 'RUN: echo "via-v6"' --dangerously-skip-permissions </dev/null 2>&1)" "via-v6"; }
done
kill $gw
if [ -x "$HOME/.local/share/cathouse/bin/pi-real" ]; then
  $C run "$W/plain" claude --version </dev/null >/dev/null; $C run "$W/plain" sleep 8 </dev/null & sleep 3
  check "won't swap agents under a running one" "$($C run "$W/plain" pi --version </dev/null 2>&1)" "another agent or a terminal is still open"; wait $!
fi
mkdir "$W/doomed"; $C run "$W/doomed" true </dev/null; rmdir "$W/doomed"
check "a deleted folder's session can be removed" "$($C checkout "$W/doomed" 2>&1; $C lineup | grep -c doomed)" "0"
answer() { script -qec "'$C' $2" /dev/null <<<"$1" 2>&1 | tr -d '\r'; }   # as somebody at a terminal
$C run "$W/plain" sudo touch /opt/mine </dev/null
check "asking for help removes nothing" "$($C rm --help; $C checkout "$W/plain" -h; $C fresh --help; $C clean --help; $C update --help; $C run "$W/plain" ls /opt/mine </dev/null 2>&1)" "/opt/mine"
check "asks before removing" "$(answer n "rm '$W/plain'"; $C run "$W/plain" ls /opt/mine </dev/null 2>&1)" "/opt/mine"
check "and says what goes, and what doesn't" "$(answer n "rm '$W/plain'")" "nothing was changed"
check "a half-typed answer is no" "$(python3 -I -c 'import os, pty, sys, time
pid, end = pty.fork()
if not pid: os.execv(sys.argv[1], [sys.argv[1], "rm", sys.argv[2]])
time.sleep(3); os.write(end, b"y\4\n"); time.sleep(3)' "$C" "$W/plain"; $C run "$W/plain" ls /opt/mine </dev/null 2>&1)" "/opt/mine"
printf '%q rm %q\necho went-on\n' "$C" "$W/spare" >"$W/tidy2.sh"; mkdir "$W/spare"; $C run "$W/spare" true </dev/null
check "a script isn't asked, even at a terminal" "$(timeout 60 script -qec "bash --norc -ic 'bash $W/tidy2.sh; true'" /dev/null </dev/null 2>&1 | tr -d '\r' | grep -v 'job control\|process group'; $C lineup | grep -c /spare)" "went-on
0"
mkdir "$W/slow" "$W/slowbin"; printf '#!/bin/sh\n[ "$1" != copy ] || sleep 6\nexec %s "$@"\n' "$(command -v incus)" >"$W/slowbin/incus"; chmod +x "$W/slowbin/incus"
PATH=$W/slowbin:$PATH $C start "$W/slow" >/dev/null 2>&1 & sleep 2; answer n "rm '$W/slow'" >/dev/null; wait $!
check "one that was only being made isn't removed unasked" "$($C lineup | grep -c /slow)" "1"; "$C" rm "$W/slow"
keys() { python3 -I -c 'import os, pty, sys, time
pid, end = pty.fork()
if not pid: os.execvp("bash", ["bash", "--norc", "-i"])
for line in sys.argv[1:]: time.sleep(1.5); os.write(end, line.encode() + b"\n")
time.sleep(3)' "$@"; }   # typed at a shell, one after the other
$C run "$W/spare" true </dev/null; keys "bash --norc -i" "set +m" "$C rm $W/spare" n
check "asks in a shell without job control, too" "$($C lineup | grep -c /spare)" "1"
check "but not a script that a terminal was opened for" "$(timeout 60 python3 -I -c 'import pty, sys; pty.spawn(["bash", sys.argv[1]])' "$W/tidy2.sh" </dev/null 2>&1 | tr -d '\r'; $C lineup | grep -c /spare)" "went-on
0"
check "a pipeline isn't asked" "$(script -qec "'$C' name '$W/plain' | cat; '$C' rm nothing-$X | cat" /dev/null </dev/null 2>&1)" "there's no session for"
q=$($C name "folder:$W/plain"); $C stop "$W/plain"; incus rename "$q" "cathouse-old-${q#cathouse-}" </dev/null; incus copy cathouse-base/ready "$q" </dev/null
answer n "rm '$W/plain'" >/dev/null; check "saying no leaves even a half-finished fresh one as it was" "$(incus list "^cathouse-(old-)?${q#cathouse-}\$" -c n -f csv </dev/null | paste -sd' ')" "cathouse-${q#cathouse-} cathouse-old-${q#cathouse-}"
check "asks before getting a fresh one" "$(answer "" "freshenup '$W/plain'"; $C run "$W/plain" ls /opt/mine </dev/null 2>&1)" "/opt/mine"
check "removes it if you agree" "$(answer y "checkout '$W/plain'"; $C lineup | grep -c "/plain$")" "0"
$C run "$W/plain" sudo touch /opt/mine </dev/null
check "or without asking" "$(answer "" "rm --yes '$W/plain'"; $C lineup | grep -c "/plain$")" "0"
$C run "$W/plain" sh -c 'touch made; head -c 60M /dev/urandom >/var/tmp/big; sync' </dev/null
check "lineup shows what each one uses" "$($C lineup | grep "/plain$" | grep -cE ' ([6-9][0-9]|1[0-4][0-9])MiB ')" "1"
for a in "claude -p" "codex exec --skip-git-repo-check -m ${CATHOUSE_TEST_MODEL:-gpt-6.3-astra}" "pi -p --offline" "opencode run"; do
  [ ! -x "${C%/*}/${a%% *}-real" ] || check "${a%% *} is told about its container" "$($C run "$W/plain" $a 'RULES?' </dev/null 2>&1)" "RULES: told"
done
check "and so is an agent in T3 Code" "$(say "$T2" 'RULES?')" "RULES: told"
for s in left right; do mkdir "$W/$s"; echo "page-$s" >"$W/$s/index.html"
  $C run "$W/$s" sh -c '(setsid python3 -m http.server 4700 >/dev/null 2>&1 &); for i in $(seq 40); do grep -q "port 4700 is at" /var/lib/cathouse/ports 2>/dev/null && break; sleep .5; done; cat /var/lib/cathouse/ports' </dev/null >"$W/told-$s" 2>/dev/null & done; wait
check "agents can look up the address that their user needs" "$(for s in left right; do curl -s -m 5 "$(sed -n 's/^port 4700 is at //p' "$W/told-$s")"; done | paste -sd' ')" "page-left page-right"
$C stop "$W/left"; check "and never see one from before a restart" "$($C run "$W/left" sh -c 'grep -c "port 4700" /var/lib/cathouse/ports 2>/dev/null || echo none' </dev/null 2>/dev/null | tail -1)" "none"
$C run "$W/left" sudo sh -c 'rm -f /var/lib/cathouse/ports; ln -s '"$W"'/victim /var/lib/cathouse/ports' </dev/null; echo safe >"$W/victim"; sleep 5
check "a link left there is never followed" "$(cat "$W/victim")" "safe"
$C run "$W/left" sudo sh -c 'rm /var/lib/cathouse/ports; mkdir /var/lib/cathouse/ports' </dev/null; sleep 10
check "and a folder there does no harm" "$($C run "$W/left" sh -c 'ls -A /var/lib/cathouse | grep -c "^\.ports"' </dev/null) $($C stop "$W/left"; $C run "$W/left" echo opens </dev/null 2>&1 | tail -1)" "0 opens"
[ ! -x "${C%/*}/codex-real" ] || { q=$($C name "folder:$W/right"); $C run "$W/right" true </dev/null; incus config device remove "$q" codexhooks </dev/null >/dev/null
check "Codex works in a session that an older version took back" "$(incus exec "$q" --user "$(id -u)" --env HOME="$HOME" --env CODEX_HOME="$B/codex" -- /usr/local/codex/bin/codex login status </dev/null 2>&1; incus exec "$q" -- stat -c %a /etc/codex/requirements.toml </dev/null)" "644"; }
"$C" rm "$W/left"; "$C" rm "$W/right"; "$C" start "$W/plain" >/dev/null   # which may have been stopped to make room
if [ -x "${C%/*}/codex-real" ]; then
  mv "$B/codex/config.toml" "$W/codex-config" 2>/dev/null; echo '"developer_instructions" = "CODEWORD-mine🐈"' >"$B/codex/config.toml"
  check "after your own instructions, which stay" "$($C run "$W/plain" codex exec --skip-git-repo-check -m "${CATHOUSE_TEST_MODEL:-gpt-6.3-astra}" 'RULES?' </dev/null 2>&1)" "RULES: told, after CODEWORD-mine"
  $C run "$W/plain" codex exec --skip-git-repo-check -m "${CATHOUSE_TEST_MODEL:-gpt-6.3-astra}" -c features.hooks=false "Translate this: You're in a cathouse container" </dev/null >/dev/null 2>&1
  check "and once, in a conversation that goes on" "$($C run "$W/plain" codex exec --skip-git-repo-check -m "${CATHOUSE_TEST_MODEL:-gpt-6.3-astra}" resume --last 'RULES?' </dev/null 2>&1) $(grep -c 'leave them alone' "$(find "$B/codex/sessions" -name '*.jsonl' -printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2)")" "CODEWORD-mine 1"
  rm "$B/codex/config.toml"; mv "$W/codex-config" "$B/codex/config.toml" 2>/dev/null
fi
if [ -x "${C%/*}/pi-real" ]; then
  echo CODEWORD-append >"$B/pi/APPEND_SYSTEM.md"
  check "and Pi's, however it's started" "$($C run "$W/plain" pi 'RULES?' -p --offline </dev/null 2>&1)" "RULES: told, after CODEWORD-append"; rm "$B/pi/APPEND_SYSTEM.md"
fi
"$C" rm "$W/left"; "$C" rm "$W/right"
check "the doctor finds nothing wrong" "$($C doctor; echo "exit=$?")" "Everything's in order.
exit=0"
sed 's#^ANTHROPIC_BASE_URL=.*#ANTHROPIC_BASE_URL=http://127.0.0.1:9#' "$HOME/.config/cathouse/env" >"$W/dead"
check "or says what is, and how to fix it" "$(CATHOUSE_ENV=$W/dead $C housecall; echo "exit=$?")" "NO   Anthropic gateway: doesn't answer
       Check it in  cathouse frontdesk, and that it's running"
check "with its own exit code" "$(CATHOUSE_ENV=$W/dead $C housecall >/dev/null; echo "exit=$?")" "exit=1"
check "each agent answers it" "$($C doctor --live | grep -c "asked for a word: answered") $($C lineup | grep -c /doctor/)" "$(find "${C%/*}" -name '*-real' | wc -l) 0"
mkdir -p "${C%/bin/*}/doctor/claude"; echo precious >"${C%/bin/*}/doctor/claude/notes"; "$C" doctor --live >/dev/null
check "without touching anything that's there" "$(cat "${C%/bin/*}/doctor/claude/notes") $(ls "${C%/bin/*}/doctor")" "precious claude"; rm -r "${C%/bin/*}/doctor/claude"
"$C" doctor --live >/dev/null 2>&1 </dev/null & q=$!; sleep 4; kill -TERM $q; sleep .5; kill -TERM $q 2>/dev/null; wait $q
check "and leaves nothing behind when it's cut off" "$($C lineup | grep -c /doctor/) $(ls "${C%/bin/*}/doctor" | wc -l)" "0 0"
grep -vE '^(CATHOUSE_CODEX_|ANTHROPIC_)' "$HOME/.config/cathouse/env" >"$W/nothing"
[ -n "$(jq -r '.defaultProvider // empty' "$B/pi/settings.json" 2>/dev/null)" ] || check "and when nothing is set up" "$(env -u CATHOUSE_CODEX_URL CATHOUSE_ENV=$W/nothing $C doctor | grep -c 'NO   Models: none are set up')" "1"
check "the doctor notices when sessions have nothing to start from" "$(CATHOUSE_BASE=cathouse-base/nope $C doctor)" "NO   Base container: isn't finished"
mkdir "$W/deafctl"; printf '#!/bin/sh\necho no >&2; exit 1\n' >"$W/deafctl/systemctl"; chmod +x "$W/deafctl/systemctl"
grep -v '^CATHOUSE_CODEX_' "$HOME/.config/cathouse/env" >"$W/no-openai"
check "what you don't use isn't a problem" "$(env -u CATHOUSE_CODEX_URL CATHOUSE_ENV=$W/no-openai $C doctor | grep -A9 'OpenAI models'; echo "exit=${PIPESTATUS[0]}")" "-    OpenAI models: aren't set up"
check "and when it can't see the services" "$(PATH=$W/deafctl:$PATH $C doctor)" "NO   Background services: can't be checked"
systemctl --user stop cathouse-ui; check "and that something is off, also in its report" "$($C doctor --report 2>/dev/null; echo "exit=$?")" "Front desk: is stopped. Advice: cathouse turnon"; systemctl --user start cathouse-ui
check "its report has nothing private in it" "$(CATHOUSE_ENV=$W/dead $C doctor --report 2>&1 | grep -cE "$HOME|$(hostname)|127.0.0.1|localhost|$(sed -n 's/^ANTHROPIC_AUTH_TOKEN=//p' "$HOME/.config/cathouse/env")|$(id -un)"; echo -)" "0
-"
about() { $C ls --json | jq -r --arg f "$W/$1" '.[] | select(.folder == $f) | '"$2"; }
$C run "$W/plain" claude -p 'RUN: sleep 12' --dangerously-skip-permissions </dev/null >/dev/null 2>&1 & sleep 6
check "lineup says when one is in use" "$($C lineup | grep "/plain$")" "running, in use"
check "and which agent, in JSON" "$(about plain '"\(.state) \(.doing) \(.agents[0]) \(.stopsInSeconds)"')" "running in use claude null"; wait $!; sleep 1
check "and when it's idle, and until when" "$(about plain '"\(.doing) \(.stopsInSeconds > 1700)"')" "idle true"
incus copy cathouse-base/ready "mybox-$X" </dev/null; incus start "mybox-$X" </dev/null
python3 -I -c 'import os, pty, subprocess, sys, time
end, terminal = pty.openpty()
subprocess.Popen(["incus", "exec", sys.argv[1], "-t", "--", "sleep", "300"], stdin=terminal, stdout=terminal, stderr=terminal, start_new_session=True)
os.close(terminal); time.sleep(3); os.close(end)' "mybox-$X"   # one of yours, whose window was closed
"$C" clean >/dev/null; "$C" stop "$W/plain" >/dev/null 2>&1; "$C" start "$W/plain" >/dev/null
check "cleanup leaves what you run in other containers alone" "$(pgrep -fc "^incus exec mybox-$X ")" "1"; incus delete -f "mybox-$X" </dev/null
$C run "$W/plain" sleep 20 </dev/null & up "$W/plain"; sleep 1; check "stopping a busy one says so" "$($C stop "$W/plain" 2>&1)" "note: this stops what was running in it"; wait $! 2>/dev/null; "$C" start "$W/plain" >/dev/null
"$C" stop "$W/plain" 2>/dev/null; $C run "$W/plain" sh -c 'sleep 3; echo finished' </dev/null >"$W/finished" 2>/dev/null & sleep .3
check "the front desk never removes one that's just starting" "$(CATHOUSE_WAS=stopped $C rm "$W/plain" 2>&1)" "cathouse: that session started working in the meantime. Check it, then try again."
wait; check "and what it started finishes" "$(cat "$W/finished")" "finished"
mkdir "$W/slowgh"; printf '#!/bin/sh\nsleep 3\n' >"$W/slowgh/gh"; chmod +x "$W/slowgh/gh"
PATH=$W/slowgh:$PATH $C run "$W/plain" sh -c 'sleep 2; echo finished' </dev/null >"$W/finished" 2>/dev/null & sleep 1.5
check "nor stops one that takes long to begin" "$(CATHOUSE_WAS=running $C stop "$W/plain" 2>&1)" "cathouse: that session started working in the meantime. Check it, then try again."
wait; check "which finishes too" "$(cat "$W/finished")" "finished"
$C overnight "$W/plain"; check "but not for one that's kept on" "$(about plain '"\(.keptOn) \(.stopsInSeconds)"')" "true null"; $C overnight "$W/plain" off
mkdir -p "$W/page"; echo '<meta charset=utf-8><title>Little shop</title><form><input name=who autofocus></form>' >"$W/page/index.html"
D1=$($C run "$W/page" sh -c '(setsid python3 -m http.server 3100 >/tmp/served 2>&1 &); sleep 1; desktop open http://localhost:3100/; for i in $(seq 40); do desktop windows | grep -q shop && break; sleep .5; done; sleep 3
  desktop windows; desktop click 60 106; desktop type "Zoë in 東京"; desktop key Return; sleep 2; grep -o "who=[^ ]*" /tmp/served; file=$(desktop look); head -c 8 "$file" | od -An -c | tr -d " \n"; echo; desktop start' </dev/null 2>&1)
check "an agent opens a page on its own screen" "$D1" "Little shop - Google Chrome"
check "and types into it, in any alphabet" "$D1" "who=Zo%C3%AB+in+%E6%9D%B1%E4%BA%AC"
check "and gets a picture of it" "$D1" '211PNG'
check "and Chrome keeps its own sandbox" "$($C run "$W/page" sh -c 'pgrep -fc "[n]o-sandbox"' </dev/null)" "0"
D2=$($C screen "$W/page" 2>&1); u=$(grep -o 'http://localhost:[0-9]*' <<<"$D2"); v=$(grep -o 'away:  localhost:[0-9]*' <<<"$D2" | grep -o '[0-9]*$')
check "its user can watch it" "$(curl -s -m 5 "$u/" | grep -c '<title>Screen') $(curl -s -m 5 -o /dev/null -w '%{http_code}' "$u/core/rfb.js")" "1 200"
check "and the agent is told how, without the password" "$D1" "with:  cathouse screen $($C name "folder:$W/page")"
check "and none of it is kept" "$(grep -c "$(grep -o '#.*' <<<"$D2" | head -1)" <<<"$D1")" "0"
check "or with a VNC app" "$(exec 3<>"/dev/tcp/127.0.0.1/$v" && head -c 11 <&3)" "RFB 003.008"
check "lineup says which one is the screen" "$($C lineup | grep "/page$")" "${u#http://} (screen)"
D3=$($C keyhole "$W/plain" 2>&1); check "each session has its own" "$([ "$(grep -o 'http://.*' <<<"$D3")" != "$(grep -o 'http://.*' <<<"$D2")" ] && echo another) $(curl -s -m 5 "$(grep -o 'http://localhost:[0-9]*' <<<"$D3")/name")" "another $p"
check "and none when that's switched off" "$(CATHOUSE_DESKTOP=off $C run "$W/plain" sh -c 'command -v desktop || echo no-screen' </dev/null; CATHOUSE_DESKTOP=off $C screen "$W/plain" 2>&1)" "no-screen
cathouse: screens are switched off"
check "and one that was on goes off then" "$(CATHOUSE_DESKTOP=off $C run "$W/page" bash -c 'pgrep -c Xvnc; command -v desktop || echo no command' </dev/null)" "0
no command"
check "says when a server is in the way of the screen" "$($C run "$W/page" sh -c '(setsid python3 -m http.server 5801 >/dev/null 2>&1 &); sleep 1; desktop start' </dev/null 2>&1; $C lineup | grep "/page$")" "uses port 5801"
$C stop "$W/page"; $C run "$W/page" sudo rm /usr/bin/Xvnc </dev/null
check "a session from before there were screens says so" "$($C screen "$W/page" 2>&1)" "Give it a fresh container:  cathouse freshenup"
"$C" rm "$W/page"
check "lineup says what's kept on" "$($C overnight "$W/plain"; $C lineup | grep "/plain$"; $C overnight "$W/plain" off)" "running, kept on"
check "says when setup didn't finish" "$(CATHOUSE_BASE=cathouse-base/nothing PATH=$W/half:$PATH; mkdir -p "$W/half" "$W/never"; printf '#!/bin/sh\ncase "$*" in "snapshot list cathouse-base"*) exit 0 ;; esac\nexec %s "$@"\n' "$(command -v incus)" >"$W/half/incus"; chmod +x "$W/half/incus"; CATHOUSE_BASE=$CATHOUSE_BASE PATH=$PATH $C run "$W/never" true </dev/null 2>&1)" "setup didn't finish"
check "won't share this computer's system folders" "$(for d in /etc /var /usr/bin /boot; do $C run $d true </dev/null 2>&1; done | grep -c "can't be shared")" "4"
check "won't create a session on /tmp" "$(mkdir -p "/tmp/p$X"; $C warmup "tmp$X" "/tmp/p$X" 2>&1; rmdir "/tmp/p$X")" "can't be shared"
mkdir "$W/elsewhere"; ln -s "$(readlink -f "$(command -v claude)")" "$W/elsewhere/claude"; mv "${C%/*}/claude-real" "$W/claude-real"; ln -s "$W/elsewhere/claude" "${C%/*}/claude-real"
check "finds Claude wherever it was installed" "$($C run "$W/plain" claude --version </dev/null 2>&1; T3CODE_THREAD_ID= "${C%/*}/claude" --version)" "Claude Code"
rm "${C%/*}/claude-real"
check "says when an agent wasn't installed" "$($C run "$W/plain" claude </dev/null 2>&1)" "wasn't here when cathouse was set up"
mv "$W/claude-real" "${C%/*}/claude-real"
check "wrong usage has its own exit code" "$($C keep "$W/plain" maybe 2>/dev/null; echo "exit=$?")" "exit=2"
check "commands take a project folder" "$(cd "$W/plain" && $C overnight . && incus config get "$($C name "folder:$W/plain")" user.cathouse.keep </dev/null; $C overnight "$W/plain" off)" "true"
check "a missing session is explained" "$($C lightsout "$W" 2>&1; echo "exit=$?")" "there's no session for"
check "a missing folder is explained" "$($C entertain "$W/nowhere" true 2>&1)" "there's no folder at"

git -C "$W/repo" worktree add -q "$W/side-a" -b "sa$X"; git -C "$W/repo" worktree add -q "$W/side-b" -b "sb$X"
$C run "$W/side-a" true </dev/null; git -C "$W/repo" worktree add -q "$W/side-c" -b "sc$X"   # one from before, one from after it started
$C run "$W/side-a" sh -c "git worktree prune --expire now; git -C . gc -q; git worktree remove --force $W/side-b" </dev/null >/dev/null 2>&1
check "a terminal session can't unregister other worktrees" "$(git -C "$W/side-b" status -sb 2>&1; git -C "$W/side-c" status -sb 2>&1)" "## sb$X
## sc$X"
check "but can make and remove its own" "$($C run "$W/side-a" sh -c 'git worktree add -q inner -b "in$$" && git worktree remove inner && echo made' </dev/null 2>&1)" "made"
"$C" rm "$W/side-a"
git -C "$W/repo" worktree add -q "$W/side-c/.trees/in" -b "nest$X"; mkdir "$W/side-c/part"; $C run "$W/side-c" true </dev/null
check "a worktree inside an open project is refused" "$($C run "$W/side-c/.trees/in" true </dev/null 2>&1)" "another session is already open on these files"
check "and so is another folder of it" "$($C run "$W/side-c/part" true </dev/null 2>&1)" "another session is already open on these files"
"$C" lightsout "$W/side-c"
check "until that one is stopped" "$($C run "$W/side-c/.trees/in" echo opened </dev/null 2>&1; $C run "$W/side-c" true </dev/null 2>&1)" "opened
cathouse: another session is already open"
"$C" lightsout "$W/side-c/.trees/in"; shared() { CATHOUSE_ALLOW_SHARED=1 T3CODE_THREAD_ID=share$1-$X $C exec "share$1-$X" "$W/side-c/.trees/in" echo "chat$1" </dev/null 2>/dev/null; }
check "chats may share a working copy on purpose" "$(shared 1; shared 2)" "chat1
chat2"
"$C" rm "share1-$X"; "$C" rm "share2-$X"
for t in side-c side-c/.trees/in side-c/part; do "$C" rm "$W/$t" >/dev/null 2>&1; done
mkdir -p "$W/home/project" "$W/home/private"; git -C "$W/home" init -q
check "a repository in the home folder isn't shared whole" "$(HOME=$W/home $C run "$W/home/project" ls "$W/home/private" </dev/null 2>&1)" "No such file"
"$C" rm "$W/home/project"
$C run "$W/plain" sleep 12 </dev/null & sleep 4; before=$(incus config device show "$p" </dev/null | sha256sum)
cp "$(readlink -f ~/.local/bin/claude)" "$W/claude-new"; chmod +x "$W/claude-new"
check "an agent's update doesn't disturb a running session" "$($C run "$W/plain" sh -c 'sleep 4; ls made && pwd' </dev/null 2>&1 & sleep 2; CATHOUSE_REAL_CLAUDE=$W/claude-new $C run "$W/plain" true </dev/null; wait $!)" "$W/plain"
wait
export GIT_CONFIG_GLOBAL=$W/gitconfig; git config --global user.name "Some One"; git config --global user.email one@example.invalid
$C run "$W/plain" git init -q </dev/null
[ -e /etc/cathouse-mac ] ||   # there, it's whoever the Mac says you are
check "agents commit as you" "$($C run "$W/plain" sh -c 'git commit -q --allow-empty -m x; git log -1 --format="%an <%ae>"' </dev/null 2>&1)" "Some One <one@example.invalid>"
git -C "$W/plain" config user.name Local
check "but a repository's own name wins" "$($C run "$W/plain" sh -c 'git commit -q --allow-empty -m y; git log -1 --format=%an' </dev/null 2>&1)" "Local"
unset GIT_CONFIG_GLOBAL; rm -rf "$W/plain/.git"
mine() { ANTHROPIC_API_KEY=sk-personal ANTHROPIC_BASE_URL=http://elsewhere.invalid ANTHROPIC_CUSTOM_HEADERS=x:y ANTHROPIC_MODEL=mine "$C" run "$W/plain" sh -c 'echo "[$ANTHROPIC_API_KEY$ANTHROPIC_CUSTOM_HEADERS] $ANTHROPIC_BASE_URL $ANTHROPIC_MODEL"' </dev/null 2>&1; }
check "keeps your shell's own keys out of a saved gateway" "$(mine)" "[] $(sed -n 's/^ANTHROPIC_BASE_URL=//p' "$HOME/.config/cathouse/env") mine"
grep -v '^ANTHROPIC_' "$HOME/.config/cathouse/env" >"$W/unset"
check "but uses them when nothing is saved" "$(CATHOUSE_ENV=$W/unset mine)" "[sk-personalx:y] http://elsewhere.invalid mine"
check "won't share its own keys and history" "$($C run "$B" true </dev/null 2>&1; $C run "$HOME/.config" true </dev/null 2>&1; $C run "$B/claude" true </dev/null 2>&1 | grep -c 'saved keys')" "saved keys and every session's history. Choose a project folder.
1"
mkdir -p "$W/dots/one" "$W/dots/two"; echo secret >"$W/dots/two/file"
$C run "$W/dots/one" true </dev/null; $C run "$W/dots/two" true </dev/null; git -C "$W/dots" init -q; "$C" clean >/dev/null
check "a session never sees more than when it was made" "$($C run "$W/dots/one" ls "$W/dots/two" </dev/null 2>&1)" "No such file"
"$C" lightsout "$W/dots/two"; "$C" freshenup "$W/dots/one" >/dev/null
check "until it gets a fresh container" "$($C run "$W/dots/one" cat "$W/dots/two/file" </dev/null 2>&1)" "secret"
"$C" rm "$W/dots/one"; "$C" rm "$W/dots/two"
mkdir -p "$W/fake/.config/cathouse" "$W/fake/.config/nvim"; git -C "$W/fake/.config" init -q; echo key >"$W/fake/.config/cathouse/env"
check "a private folder that's a repository isn't shared from inside" "$(HOME=$W/fake CATHOUSE_ENV=$HOME/.config/cathouse/env $C run "$W/fake/.config/nvim" ls "$W/fake/.config/cathouse" </dev/null 2>&1)" "No such file"
"$C" rm "$W/fake/.config/nvim"
check "warmup starts a Git project's first session" "$($C warmup "$W/one" 2>&1; $C lineup | grep -c "/one$")" "$($C name "folder:$W/one")
1"
"$C" rm "$W/one"
if [ -x "${C%/*}/codex-real" ]; then
  "$C" rm "$W/plain" >/dev/null 2>&1; $C run "$W/plain" true </dev/null; model=${CATHOUSE_TEST_MODEL:-gpt-6.3-astra}
  incus exec "$p" -- true </dev/null; printf 'codex exec --skip-git-repo-check -m %s "CODEWORD-shell%s"\nexit\n' "$model" "$X" | $C visit "$W/plain" >/dev/null 2>&1; "$C" checkout "$W/plain"
  check "Codex started from a shell keeps its history" "$($C run "$W/plain" codex exec --skip-git-repo-check -m "$model" resume --last 'where were we?' </dev/null 2>&1)" "CODEWORD-shell$X"
fi
printf 'cd %q\n%q run %q sh -c "echo out; echo err >&2" >%q 2>%q\n' "$W" "$C" "$W/plain" "$W/o" "$W/e" >"$W/tty.sh"; script -qec "bash $W/tty.sh" /dev/null </dev/null >/dev/null 2>&1
check "output saved from a terminal arrives unchanged" "$(od -c "$W/o" | head -1) $(grep -c err "$W/e")" "0000000   o   u   t  \\n 1"
mkdir "$W/former"; $C run "$W/former" sleep 60 </dev/null & up "$W/former"; mv "$W/former" "$W/current"
check "a renamed folder can't be opened twice" "$($C run "$W/current" true </dev/null 2>&1)" "another session is already open on these files"
"$C" rm "$W/former" 2>/dev/null; wait $! 2>/dev/null; "$C" rm "$W/current" 2>/dev/null
mkdir "$W/incoming" "$W/dest"; $C run "$W/incoming" sleep 60 </dev/null & up "$W/incoming"; mv "$W/incoming" "$W/dest/inside"
check "nor from a folder it was moved into" "$($C run "$W/dest" true </dev/null 2>&1)" "another session is already open on these files"
"$C" rm "$W/incoming" 2>/dev/null; wait $! 2>/dev/null; "$C" rm "$W/dest" 2>/dev/null
mkdir -p "$B/scratch/e2e-$X"
check "a chat without a project works" "$(T3CODE_THREAD_ID=scratch-$X $C exec "scratch-$X" "$B/scratch/e2e-$X" sh -c 'echo ok >made; cat made' </dev/null 2>&1)" "ok"
"$C" rm "scratch-$X"; rm -r "${B:?}/scratch/e2e-$X"
mkdir "$W/u1" "$W/u2"; "$C" warmup "u1$X" "$W/u1" >/dev/null; "$C" warmup "u2$X" "$W/u2" >/dev/null; mv "$W/u1" "$W/u1-away"
check "nor by a session whose own folder went away" "$($C warmup "u1$X" "$W/u2" 2>&1)" "another session is already open on these files"
"$C" rm "u1$X"; "$C" rm "u2$X"
mkdir "$W/alpha" "$W/bravo"; "$C" warmup "red$X" "$W/alpha" >/dev/null; "$C" warmup "blue$X" "$W/bravo" >/dev/null
check "a named session keeps its folder" "$($C warmup "red$X" "$W/bravo" 2>&1; incus config device get "$($C name "red$X")" work path </dev/null)" "belongs to ~${W#"$HOME"}/alpha. Leave out the name to use this folder's own:  cathouse warmup <folder>
$W/alpha"
"$C" rm "red$X"; "$C" rm "blue$X"
mkdir "$W/notes"; "$C" warmup "n1$X" "$W/notes" >/dev/null
check "named sessions can't share files either" "$($C warmup "n2$X" "$W/notes" 2>&1)" "another session is already open on these files"
check "and a refused one leaves nothing behind" "$($C lineup | grep -c /notes)" "1"
"$C" rm "n1$X"
check "survives a limit that isn't a number" "$(CATHOUSE_MAX_RUNNING=abc $C run "$W/plain" echo went-on </dev/null 2>&1)" "went-on"
check "won't share the whole home folder" "$($C run "$HOME" true </dev/null 2>&1)" "whole home folder"
mkdir "$W/bin"; printf '#!/bin/sh\ncase "$*" in "list ^cathouse"*) echo no >&2; exit 1 ;; esac\nexec %s "$@"\n' "$(command -v incus)" >"$W/bin/incus"; chmod +x "$W/bin/incus"
$C run "$W/plain" sudo touch /opt/precious </dev/null
mkdir "$W/deaf-list"; printf '#!/bin/sh\ncase "$*" in "list ^cathouse-[0-9a-f]{12}"*"status=running"*) echo no >&2; exit 1 ;; esac\nexec %s "$@"\n' "$(command -v incus)" >"$W/deaf-list/incus"; chmod +x "$W/deaf-list/incus"
$C run "$W/plain" sleep 60 </dev/null & up "$W/plain"
check "never opens files twice because Incus didn't answer" "$(PATH=$W/deaf-list:$PATH $C warmup "dl$X" "$W/plain" 2>&1)" "couldn't get the list of sessions"
"$C" lightsout "$W/plain"; wait $! 2>/dev/null; "$C" rm "dl$X" 2>/dev/null
check "a failed lookup is an error" "$(PATH=$W/bin:$PATH $C run "$W/plain" true </dev/null 2>&1)" "couldn't get the list of sessions"
check "and deletes nothing" "$($C run "$W/plain" ls /opt/precious </dev/null 2>&1)" "/opt/precious"

# A full pool shows up as all sorts of errors, so this stands in for one.
cat >"$W/bin/incus" <<E
#!/bin/sh
case "\$*" in
  "start cathouse-"*|"copy cathouse-base"*) echo "Error: Failed to create credentials directory" >&2; exit 1 ;;
  "query /1.0/storage-pools/"*) echo "{\\"space\\":{\\"total\\":16106127360,\\"used\\":\${POOL_USED:-15636365312}}}"; exit ;;
esac
exec $(command -v incus) "\$@"
E
chmod +x "$W/bin/incus"; "$C" stop "$W/plain"; mkdir "$W/newcomer"
check "full storage is the reason given when reopening" "$(PATH=$W/bin:$PATH $C run "$W/plain" true </dev/null 2>&1 | grep '^cathouse: ' | tail -1)" "the storage for containers is full"
check "and for a new session" "$(PATH=$W/bin:$PATH $C run "$W/newcomer" true </dev/null 2>&1 | grep '^cathouse: ' | tail -1)" "the storage for containers is full"
check "but not when there's room" "$(POOL_USED=1071489024 PATH=$W/bin:$PATH $C run "$W/plain" true </dev/null 2>&1 | grep '^cathouse: ' | tail -1)" "couldn't start"
check "and nothing was lost" "$($C run "$W/plain" ls /opt/precious </dev/null 2>&1)" "/opt/precious"

# A fresh container only replaces the old one once it runs, and keeps its settings.
mkdir "$W/keeper"; k=$($C name "folder:$W/keeper"); $C run "$W/keeper" sudo touch /opt/mine </dev/null; "$C" overnight "$k"
mv "$W/keeper" "$W/moved"
check "a failed fresh container says so" "$($C freshenup "$k" 2>&1; echo "exit=$?")" "exit=1"
mv "$W/moved" "$W/keeper"
check "and keeps the old one" "$($C run "$W/keeper" ls /opt/mine </dev/null 2>&1)" "/opt/mine"
check "a start that can't work keeps it too" "$(CATHOUSE_BASE=no-such-base $C freshenup "$k" 2>&1; $C run "$W/keeper" ls /opt/mine </dev/null 2>&1)" "/opt/mine"
"$C" freshenup "$k" >/dev/null 2>&1
check "freshening up keeps overnight on" "$(incus config get "$k" user.cathouse.keep </dev/null) $($C run "$W/keeper" ls /opt/mine </dev/null 2>&1)" "true ls: cannot access"
mkdir "$W/extra"; before=$(incus list '^cathouse-[0-9a-f]{12}$' status=running -c n -f csv </dev/null | sort | paste -sd' ')
CATHOUSE_EXTRA=1 CATHOUSE_MAX_RUNNING=1 $C run "$W/extra" true </dev/null; "$C" rm "folder:$W/extra"
check "a sign-in's container stops nothing" "$(incus list '^cathouse-[0-9a-f]{12}$' status=running -c n -f csv </dev/null | sort | paste -sd' ')" "$before"
"$C" checkout "$k"
check "works with no T3 Code data at all" "$(CLAUDE_CONFIG_DIR=$W/none/claude CATHOUSE_T3_HOME=$W/none $C run "$W/plain" echo hi </dev/null 2>&1; CATHOUSE_T3_HOME=$W/none "$C" clean 2>&1)" "hi"
"$C" checkout "$p"
if [ -x "${C%/*}/codex-real" ]; then
  cleanup
  T1= T2=
  model=${CATHOUSE_TEST_MODEL:-gpt-6.3-astra}
  CATHOUSE_CODEX_URL=$(sed -n 's/^CATHOUSE_CODEX_URL=//p' "$HOME/.config/cathouse/env" | tail -1)
  export CATHOUSE_CODEX_URL
  codex_chat() {
    timeout $D t3 thread start --base-dir "$B" "$W/repo" "CODEWORD-$1
SHELL: $2
RUN: cat /proc/sys/kernel/hostname > host; cat host > /tmp/cathouse-$X; sleep 1; echo shell=\$0; cat /tmp/cathouse-$X" \
      --title "$1" --worktree main --branch "$1" --provider codex --model "$model" --wait --json </dev/null | head -1
  }
  codex_chat "c$X" /bin/sh >"$W/3" & codex_chat "d$X" /bin/bash >"$W/4" & wait
  T3=$(jq -r .threadId "$W/3"); T4=$(jq -r .threadId "$W/4")
  n=$($C name "$T3"); m=$($C name "$T4")
  check "Codex sh in chat 1" "$(cat "$W/3")" "$n"
  check "Codex bash in chat 2" "$(cat "$W/4")" "$m"
  check "Codex wrote each worktree" "$(cat "$(tree "c$X")/host" "$(tree "d$X")/host" | paste -sd' ')" "$n $m"
  check "Codex did not write host /tmp" "$(test ! -e "/tmp/cathouse-$X" && echo clean)" clean
  check "Codex explicitly selects zsh" "$(say "$T3" 'SHELL: zsh
RUN: echo "${ZSH_VERSION:+zsh}-$(hostname)"')" "zsh-$n"
  check "Codex interactive stdin" "$(say "$T4" 'TTY:
RUN: read x; echo "$x-$(hostname)"')" "from-stdin-$m"
  timeout 200 python3 "$(dirname "$0")/interrupt.py" "e2e-int-$X" "$(tree "d$X")" "$model" "$W/repo" >"$W/int" </dev/null &
  interrupt=$!
  "$C" rm "$T3"
  check "Codex remembers a deleted container's chat" "$(say "$T3" "where were we?")" "CODEWORD-c$X"
  check "Codex resumes in a clean container" "$(say "$T3" "RUN: test ! -e /tmp/cathouse-$X && echo fresh-\$(hostname)")" "fresh-$n"
  wait "$interrupt"
  check "Codex interrupt stops a sandboxed process" "$(cat "$W/int")" stopped
  check "Codex refuses the shared checkout" "$(cat "$W/int")" refused
fi
mkdir "$W/stream"; cat >"$W/stream/s.py" <<'E'
import http.server, time
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s):
        s.send_response(200); s.end_headers()
        while 1: s.wfile.write(b"x"); time.sleep(1)
http.server.ThreadingHTTPServer(("127.0.0.1", 4322), H).serve_forever()
E
S=$(date '+%F %T'); $C run "$W/stream" sh -c 'setsid python3 s.py >/dev/null 2>&1 & sleep 1' </dev/null
for _ in {1..60}; do u=$(journalctl --user -u cathouse-ports -o cat --no-pager --since "$S" | sed -n "s/.*port 4322 is at //p" | tail -1); [ -n "$u" ] && break; sleep .5; done
check "lineup shows where a dev server is" "$($C lineup | grep /stream)" "${u#http://}"
curl -sN -m 14 --retry 5 --retry-delay 1 --retry-connrefused "$u" >/dev/null & sleep 9; CATHOUSE_IDLE=6 "$C" clean >/dev/null
check "a preview that's still streaming isn't idle" "$($C lineup | grep /stream)" "running"
wait $!; "$C" rm "$W/stream"
check "history stays put, whatever the caller's own Claude folder" "$(CLAUDE_CONFIG_DIR=$W/other $C run "$W/plain" sh -c 'echo $CLAUDE_CONFIG_DIR; ls -d '"$W/other" </dev/null 2>&1)" "$B/claude
ls: cannot access"
python3 -c 'import http.server,socket
class S(http.server.HTTPServer): address_family = socket.AF_INET6
S(("::1", 4331), http.server.BaseHTTPRequestHandler).serve_forever()' >/dev/null 2>&1 & own=$!; mkdir "$W/both"; echo from-the-session >"$W/both/index.html"
$C run "$W/both" sh -c 'setsid python3 -m http.server 4331 >/dev/null 2>&1 & sleep 1' </dev/null
for _ in {1..60}; do u=$($C lineup | grep /both | grep -o 'localhost:[0-9]*'); [ -n "$u" ] && break; sleep .5; done; sleep 1
check "a dev server never gets an address that's yours" "$([ "$u" != localhost:4331 ] && echo another) $(curl -s -m 3 "$u")" "another from-the-session"
kill $own; "$C" rm "$W/both"
printf 'ANTHROPIC_MODEL=last-line' | cat "$HOME/.config/cathouse/env" - >"$W/noeol"
check "reads a settings file without a final newline" "$(CATHOUSE_ENV=$W/noeol $C run "$W/plain" sh -c 'echo $ANTHROPIC_MODEL' </dev/null 2>&1)" "last-line"
mkdir "$W/a,b"; $C run "$W/a,b" true </dev/null
check "lists folders with commas as they are" "$($C lineup)" "/a,b"
f=$($C name "folder:$W/a,b"); $C run "$W/a,b" sudo touch /opt/mine </dev/null
"$C" freshenup "$f" >/dev/null 2>&1 & sleep .7
check "a command waits for a fresh container on its way" "$($C run "$W/a,b" sh -c 'test ! -e /opt/mine && echo came-up-fresh' </dev/null 2>&1)" "came-up-fresh"
wait $!; incus stop -f "$f" </dev/null; incus rename "$f" "cathouse-old-${f#cathouse-}" </dev/null
check "recovers from an interrupted one" "[$($C run "$W/a,b" echo recovered </dev/null 2>/dev/null)$(incus list '^cathouse-old-' -c n -f csv </dev/null)]" "[recovered]"
incus stop -f "$f" </dev/null; $C run "$W/a,b" sudo touch /opt/last-good </dev/null; incus stop -f "$f" </dev/null; incus rename "$f" "cathouse-old-${f#cathouse-}" </dev/null; incus copy cathouse-base/ready "$f" </dev/null
CATHOUSE_BASE=no-such-base $C freshenup "$f" >/dev/null 2>&1
check "and never gives up the last good one" "$($C run "$W/a,b" ls /opt/last-good </dev/null 2>&1)" "/opt/last-good"
"$C" rm "$f"
if [ -x "${C%/*}/pi-real" ]; then
  mv "$B/pi/settings.json" "$W/pi-settings" 2>/dev/null
  check "Pi starts on the gateway, and its key goes nowhere else" "$($C run "$W/plain" pi -p --offline 'RUN: echo at-$(hostname)-${ANTHROPIC_AUTH_TOKEN:-unset}' </dev/null 2>&1)" "at-$p-unset"
  mv "$W/pi-settings" "$B/pi/settings.json" 2>/dev/null
fi
if [ -x "${C%/*}/opencode-real" ]; then
  sed 's#^ANTHROPIC_BASE_URL=.*#ANTHROPIC_BASE_URL=http://127.0.0.1:9#; s#^CATHOUSE_CODEX_URL=.*#CATHOUSE_CODEX_URL=http://127.0.0.1:9/v1#' "$HOME/.config/cathouse/env" >"$W/deaf"
  mv "$B/opencode/state" "$W/oc-state" 2>/dev/null
  check "OpenCode never falls back to a stranger's model" "$(CATHOUSE_ENV=$W/deaf CATHOUSE_CODEX_URL=http://127.0.0.1:9/v1 $C run "$W/plain" opencode run hello </dev/null 2>&1)" "your gateway gave no models"
  mkdir -p "$B/opencode/state/$p/opencode"; echo '{"recent":[{"providerID":"cathouse-anthropic","modelID":"claude-sonnet-5-6"}]}' >"$B/opencode/state/$p/opencode/model.json"
  check "not even with one of its models remembered" "$(CATHOUSE_ENV=$W/deaf CATHOUSE_CODEX_URL=http://127.0.0.1:9/v1 $C run "$W/plain" opencode run hello </dev/null 2>&1)" "your gateway gave no models"
  grep -vE '^(ANTHROPIC|CATHOUSE_CODEX)_' "$HOME/.config/cathouse/env" >"$W/direct"; printf 'CATHOUSE_CODEX_URL=https://api.openai.com/v1\nCATHOUSE_CODEX_KEY=sk-not-real\n' >>"$W/direct"
  sed '/^ANTHROPIC_AUTH_TOKEN/d; /^CATHOUSE_CODEX/d' "$HOME/.config/cathouse/env" >"$W/keyless"; rm -rf "$B/opencode/state"
  check "OpenCode uses a gateway that needs no key" "$(env -u CATHOUSE_CODEX_URL -u CATHOUSE_CODEX_KEY CATHOUSE_ENV="$W/keyless" "$C" run "$W/plain" opencode run --auto 'RUN: echo keyless-works' </dev/null 2>&1)" "keyless-works"
  direct() { env -u ANTHROPIC_BASE_URL -u ANTHROPIC_AUTH_TOKEN CATHOUSE_ENV="$W/direct" CATHOUSE_CODEX_URL=https://api.openai.com/v1 CATHOUSE_CODEX_KEY=sk-not-real "$C" run "$W/plain" "$@" </dev/null 2>&1; }
  check "OpenCode works with an OpenAI key of your own" "$(direct opencode run --help)" "opencode run"
  check "serves T3 Code with one" "$(direct sh -c 'sleep 9 | OPENCODE_PASSWORD=x timeout 8 opencode serve --stdio --hostname=127.0.0.1 --port=49777')" "49777"
  check "and won't start on a stranger's model when it's refused" "$(rm -rf "$B/opencode/state"; direct opencode run hello)" "with your API key"
  rm -rf "$B/opencode/state"; mv "$W/oc-state" "$B/opencode/state" 2>/dev/null
fi
for agent in pi opencode; do
  [ -x "${C%/*}/$agent-real" ] || continue
  cleanup
  T1= T2= T3= T4=
  model=cathouse-anthropic/claude-sonnet-5-6
  if [ "$agent" = pi ]; then args=(-p --offline); else args=(run --auto); fi
  guard='test -z "$CLAUDE_CODE_OAUTH_TOKEN$CODEX_HOME" && test ! -e "$CATHOUSE_T3_HOME/codex/auth.json" && ! mountpoint -q "$CATHOUSE_T3_HOME/codex"'
  check "$agent from the terminal without plan credentials" "$(CLAUDE_CODE_OAUTH_TOKEN=must-not-escape "$C" entertain "$W/plain" "$agent" "${args[@]}" --model "$model" "RUN: $guard && echo safe-\$(hostname)" </dev/null 2>&1)" "safe-$p"
  check "$agent through OpenAI Responses" "$("$C" entertain "$W/plain" "$agent" "${args[@]}" --model cathouse-openai/gpt-6.3-astra 'RUN: echo at-$(hostname)' </dev/null 2>&1)" "at-$p"
  "$C" rm "$p"
  # What an agent installs the usual way is its own: in its home folder, out of the shared history, and gone with the container.
  install='mkdir -p ~/.local/bin ~/.local/share/tool ~/.cache/tool ~/.config/tool "${XDG_DATA_HOME:-$HOME/.local/share}/tool2" && echo x >~/.local/bin/tool && env | grep -c "XDG_.*cathouse"; echo installed-in-$(stat -c %U ~/.local)'
  mkdir -p "$W/other"
  check "$agent can install things in its home folder" "$("$C" run "$W/plain" "$agent" "${args[@]}" --model "$model" "RUN: $install" </dev/null 2>&1)" "0
installed-in-$(id -un)"
  check "and no other session gets them" "$("$C" run "$W/other" "$agent" "${args[@]}" --model "$model" 'RUN: ls ~/.local/bin/tool ~/.local/share/tool ~/.local/share/tool2 2>&1 | grep -c "No such"' </dev/null 2>&1; find "$B/$agent" -name 'tool*' -newer "$W/other" -maxdepth 4 | head -3)" "3"
  "$C" rm "$W/other"
  chat() {
    timeout $D t3 thread start --base-dir "$B" "$W/repo" "CODEWORD-$1
RUN: $guard && cat /proc/sys/kernel/hostname > host && cp host /tmp/$agent-$X && sleep 1 && cat /tmp/$agent-$X" \
      --title "$1" --worktree main --branch "$1" --provider "$agent" --model "$model" --wait --json </dev/null | head -1
  }
  a=${agent}a$X b=${agent}b$X
  chat "$a" >"$W/a" & chat "$b" >"$W/b" & wait
  T1=$(jq -r .threadId "$W/a"); T2=$(jq -r .threadId "$W/b")
  n=$($C name "$T1"); m=$($C name "$T2")
  check "$agent in chat 1" "$(cat "$W/a")" "$n"
  check "$agent in chat 2" "$(cat "$W/b")" "$m"
  check "$agent wrote both worktrees" "$(cat "$(tree "$a")/host" "$(tree "$b")/host" | paste -sd' ')" "$n $m"
  say "$T1" "WRITE: edit $a" >/dev/null & say "$T2" "WRITE: edit $b" >/dev/null & wait
  check "$agent edited the right files" "$(cat "$(tree "$a")/edit") $(cat "$(tree "$b")/edit")" "$a $b"
  check "$agent left the host alone" "$(test ! -e "/tmp/$agent-$X" && test ! -e "$W/repo/host" && echo clean)" clean
  "$C" rm "$T1"
  check "$agent remembers a deleted container's chat" "$(say "$T1" 'where were we?')" "CODEWORD-$a"
  check "$agent resumes in a clean container" "$(say "$T1" "RUN: test ! -e /tmp/$agent-$X && echo fresh-\$(hostname)")" "fresh-$n"
  "$C" stop "$T2"
  check "$agent resumes a stopped container" "$(say "$T2" 'RUN: echo back-$(hostname)')" "back-$m"
  "$C" rm "$T2"
  timeout 200 python3 "$(dirname "$0")/agent_interrupt.py" "$agent" "$T2" "$(tree "$b")" "$W/repo" "$model" >"$W/int" </dev/null
  check "$agent refuses the shared checkout" "$(cat "$W/int")" refused
  check "$agent gets the image and interrupt stops the process" "$(cat "$W/int")" stopped
done
# Archived chats give up their container after a minute, and deleted ones at once. Set in T3 Code's database, as its command line can't.
cleanup
new "arc$X" "CODEWORD-arc$X" >"$W/a" & new "del$X" "CODEWORD-del$X" >"$W/b" & wait
T1=$(jq -r .threadId "$W/a"); T2=$(jq -r .threadId "$W/b")
mark() { python3 -I -c 'import sqlite3,sys; d=sqlite3.connect(sys.argv[1],timeout=20); d.execute(f"update orchestration_v2_projection_threads set {sys.argv[2]}=strftime(\"%Y-%m-%dT%H:%M:%fZ\",\"now\") where thread_id=?",(sys.argv[3],)); d.commit()' "$B/userdata/statev2.sqlite" "$1" "$2"; }
both() { echo "$(state "$T1"),$(state "$T2")"; }
ends() { $C ls --json | jq -r --arg s "$($C name "$1")" '.[] | select(.session == $s) | "\(.settled) \(.stopsInSeconds != null) \(.removedInSeconds != null)"'; }   # settled, stops, goes
before=$(both); mark archived_at "$T1"; check "an archived chat's container is announced to go" "$(ends "$T1") $(ends "$T2")" "null true true null true false"; CATHOUSE_ARCHIVE_GRACE=600 "$C" clean >/dev/null 2>&1
check "archiving a chat can still be undone" "$before $(both)" "RUNNING,RUNNING RUNNING,RUNNING"
mark deleted_at "$T2"
printf '#!/bin/sh\ncase "$1" in delete) echo no >&2; exit 1 ;; esac\nexec %s "$@"\n' "$(command -v incus)" >"$W/bin/incus"
check "a cleanup that fails says so" "$(PATH=$W/bin:$PATH CATHOUSE_ARCHIVE_GRACE=0 "$C" clean 2>&1; echo "exit=$?")" "exit=1"
for _ in 1 2 3; do CATHOUSE_ARCHIVE_GRACE=0 "$C" clean >/dev/null 2>&1; [ "$(both)" = , ] && break; sleep 3; done   # the one that runs every minute may be busy with it
check "then archived and deleted chats' containers go" "[$(both)]" "[,]"
check "but never their files" "$(ls -d "$(tree "arc$X")" "$(tree "del$X")" | wc -l)" "2"
T1= T2=
# A project that is itself a worktree is still one that others would share.
git -C "$W/repo" worktree add -q -b "wt$X" "$W/wt" main; t3 project add --base-dir "$B" "$W/wt" </dev/null >/dev/null
T1=$(timeout 60 t3 thread start --base-dir "$B" "$W/wt" hello --title "wt$X" --provider claudeAgent --model claude-sonnet-5-6 --wait --json </dev/null 2>/dev/null | head -1 | jq -r .threadId)
check "a project that's itself a worktree is refused too" "$(T3CODE_THREAD_ID=$T1 $C start "$T1" "$W/wt" 2>&1)" "the project's own checkout"
"$C" rm "$T1"; T1=
# Interrupted at every awkward moment.
mkdir "$W/cut"; f=$($C name "folder:$W/cut"); real=$(command -v incus)
printf '#!/bin/sh\n%s "$@"; s=$?; case "$1" in copy) kill -9 $PPID ;; esac; exit $s\n' "$real" >"$W/bin/incus"
PATH=$W/bin:$PATH $C warmup "$W/cut" >/dev/null 2>&1; left=$(incus list "^$f\$" -c s -f csv </dev/null)
$C warmup "$W/cut" >/dev/null 2>&1
check "one that was killed while being made is made again, with its limits" "$left $(incus config device get "$f" root size </dev/null) $(incus config device get "$f" t3 listen </dev/null)" "STOPPED $([ "$(incus config get cathouse-base user.cathouse.desktop </dev/null)" = 1 ] && echo 11520MiB || echo 10GiB) tcp:127.0.0.1:3780"
"$C" rm "$W/cut"
printf '#!/bin/sh\ncase "$1" in start) sleep 20 ;; esac\nexec %s "$@"\n' "$real" >"$W/bin/incus"
PATH=$W/bin:$PATH timeout 8 $C warmup "$W/cut" >/dev/null 2>&1; sleep 1
check "a cancelled start undoes itself, and holds nobody up" "[$(incus list "^$f\$" -c s -f csv </dev/null)] $(flock -n "$XDG_RUNTIME_DIR/cathouse/start.lock" echo free)" "[] free"
printf '#!/bin/sh\ncase "$1" in exec) case "$*" in *setpriv*) exit 1 ;; esac ;; esac\nexec %s "$@"\n' "$real" >"$W/bin/incus"
CLAUDE_CODE_OAUTH_TOKEN=left-behind PATH=$W/bin:$PATH $C run "$W/cut" codex --version >/dev/null 2>&1; left=$(ls "$XDG_RUNTIME_DIR/cathouse/$f" | grep -c '^env')
if [ -x "${C%/*}/pi-real" ]; then
  $C run "$W/cut" pi --version </dev/null >/dev/null 2>&1
  check "a failed command's sign-in never reaches the other kind of agent" "$left $(ls "$XDG_RUNTIME_DIR/cathouse/$f" | grep -c '^env')" "1 0"
fi
"$C" rm "$W/cut"
# Two projects' worth of ways to reach somebody else's things.
mkdir "$W/suffix"; git -C "$W/suffix" init -q -b main; mkdir "$W/suffix/src"; echo x >"$W/suffix/src/x"; git -C "$W/suffix" add .; git -C "$W/suffix" -c user.name=t -c user.email=t@example.invalid commit -qm x
git -C "$W/suffix" worktree add -q "$W/src"; git -C "$W/suffix" worktree add -q "$W/suffix/own"
check "a folder's name can't stand for another session's worktree" "$($C run "$W/suffix" git worktree remove src </dev/null 2>&1; git -C "$W/src" status --short --branch)" "## src"
check "and removing one that's here still works" "$($C run "$W/suffix" sh -c 'cd src && git worktree remove ../own && echo removed' </dev/null 2>&1; ls -d "$W/suffix/own" 2>&1)" "removed"
git -C "$W/suffix" worktree add -q -b old "$W/-old"; mkdir "$W/suffix/-old" "$W/suffix/docs"; git -C "$W/suffix" worktree add -q "$W/docs"; git -C "$W/suffix" config alias.wt worktree
$C run "$W/suffix" sh -c 'git worktree remove -- -old; git wt remove docs; git wt prune' </dev/null >/dev/null 2>&1
check "not with a dash in front, nor through an alias" "$(git -C "$W/-old" status --short --branch 2>&1) $(git -C "$W/docs" status --short --branch 2>&1)" "## old ## docs"
echo staged >"$W/docs/src/x"; git -C "$W/docs" add src/x; echo draft >"$W/docs/src/x"
git -C "$W/suffix" config alias.wt '-c color.ui=always worktree'
git -C "$W/suffix" config alias.tidy '!git worktree prune -v && git branch --merged'
git -C "$W/suffix" config alias.quoted '"worktree" prune'
$C run "$W/suffix" sh -c 'git wt prune; git tidy; git quoted' </dev/null >/dev/null 2>&1
check "worktree shortcuts preserve another session's index and draft" "$(git -C "$W/docs" show :src/x) $(cat "$W/docs/src/x")" "staged draft"
"$C" rm "$W/suffix"
mkdir "$W/bare"; t3 project add --base-dir "$B" "$W/bare" </dev/null >/dev/null
check "chats can't share a project without Git" "$(timeout $D t3 thread start --base-dir "$B" "$W/bare" hello --title "bare$X" --provider claudeAgent --model claude-sonnet-5-6 --wait --json </dev/null 2>/dev/null | head -1)" "isn't a Git repository"
mkdir -p "$B/scratch/promoted$X"; t3 project add --base-dir "$B" "$B/scratch/promoted$X" </dev/null >/dev/null
check "nor a scratch folder made into a project" "$(timeout $D t3 thread start --base-dir "$B" "$B/scratch/promoted$X" hello --title "pro$X" --provider claudeAgent --model claude-sonnet-5-6 --wait --json </dev/null 2>/dev/null | head -1)" "isn't a Git repository"
T1=$(timeout $D t3 thread start --base-dir "$B" "$W/bare" hello --title "old$X" --provider claudeAgent --model claude-sonnet-5-6 --wait --json </dev/null 2>/dev/null | head -1 | jq -r .threadId); CATHOUSE_ALLOW_SHARED=1 $C start "$T1" "$W/bare" >/dev/null   # as an older version would have
check "nor one that an older version let in" "$(say "$T1" hello)" "isn't a Git repository"
"$C" rm "$T1"; T1=; rmdir "$B/scratch/promoted$X"
printf 'CATHOUSE_CODEX_URL=http://127.0.0.1:9/v1\nCATHOUSE_CODEX_KEY=saved-key\n' >"$W/pair"
pair() { env -u CATHOUSE_CODEX_URL -u CATHOUSE_CODEX_KEY CATHOUSE_ENV="$W/pair" "$@" "$C" run "$W/plain" sh -c 'echo "[$CATHOUSE_CODEX_URL $CATHOUSE_CODEX_KEY]"' </dev/null 2>/dev/null; }
check "a saved key never goes to an address from elsewhere" "$(pair CATHOUSE_CODEX_URL=http://127.0.0.1:7/v1)" "[http://127.0.0.1:7/v1 none]"
check "nor another key to the saved address" "$(pair CATHOUSE_CODEX_KEY=other-key)" "[http://127.0.0.1:9/v1 saved-key]"
new "own$X" "CODEWORD-own$X" >"$W/a"; T1=$(jq -r .threadId "$W/a"); printf 'sleep 12; echo finished >/tmp/finished\n' | $C visit "$T1" >/dev/null 2>&1 & sleep 7
CATHOUSE_IDLE=3 "$C" clean >/dev/null 2>&1; wait $!
check "your own command keeps a chat's container going" "$(incus exec "$($C name "$T1")" -- cat /tmp/finished </dev/null 2>&1)" "finished"
$C exec "$T1" "$(tree "own$X")" claude -p 'RUN: sleep 12; echo by-hand >/tmp/finished' --dangerously-skip-permissions </dev/null >/dev/null 2>&1 & sleep 8
CATHOUSE_IDLE=3 "$C" clean >/dev/null 2>&1; wait $!
check "and so does an agent you started there" "$(incus exec "$($C name "$T1")" -- cat /tmp/finished </dev/null 2>&1)" "by-hand"
sleep 4; CATHOUSE_IDLE=3 "$C" clean >/dev/null 2>&1
check "but not the one T3 Code keeps ready" "$(state "$T1")" "STOPPED"
"$C" rm "$T1"; T1=
# What the page asks for is only done to the container it showed.
mkdir "$W/shown"; $C run "$W/shown" true </dev/null
check "the page can't act on a container that was replaced" "$(CATHOUSE_EXPECT=another $C checkout "$W/shown" 2>&1 | grep -c "in the meantime"; $C lineup | grep -c /shown)" "1
1"
"$C" rm "$W/shown"
# The uninstaller, let loose on a copy with everything outside it faked: "delete history" never touches a working copy.
u=$W/un; copy=$u/t3/worktrees/repo/tree; mkdir -p "$u/fake" "$u/home" "$u/t3/claude" "$copy/empty" "$u/t3/worktrees/gone"
for c in incus systemctl sudo loginctl; do printf '#!/bin/sh\nexit 0\n' >"$u/fake/$c"; chmod +x "$u/fake/$c"; done
git -C "$copy" init -q nested; echo draft >"$copy/nested/draft"; list() { (cd "$copy" && find . | sort | sha256sum); }; before=$(list)
HOME=$u/home PATH=$u/fake:$PATH CATHOUSE_T3_HOME=$u/t3 XDG_RUNTIME_DIR=$u/run CATHOUSE_YES=1 CATHOUSE_HISTORY=1 sh "${C%/bin/*}/uninstall.sh" </dev/null >/dev/null 2>&1
check "uninstalling leaves working copies exactly as they were" "$(list) $(git -C "$copy/nested" status -s)" "$before ?? draft"
check "and still removes the history" "$(ls "$u/t3")" "worktrees"

# Chats without a project that begin with a link. Settling has no command, so that's written to T3 Code's database as its server would.
cleanup; T1= T2= T3= T4=
SCR=$B/scratch; mkdir -p "$SCR"; t3 project add --base-dir "$B" "$SCR" </dev/null >/dev/null 2>&1
mkdir "$W/www"; git clone -q --bare "$W/one" "$W/www/far.git"; git -C "$W/www/far.git" update-server-info
(cd "$W/www" && exec python3 -m http.server 8479 --bind 127.0.0.1 >/dev/null 2>&1) & www=$!; far=http://127.0.0.1:8479
linked() { timeout $D t3 thread start --base-dir "$B" "$SCR" "$1" --title "$2" --provider "${3:-claudeAgent}" --model "${4:-claude-sonnet-5-6}" --wait --json </dev/null 2>/dev/null | head -1 >"$W/linked"; T4=$(jq -r .threadId "$W/linked"); at=$(db "select json_extract(payload_json,'\$.worktreePath') from orchestration_v2_projection_threads where thread_id='$T4'"); }
db() { sqlite3 -cmd ".timeout 9000" "$B/userdata/statev2.sqlite" "$1"; }
settle() { # thread command-id
  db "update orchestration_v2_projection_threads set payload_json=json_set(payload_json,'\$.settledOverride','settled') where thread_id='$1';
      insert into orchestration_command_receipts(command_id,aggregate_kind,aggregate_id,command_type,accepted_at,result_sequence,status) values('$2','thread','$1','thread.settle',strftime('%Y-%m-%dT%H:%M:%fZ','now','-1 hour'),(select max(result_sequence)+1 from orchestration_command_receipts),'accepted')"; }
linked "$far/far.git have a look
RUN: git log --format=%s; git remote get-url origin" "link-$X"
check "a link in the first message is cloned before the agent starts" "$(jq -r .reply "$W/linked")" "i
$far/far.git"
check "lineup names the repository" "$("$C" lineup)" "127.0.0.1/8479/far"
"$C" clean; check "an open chat keeps its clone" "$(ls -A "$at")" ".git"
say "$T4" "RUN: echo draft >draft; echo ok" >/dev/null; settle "$T4" "server:auto-settle:$T4:x"; check "a settled chat's isn't said to only stop" "$(ends "$T4")" "automatic false false"
"$C" overnight "$T4"; check "but one that's kept on is left alone" "$(ends "$T4")" "null false false"; "$C" overnight "$T4" off
"$C" clean >"$W/kept"
check "settled by T3 Code, unsaved work is kept" "$(cat "$at/draft") $(cat "$W/kept")" "draft 127.0.0.1/8479/far: kept, because it has uncommitted changes"
check "and lineup says why" "$("$C" lineup)" "(settled, kept for uncommitted changes)"
settle "$T4" "$(cat /proc/sys/kernel/random/uuid)"; "$C" clean >/dev/null
check "settled by you, everything goes" "$(ls -d "$at") [$(ls -A "$at")] [$(state "$T4")]" "$at [] []"
check "writing in it again brings a new clone" "$(say "$T4" "RUN: git log --format=%s; ls")" "RESULT: i"
db "update orchestration_v2_projection_threads set deleted_at=strftime('%Y-%m-%dT%H:%M:%fZ','now','-1 hour') where thread_id='$T4'"; "$C" clean >/dev/null
check "and once the chat is deleted nothing is left" "[$(ls -d "$at" 2>/dev/null)] [$(state "$T4")] [$(ls "$B/clones" | grep "^${at##*/}")]" "[] [] []"
linked "$far/far.git
RUN: git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m mine; sudo mkdir -p owned/by; sudo touch owned/by/root; echo owned >>.git/info/exclude; echo ok" "commit-$X"
settle "$T4" "server:auto-settle:$T4:y"; check "an unpushed commit is kept too" "$("$C" clean)" "unpushed commits"
git -C "$at" tag mine; git -C "$at" reset -q --hard origin/main; "$C" clean; check "even when only a tag has it" "$("$C" lineup | grep -c "kept for unpushed")" "1"
git -C "$at" tag -d mine >/dev/null; git -C "$at" config status.showUntrackedFiles no; touch "$at/new"; "$C" clean; check "and files that Git was told not to mention" "$("$C" lineup)" "kept for uncommitted"
settle "$T4" "$(cat /proc/sys/kernel/random/uuid)"; "$C" clean >/dev/null; check "files that belong to root don't get in the way" "$(ls -d "$at") [$(ls -A "$at")]" "$at []"
echo note >"$at/note"; say "$T4" "RUN: true" >/dev/null; check "what's put in an emptied folder stays" "$(cat "$at/note")" "note"
"$C" rm "$T4"; linked "$far/far.git
RUN: sudo mkdir -p owned/by; sudo touch owned/by/root; echo ok" "gone-$X"; "$C" rm "$T4"
db "update orchestration_v2_projection_threads set deleted_at=strftime('%Y-%m-%dT%H:%M:%fZ','now','-1 hour') where thread_id='$T4'"; settle "$T4" "$(cat /proc/sys/kernel/random/uuid)"; "$C" clean >/dev/null
check "not even when their container is gone" "[$(ls -d "$at" 2>/dev/null)] [$(state "$T4")] [$(ls "$B/clones" | grep "^${at##*/}")]" "[] [] []"
linked "$far/far.git hello" "link2-$X"; mkdir "$W/mine"; echo mine >"$W/mine/file"; mv "$at" "$W/moved"; ln -s "$W/mine" "$at"
settle "$T4" "$(cat /proc/sys/kernel/random/uuid)"; "$C" clean >/dev/null; check "nothing is left half-deleted" "[$(ls "$B/clones" | grep -E "trash|tried|part")]" "[]"
check "a link in place of a clone isn't followed" "$(cat "$W/mine/file") $(ls "$W/moved/.git/HEAD")" "mine $W/moved/.git/HEAD"; rm "$at"; "$C" rm "$T4" >/dev/null 2>&1
linked "$far/far.git
RUN: ls" "clean-$X"; settle "$T4" "server:auto-settle:$T4:z"; "$C" clean >/dev/null; check "settled by T3 Code with nothing to save, it goes" "$(git -C "$at" log 2>&1 | grep -c "not a git") [$(ls -A "$at")] [$(state "$T4")]" "1 [] []"
linked "$far/nothing.git hello" "missing-$X"; check "a repository that isn't there is explained" "$(jq -r .error "$W/linked")" "cathouse: couldn't get 127.0.0.1/8479/nothing: it doesn't exist"
"$C" rm "$T4" >/dev/null 2>&1; linked "RUN: ls -A; echo empty" "plain-$X"; check "a chat without a link stays empty" "$(jq -r .reply "$W/linked")" "RESULT: empty"
settle "$T4" "$(cat /proc/sys/kernel/random/uuid)"; "$C" clean >/dev/null; check "and its folder is never deleted" "$(ls -d "$at")" "$at"
"$C" rm "$T4"; rmdir "$at"; T4=; kill $www

# Your GitHub login and variables. In T3 Code they come from the login shell.
mac() { [ ! -e /etc/cathouse-mac ] || env "$@" sh -c 'env -0 | "$0" mac-env' "$C"; }   # there, the Mac's own command sends them
mkdir -p "$W/bring"; bring() { mac "$@"; env "$@" "$C" run "$W/bring" sh -c 'echo "[$E2E_TOKEN] [$E2E_PLACE] [$DISPLAY] [$GH_TOKEN]"; printf "protocol=https\nhost=github.com\n\n" | timeout 5 git credential fill 2>/dev/null | grep password' </dev/null 2>/dev/null | paste -sd' '; }
V=(E2E_TOKEN='a "b" $c' E2E_PLACE=/home/somewhere DISPLAY=:7 GH_TOKEN=gh-test)
check "sessions get your variables and GitHub login" "$(bring "${V[@]}")" '[a "b" $c] [] [] [gh-test] password=gh-test'
check "each can be turned off" "$(bring "${V[@]}" CATHOUSE_PASS_ENV=off) $(bring "${V[@]}" CATHOUSE_PASS_GITHUB=off)" '[] [] [] [gh-test] password=gh-test [a "b" $c] [] [] []'
check "a saved key isn't mixed with your own OpenAI address" "$(CATHOUSE_CODEX_URL=http://localhost:1/v1 CATHOUSE_CODEX_KEY=k OPENAI_BASE_URL=http://elsewhere "$C" run "$W/bring" sh -c 'echo "[$OPENAI_BASE_URL]"' </dev/null 2>/dev/null)" "[]"
check "nor with one you saved yourself" "$(printf 'OPENAI_API_KEY=saved\n' >"$W/env"; CATHOUSE_ENV=$W/env OPENAI_BASE_URL=http://elsewhere "$C" run "$W/bring" sh -c 'echo "[$OPENAI_BASE_URL] [$OPENAI_API_KEY]"' </dev/null 2>/dev/null)" "[] []"
[ -e /etc/cathouse-mac ] || check "a proxy keeps its exceptions" "$(HTTP_PROXY=http://proxy.invalid:1 NO_PROXY=localhost,127.0.0.1 "$C" run "$W/bring" sh -c 'echo "$HTTP_PROXY $NO_PROXY"' </dev/null 2>/dev/null)" "http://proxy.invalid:1 localhost,127.0.0.1"
check "a repository's own login comes first" "$(cd "$W/bring" && git init -q . && git config credential.https://github.com.helper '!echo password=own;:'; mac GH_TOKEN=gh-test; GH_TOKEN=gh-test "$C" run "$W/bring" sh -c 'printf "protocol=https\nhost=github.com\nusername=x\n\n" | git credential fill' </dev/null 2>/dev/null | grep password)" "password=own"
"$C" rm "$W/bring"
rc=$HOME/.bash_profile; cp "$rc" "$W/rc" 2>/dev/null || : >"$W/rc"; echo 'export E2E_TOKEN=from-shell' >>"$rc"; rm -f "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/cathouse/shell-env"; mac E2E_TOKEN=from-shell
new "vars$X" 'RUN: echo "[$E2E_TOKEN]"' >"$W/vars"; T4=$(jq -r .threadId "$W/vars"); check "and so do T3 Code's chats" "$(cat "$W/vars")" "[from-shell]"
cp "$W/rc" "$rc"; rm -f "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/cathouse/shell-env"; "$C" rm "$T4"; T4=

# The services, all at once.
units="cathouse cathouse-ui cathouse-ports cathouse-clean.timer"; [ -e /etc/cathouse-mac ] || units="$units cathouse-update.timer"; count=$(wc -w <<<"$units"); now() { systemctl --user "$1" $units | sort -u | paste -sd' '; }
"$C" services stop >/dev/null 2>&1; check "stops the services" "$(now is-active) $(now is-enabled)" "inactive enabled"
"$C" byappointment >/dev/null 2>&1; "$C" turnon >/dev/null 2>&1; check "starts them, even when they're disabled" "$(now is-active) $(now is-enabled)" "active disabled"
"$C" services enable >/dev/null 2>&1; check "enables them again" "$(now is-active) $(now is-enabled)" "active enabled"
check "and says how they're doing" "$("$C" services | grep -c "running  yes$")" "$count"
check "the other names do the same" "$("$C" turnoff 2>/dev/null | grep -c "stopped  yes$") $("$C" turnon | grep -c "running  yes$") $("$C" everynight | cmp - <("$C" mood) && echo same)" "$count $count same"
check "explains a wrong word" "$("$C" services restrat 2>&1; echo "exit=$?")" "exit=2"

# Updates, from a server that has made-up releases: this very version under new names, and one that's broken.
if [ ! -e /etc/cathouse-mac ]; then
A=${C%/bin/*}; source=$(cd "$(dirname "$0")/.." && pwd); mkdir "$W/rel"; cp "$A/version" "$A/channel" "$W/"; echo releases >"$A/channel"
release() { rm -rf "$W/make"; mkdir "$W/make"; cp -r "$source" "$W/make/cathouse"; rm -rf "$W/make/cathouse/.git"; (cd "$W/make/cathouse" && eval "${2:-:}"); tar -czf "$W/rel/$1.tar.gz" -C "$W/make" cathouse; echo "$1" >"$W/rel/latest"; }
cat >"$W/rel.py" <<'PY'
import http.server, os, sys
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        body = b""
        if self.path == "/releases/latest":
            self.send_response(302); self.send_header("Location", "/releases/tag/" + open(sys.argv[1] + "/latest").read().strip())
        else:
            file = sys.argv[1] + "/" + os.path.basename(self.path)
            if self.path.startswith("/archive/"): body = open(file, "rb").read()
            self.send_response(200)
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
http.server.ThreadingHTTPServer(("127.0.0.1", 8478), H).serve_forever()
PY
python3 "$W/rel.py" "$W/rel" & rel=$!; export CATHOUSE_RELEASES=http://127.0.0.1:8478; touchup() { "$A/bin/cathouse-update" "$@" 2>&1 | tail -1; }
echo "v$(cat "$A/version")" >"$W/rel/latest"; check "knows when it's up to date" "$(sleep 1; "$C" touchup 2>&1)" "is the newest version"
for _ in {1..60}; do curl -s -o /dev/null -m 2 "localhost:${CATHOUSE_T3_PORT:-3780}" && break; sleep .5; done   # T3 Code was only just started again
release v9.9.1 'echo "# marked" >>bin/cathouse-ports'; new "busy$X" 'RUN: sleep 25; echo woke' >"$W/busy" & sleep 9
touchup --auto; check "an update waits while a chat is working" "$("$C" version)" "$(cat "$W/version")"; wait $!; check "and doesn't interrupt it" "$(cat "$W/busy")" "woke"; "$C" rm "$(jq -r .threadId "$W/busy")"
envf=$HOME/.config/cathouse/env; cp "$envf" "$W/envf"; sed -i '/^CATHOUSE_AUTO_UPDATE=/d' "$envf"; echo CATHOUSE_AUTO_UPDATE=off >>"$envf"
touchup --auto; check "or when that's turned off" "$("$C" version)" "$(cat "$W/version")"; cp "$W/envf" "$envf"
"$C" byappointment >/dev/null; check "then it installs the new version" "$(touchup --auto) $("$C" version) $(tail -1 "$A/bin/cathouse-ports")" "updated to 9.9.1. 9.9.1 # marked"
check "everything runs, and what was disabled still is" "$(now is-active) $(now is-enabled)" "active disabled"; "$C" everynight >/dev/null
release v9.9.2 'echo "import nothing_like_it" >bin/cathouse-ports; echo "# broken" >>shell/git'
check "goes back when a version doesn't work" "$(touchup --auto) $("$C" version) $(tail -1 "$A/bin/cathouse-ports") $(grep -c broken "$A/shell/git")" "9.9.1 is back. To see more, run the installer yourself. 9.9.1 # marked 0"
check "with everything running again" "$(now is-active) $(now is-enabled)" "active enabled"; check "and says so" "$("$C" mood)" "The update to v9.9.2 didn't work, because not everything started again"
touchup --auto; check "it doesn't try that one again right away" "$(jq -r .tag "$A/update.json") $("$C" version)" "v9.9.2 9.9.1"
systemctl --user stop cathouse-ui; release v9.9.3; check "but takes the next one" "$(touchup --auto) $("$C" mood | grep -c "didn't work")" "updated to 9.9.3. 0"
check "without starting what was stopped" "$(systemctl --user is-active cathouse-ui cathouse | paste -sd' ')" "inactive active"; systemctl --user start cathouse-ui
release v9.9.4 'echo "syntax error" >>bin/cathouse-update'; check "goes back from a broken updater" "$(touchup --auto) $(tail -1 "$A/bin/cathouse-update" | grep -c syntax)" "because cathouse-update doesn't work in it. 9.9.3 is back. To see more, run the installer yourself. 0"
until_version() { for _ in {1..120}; do [ "$(cat "$A/version")" = "$1" ] && return; sleep .5; done; }
release v9.9.5 'sed -i "s/^on cathouse-ui.service/sleep 300; &/" setup.sh'; (exec setsid "$A/bin/cathouse-update" --auto) >/dev/null 2>&1 & until_version 9.9.5; sleep 1
pkill -KILL -f "[c]athouse-update --auto"; pkill -KILL -f "/[n]ew/cathouse/"; pkill -KILL -f "^sleep 300"; echo junk >"$A/bin/cathouse-ui"
systemctl --user start cathouse-update; check "picks up after being cut off" "$("$C" version) $(now is-active) $(ls -d "$A/previous" 2>/dev/null) $(head -c 2 "$A/bin/cathouse-ui")" "9.9.3 active  #!"
mkdir "$A/previous"; echo '{"step": "going back"}' >"$A/update.json"; (cd "$source" && CATHOUSE_YES=1 bash setup.sh) >/dev/null 2>&1; check "installing by hand settles an update that got stuck" "[$(ls "$A" | grep -E "previous|update.json")]" "[]"
echo 9.9.5 >"$A/version"; release v9.9.6 'sed -i "s/^on cathouse-ui.service/sleep 12; &/" setup.sh'; touchup --auto >"$W/up" & up=$!; until_version 9.9.6
new "during$X" 'RUN: sleep 45; echo woke' >"$W/during"; check "a chat that starts during an update isn't interrupted" "$(cat "$W/during")" "woke"; wait $up
check "and then it's finished" "$(cat "$W/up") $(now is-active)" "updated to 9.9.6. active"; "$C" rm "$(jq -r .threadId "$W/during")"
release v9.9.61 'sed -i "s/^    if command == \"working\":/&\n        return print(\"No chats\")/" bin/cathouse'; check "goes back when it can't see what's working" "$(touchup --auto)" "because it can't tell whether chats are working. 9.9.6 is back"
if [ -x "$A/bin/pi-real" ]; then release v9.9.62 'sed -i "s/^PI=.*/PI=/" setup.sh'
check "goes back when it loses an agent" "$(touchup --auto) $(jq .providerInstances.pi.enabled "$B/userdata/settings.json") $(ls "$A/bin" | grep -c pi-real)" "because it didn't find pi any more. 9.9.6 is back. To see more, run the installer yourself. true 1"; fi
release v9.9.63 'sed -i "s/^on cathouse-ui.service/sleep 8; &/" setup.sh'; touchup --auto >"$W/up" & up=$!; until_version 9.9.63; "$C" turnoff >/dev/null 2>&1; wait $up
check "what's turned off during an update stays off" "$(cat "$W/up") $(now is-active)" "updated to 9.9.63. inactive"; "$C" turnon >/dev/null; echo 9.9.6 >"$A/version"
release v9.9.7 'sed -i "s/^  get_source$/  later no/" install.sh'; touchup --auto >/dev/null; check "asks for you when it needs permission" "$("$C" mood | tail -1) $("$C" version)" "v9.9.7 needs your permission for something on this computer. To install it, run:  cathouse touchup 9.9.6"
release v9.9.8; echo own >"$A/channel"; touchup --auto; check "a version of your own is never replaced" "$("$C" version)" "9.9.6"
kill $rel; unset CATHOUSE_RELEASES; cp "$W/version" "$W/channel" "$A/"; rm -f "$A/update.json"; cp "$source/bin/cathouse-ports" "$A/bin/"; systemctl --user restart cathouse-ports
fi

# Closing a chat, or losing its wrapper, must also stop what it runs in the container.
n=$("$C" name "$p"); mkfifo "$W/in"
for sig in TERM KILL; do
  sleep 40 >"$W/in" & holder=$!
  (cd "$W/plain" && CATHOUSE_ALLOW_SHARED=1 T3CODE_THREAD_ID=$p exec "${C%/*}/claude" -p 'RUN: sleep 47' --dangerously-skip-permissions <"$W/in" >/dev/null 2>&1) & wrapper=$!
  ran=never-ran; for _ in {1..40}; do incus exec "$n" -- pgrep -f '[s]leep 47' </dev/null >/dev/null 2>&1 && { ran=ran; break; }; sleep .5; done
  kill -$sig $wrapper; sleep 3
  check "Claude stops with its wrapper ($sig)" "$ran [$(incus exec "$n" -- sh -c 'pgrep -fc "[s]leep 47|[c]laude -p"' </dev/null)]" "ran [0]"
  kill $holder
done
"$C" rm "$p"

# Fill all three places, then free one for each retry. Use the same chat throughout.
cleanup
T1= T2=full-a-$X T3=full-b-$X T4=full-c-$X
for t in "$T2" "$T3" "$T4"; do
  mkdir -p "$W/$t"; "$C" start "$t" "$W/$t" >/dev/null && "$C" overnight "$t"
done
full="cathouse: 3 sessions are already working. Wait for one to finish, or raise the limit with:  cathouse frontdesk"
for agent in claudeAgent codex pi opencode; do
  [ "$agent" = claudeAgent ] || [ -x "${C%/*}/$agent-real" ] || continue
  case $agent in
    claudeAgent) model=claude-sonnet-5-6 ;;
    codex) model=${CATHOUSE_TEST_MODEL:-gpt-6.3-astra} ;;
    *) model=cathouse-anthropic/claude-sonnet-5-6 ;;
  esac
  branch=full-$agent-$X
  timeout 60 t3 thread start --base-dir "$B" "$W/repo" hello --title "$branch" --worktree main --branch "$branch" \
    --provider "$agent" --model "$model" --wait --json </dev/null 2>/dev/null | head -1 >"$W/full"
  T1=$(jq -r .threadId "$W/full")
  check "$agent explains a failed first start" "$(jq -r .error "$W/full")" "$full"
  "$C" stop "$T4"
  check "$agent retries the same chat" "$(say "$T1" "CODEWORD-$agent$X")" "CODEWORD-$agent$X"
  "$C" stop "$T1"
  "$C" start "$T4" >/dev/null
  check "$agent explains a failed restart" "$(say "$T1" "where were we?")" "$full"
  "$C" stop "$T4"
  check "$agent retries with history" "$(say "$T1" "and now?")" "CODEWORD-$agent$X"
  "$C" rm "$T1"
  "$C" start "$T4" >/dev/null
done
[ $fail = 0 ] && echo "All passed" || echo "Some failed"; exit $fail
