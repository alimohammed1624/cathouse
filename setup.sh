#!/bin/bash
# Sets up cathouse: a disposable Incus container for each coding agent session.
# With T3 Code installed, it also adds a T3 Code server whose chats each run in their own container.
# install.sh runs this after preparing the system. Safe to run again. Needs incus (already initialised), git, jq,
# python3 and sqlite3, plus claude or codex.
set -euo pipefail
SRC=$(dirname "$(readlink -f "$0")")
export PATH="$HOME/.local/bin:$PATH"
T3_HOME=${CATHOUSE_T3_HOME:-$HOME/.t3-cathouse}
PORT=${CATHOUSE_T3_PORT:-3780}
IMAGE=${CATHOUSE_IMAGE:-images:ubuntu/26.04}
APP=$HOME/.local/share/cathouse
ENVFILE=$HOME/.config/cathouse/env
UNITS=$HOME/.config/systemd/user

[ "$(id -u)" != 0 ] || { echo "Run this as your normal user, not root." >&2; exit 1; }
T3=${CATHOUSE_T3:-$HOME/.local/bin/t3}   # set CATHOUSE_T3 to run a different version from your usual one
[ -x "$T3" ] || T3=
command -v claude >/dev/null || command -v codex >/dev/null || { echo "Install Claude Code or Codex first." >&2; exit 1; }
for c in incus git jq sqlite3 python3; do command -v "$c" >/dev/null || { echo "Missing: $c" >&2; exit 1; }; done
incus list </dev/null >/dev/null 2>&1 || { echo "Can't talk to Incus. Is it initialised, and are you in the incus-admin group?" >&2; exit 1; }

mkdir -p "$APP" "$UNITS" "$(dirname "$ENVFILE")" "$T3_HOME/userdata" "$T3_HOME/claude"
cp -r "$SRC/bin" "$SRC/shell" "$SRC/ui" "$APP/"
mkdir -p "$HOME/.local/bin"; ln -sf "$APP/bin/cathouse" "$HOME/.local/bin/cathouse"
CODEX=$(command -v codex || true)
if [ -n "$CODEX" ]; then
  CODEX=$(readlink -f "$CODEX")
  if [ "$(head -c 4 "$CODEX")" != $'\x7fELF' ]; then
    # npm installs a JS launcher alongside the platform-specific native package.
    package=$(dirname "$(dirname "$CODEX")")
    CODEX=
    for root in "$package" "$package"/node_modules/@openai/codex-linux-* "$package"/../codex-linux-*; do
      native=$root/vendor/$(uname -m)-unknown-linux-musl/bin/codex
      if [ -x "$native" ]; then CODEX=$(readlink -f "$native"); break; fi
    done
  fi
  [ -n "$CODEX" ] && [ -x "$CODEX" ] || { echo "Cannot find the native Codex executable." >&2; exit 1; }
  mkdir -p "$T3_HOME/codex"
else
  rm -f "$APP/bin/codex-real"
fi
if [ ! -f "$ENVFILE" ]; then
  (umask 077; cat >"$ENVFILE" <<E
# How agents reach the model. Use a key you can revoke: every container can read it.
#ANTHROPIC_BASE_URL=http://10.0.0.1:8317
#ANTHROPIC_AUTH_TOKEN=
# Codex through CLIProxyAPI (use the address reachable from containers).
#CATHOUSE_CODEX_URL=http://10.0.0.1:8317/v1
#CATHOUSE_CODEX_KEY=
# Limits for each container.
CATHOUSE_CPU=2
CATHOUSE_MEM=2GiB
CATHOUSE_DISK=10GiB
# Containers running at once. At the limit, the longest-idle one is stopped to make room.
CATHOUSE_MAX_RUNNING=3
# Seconds without activity before a container is stopped.
CATHOUSE_IDLE=1800
E
)
fi

if ! incus info cathouse-base </dev/null >/dev/null 2>&1; then
  echo "cathouse: Building the base container. This can take a few minutes..."
  incus launch -q "$IMAGE" cathouse-base -c security.nesting=true -c boot.autostart=false </dev/null >/dev/null
  trap 'echo "Base container failed; removing it." >&2; incus delete -f cathouse-base </dev/null' ERR
  for _ in $(seq 1 60); do incus exec cathouse-base -- getent hosts archive.ubuntu.com </dev/null >/dev/null 2>&1 && break; sleep 1; done
  incus exec cathouse-base --env U="$(id -un)" --env N="$(id -u)" --env H="$HOME" --env DEBIAN_FRONTEND=noninteractive -- bash -ec '
    old=$(id -nu "$N" 2>/dev/null || true); [ -z "$old" ] || userdel -r "$old" 2>/dev/null || true
    mkdir -p "$(dirname "$H")"; useradd -m -d "$H" -u "$N" -K UID_MIN=500 -s /bin/bash "$U"
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends sudo git curl ca-certificates ripgrep python3 docker.io >/dev/null
    echo "$U ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/cathouse
    usermod -aG docker "$U"; apt-get clean' </dev/null
  incus stop cathouse-base </dev/null
  incus snapshot create cathouse-base ready </dev/null
  trap - ERR
