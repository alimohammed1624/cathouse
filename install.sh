#!/bin/bash
# Sets up a second T3 Code server whose chats each run in their own Incus container.
# Run as your normal user. Safe to run again. Needs incus (already initialised), t3, claude, git, jq and sqlite3.
set -euo pipefail
SRC=$(dirname "$(readlink -f "$0")")
export PATH="$HOME/.local/bin:$PATH"
T3_HOME=${CHATBOX_T3_HOME:-$HOME/.t3-chatbox}
PORT=${CHATBOX_T3_PORT:-3780}
IMAGE=${CHATBOX_IMAGE:-images:ubuntu/26.04}
APP=$HOME/.local/share/t3-chatbox
ENVFILE=$HOME/.config/t3-chatbox/env
UNITS=$HOME/.config/systemd/user

[ "$(id -u)" != 0 ] || { echo "Run this as your normal user, not root." >&2; exit 1; }
for c in incus t3 claude git jq sqlite3; do command -v "$c" >/dev/null || { echo "Missing: $c" >&2; exit 1; }; done
incus list </dev/null >/dev/null 2>&1 || { echo "Can't talk to Incus. Is it initialised, and are you in the incus-admin group?" >&2; exit 1; }

mkdir -p "$APP" "$UNITS" "$(dirname "$ENVFILE")" "$T3_HOME/userdata" "$T3_HOME/claude"
cp -r "$SRC/bin" "$SRC/shell" "$APP/"
if [ ! -f "$ENVFILE" ]; then
  (umask 077; cat >"$ENVFILE" <<E
# How agents reach the model. Use a key you can revoke: every chat container can read it.
#ANTHROPIC_BASE_URL=http://10.0.0.1:8317
#ANTHROPIC_AUTH_TOKEN=
# Limits for each container.
CHATBOX_CPU=2
CHATBOX_MEM=2GiB
CHATBOX_DISK=10GiB
# Containers running at once. At the limit, the longest-idle one is stopped to make room.
CHATBOX_MAX_RUNNING=3
# Seconds without activity before a container is stopped.
CHATBOX_IDLE=1800
E
)
fi

if ! incus info t3chat-base </dev/null >/dev/null 2>&1; then
  echo "Building the base container..."
  incus launch "$IMAGE" t3chat-base -c security.nesting=true -c boot.autostart=false </dev/null >/dev/null
  trap 'echo "Base container failed; removing it." >&2; incus delete -f t3chat-base </dev/null' ERR
  for _ in $(seq 1 60); do incus exec t3chat-base -- getent hosts archive.ubuntu.com </dev/null >/dev/null 2>&1 && break; sleep 1; done
  incus exec t3chat-base --env U="$(id -un)" --env N="$(id -u)" --env H="$HOME" --env DEBIAN_FRONTEND=noninteractive -- bash -ec '
    old=$(id -nu "$N" 2>/dev/null || true); [ -z "$old" ] || userdel -r "$old" 2>/dev/null || true
    mkdir -p "$(dirname "$H")"; useradd -m -d "$H" -u "$N" -s /bin/bash "$U"
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends sudo git curl ca-certificates ripgrep python3 docker.io >/dev/null
    echo "$U ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/chatbox
    usermod -aG docker "$U"; apt-get clean' </dev/null
  incus stop t3chat-base </dev/null
  incus snapshot create t3chat-base ready </dev/null
  trap - ERR
fi

S=$T3_HOME/userdata/settings.json; [ -f "$S" ] || echo '{}' >"$S"
jq --arg b "$APP/bin/claude" '.defaultThreadEnvMode //= "worktree" | .providerInstances.claudeAgent = ((.providerInstances.claudeAgent // {}) * {driver:"claudeAgent", enabled:true, config:{binaryPath:$b}})' "$S" >"$S.new" && mv "$S.new" "$S"

cat >"$UNITS/t3-chatbox.service" <<E
[Unit]
Description=T3 Code server with one container per chat
[Service]
Environment=PATH=$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin SHELL=$APP/shell/bash
Environment=CHATBOX_T3_HOME=$T3_HOME CHATBOX_T3_PORT=$PORT CLAUDE_CONFIG_DIR=$T3_HOME/claude
EnvironmentFile=$ENVFILE
WorkingDirectory=$HOME
ExecStart=$HOME/.local/bin/t3 serve --base-dir $T3_HOME --host 127.0.0.1 --port $PORT --no-browser
Restart=on-failure
[Install]
WantedBy=default.target
E
cat >"$UNITS/t3-chatbox-sweep.service" <<E
[Unit]
Description=Remove archived chats' containers and stop idle ones
[Service]
Type=oneshot
Environment=CHATBOX_T3_HOME=$T3_HOME CHATBOX_T3_PORT=$PORT CLAUDE_CONFIG_DIR=$T3_HOME/claude
EnvironmentFile=$ENVFILE
ExecStart=$APP/bin/chatbox sweep
E
cat >"$UNITS/t3-chatbox-sweep.timer" <<E
[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
[Install]
WantedBy=timers.target
E
systemctl --user daemon-reload
systemctl --user enable -q --now t3-chatbox-sweep.timer t3-chatbox.service
echo "Done. Model settings: $ENVFILE (then: systemctl --user restart t3-chatbox)"
echo "Add a project:  t3 project add --base-dir $T3_HOME <path>"
echo "Pair T3 Code:   t3 pair --base-dir $T3_HOME"