fi

# Also upgrade an existing Claude-only installation. Ubuntu's AppArmor
# profiles let bubblewrap create the namespaces for sandboxed Codex turns.
if [ -n "$CODEX" ]; then
  if ! incus snapshot list cathouse-base -c n -f csv </dev/null | grep -qx codex; then
    incus start cathouse-base </dev/null
    trap 'incus stop -f cathouse-base </dev/null' ERR
    incus exec cathouse-base --env DEBIAN_FRONTEND=noninteractive -- bash -ec '
      apt-get -o Acquire::Retries=5 update -qq
      apt-get install -y -qq --no-install-recommends apparmor bubblewrap zsh >/dev/null
      apt-get clean' </dev/null
    incus stop cathouse-base </dev/null
    trap - ERR
    incus snapshot create cathouse-base codex </dev/null
  fi
  ln -sfn "$CODEX" "$APP/bin/codex-real"
fi

if [ -n "$T3" ]; then
S=$T3_HOME/userdata/settings.json; [ -f "$S" ] || echo '{}' >"$S"
jq --arg b "$APP/bin/claude" '.defaultThreadEnvMode //= "worktree" | .providerInstances.claudeAgent = ((.providerInstances.claudeAgent // {}) * {driver:"claudeAgent", enabled:true, config:{binaryPath:$b}})' "$S" >"$S.new" && mv "$S.new" "$S"

jq --arg b "$APP/bin/codex" --arg home "$T3_HOME/codex" --arg real "$CODEX" '
  .providerInstances.codex = ((.providerInstances.codex // {}) *
    {driver:"codex", enabled:($real != ""), config:{binaryPath:$b, homePath:$home}})' "$S" >"$S.new" && mv "$S.new" "$S"

cat >"$UNITS/cathouse.service" <<E
[Unit]
Description=T3 Code server with one container per chat
[Service]
Environment=PATH=$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin SHELL=$APP/shell/bash
Environment=CATHOUSE_T3_HOME=$T3_HOME CATHOUSE_T3_PORT=$PORT CLAUDE_CONFIG_DIR=$T3_HOME/claude
EnvironmentFile=$ENVFILE
WorkingDirectory=$HOME
ExecStart=$T3 serve --base-dir $T3_HOME --host ${CATHOUSE_BIND:-127.0.0.1} --port $PORT --no-browser
Restart=on-failure
[Install]
WantedBy=default.target
E
cat >"$UNITS/cathouse-ports.service" <<E
[Unit]
Description=Show dev servers from chats' containers in T3 Code
[Service]
Environment=CATHOUSE_T3_PORT=$PORT CATHOUSE_BIND=${CATHOUSE_BIND:-127.0.0.1} CATHOUSE_PORTS=${CATHOUSE_PORTS:-}
ExecStart=$APP/bin/cathouse-ports
Restart=on-failure
[Install]
WantedBy=default.target
E
fi
cat >"$UNITS/cathouse-clean.service" <<E
[Unit]
Description=Stop idle containers, and remove those of archived or deleted chats
[Service]
Type=oneshot
Environment=CATHOUSE_T3_HOME=$T3_HOME CATHOUSE_T3_PORT=$PORT CLAUDE_CONFIG_DIR=$T3_HOME/claude
EnvironmentFile=$ENVFILE
ExecStart=$APP/bin/cathouse clean
E
cat >"$UNITS/cathouse-clean.timer" <<E
[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
[Install]
WantedBy=timers.target
E
cat >"$UNITS/cathouse-ui.service" <<E
[Unit]
Description=cathouse front desk
[Service]
Environment=PATH=$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin
Environment=CATHOUSE_T3_HOME=$T3_HOME CATHOUSE_T3_PORT=$PORT CATHOUSE_T3=$T3
Environment=CATHOUSE_UI_PORT=${CATHOUSE_UI_PORT:-3781} CATHOUSE_BIND=${CATHOUSE_BIND:-127.0.0.1}
ExecStart=$APP/bin/cathouse-ui
Restart=on-failure
UMask=0077
[Install]
WantedBy=default.target
E
systemctl --user daemon-reload
systemctl --user enable -q cathouse-ui.service
systemctl --user restart cathouse-ui.service
systemctl --user enable -q --now cathouse-clean.timer
[ -z "$T3" ] || systemctl --user enable -q --now cathouse.service cathouse-ports.service
