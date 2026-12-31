#!/bin/bash
# Sets up cathouse: a disposable Incus container for each coding agent session.
# With T3 Code installed, it also adds a T3 Code server whose chats each run in their own container.
# install.sh runs this after preparing the system. Safe to run again. Needs incus (already initialised), git, jq,
# python3 and sqlite3, plus at least one agent.
set -euo pipefail
SRC=$(dirname "$(readlink -f "$0")")
export PATH="$HOME/.local/bin:$PATH:$HOME/.opencode/bin:$HOME/.pi/agent/bin"
T3_HOME=${CATHOUSE_T3_HOME:-$HOME/.t3-cathouse}
PORT=${CATHOUSE_T3_PORT:-3780}
IMAGE=${CATHOUSE_IMAGE:-images:ubuntu/26.04}
APP=$HOME/.local/share/cathouse
ENVFILE=$HOME/.config/cathouse/env
UNITS=$HOME/.config/systemd/user

[ "$(id -u)" != 0 ] || { echo "Run this as your normal user, not root." >&2; exit 1; }
T3=${CATHOUSE_T3:-$HOME/.local/bin/t3}   # set CATHOUSE_T3 to run a different version from your usual one
[ -x "$T3" ] || T3=
# Agents run inside Ubuntu containers, so they can't need libraries that only this computer has.
portable() { ! ldd "$1" 2>/dev/null | grep -vE '(linux-vdso|ld-linux.*|/lib(c|m|dl|rt|pthread|atomic|gcc_s|stdc\+\+))\.so|statically linked' >/dev/null; }
# Codex's complete download. Models run commands through a helper that some other ways of installing it leave out.
complete() { [ -x "${1%/*}/codex-code-mode-host" ] && [ -f "${1%/bin/codex}/codex-package.json" ]; }
fetch_codex() { # version, or "latest"
  local v=$1 a get; a=codex-package-$(uname -m)-unknown-linux-musl.tar.gz; get=$HOME/.cache/cathouse; mkdir -p "$get"
  [ "$v" != latest ] || { v=$(curl -fsSLI --retry 6 --retry-all-errors -o /dev/null -w '%{url_effective}' https://github.com/openai/codex/releases/latest); v=${v##*/rust-v}; }
  CODEX=$APP/codex/bin/codex
  [ -z "${CATHOUSE_UPDATING:-}" ] || [ ! -x "$CODEX" ] || return 0   # an update leaves agents alone, as it can't bring back an old one
  [ "$("$CODEX" --version 2>/dev/null </dev/null)" != "codex-cli $v" ] || ! complete "$CODEX" || return 0
  echo "cathouse: Downloading Codex $v, about 190 MB..."
  for _ in 1 2 3 4 5 6; do
    [ -t 2 ] && show=--progress-bar || show=-sS
    if curl -fL $show -C - --connect-timeout 20 --speed-limit 2000 --speed-time 20 "https://github.com/openai/codex/releases/download/rust-v$v/$a" -o "$get/$v-$a"; then
      rm -rf "$APP/codex.new"; mkdir -p "$APP/codex.new"
      tar -xzf "$get/$v-$a" -C "$APP/codex.new" && rm -rf "$APP/codex" && mv "$APP/codex.new" "$APP/codex" && rm -f "$get/$v-$a" && return
      rm -f "$get/$v-$a"
    elif [ $? = 33 ]; then rm -f "$get/$v-$a"   # a proxy that can't continue a download
    fi
    sleep 3
  done
  echo "Couldn't download Codex. Check your connection and run this again. It continues where it stopped." >&2; exit 1
}
CLAUDE=$(command -v claude || true)
PI=$(command -v pi || true)
OPENCODE=$(command -v opencode || true)
[ -n "$CLAUDE$PI$OPENCODE${CATHOUSE_CODEX:-}" ] || command -v codex >/dev/null || { echo "Install an agent first." >&2; exit 1; }
for c in incus git jq sqlite3 python3; do command -v "$c" >/dev/null || { echo "Missing: $c" >&2; exit 1; }; done
incus list </dev/null >/dev/null 2>&1 || { echo "Can't talk to Incus. Is it initialised, and are you in the incus-admin group?" >&2; exit 1; }

mkdir -p -m 700 "$T3_HOME"; chmod 700 "$T3_HOME"
had=" $(cd "$UNITS" 2>/dev/null && echo cathouse* || true) "
# Turns on a service. An update leaves one that was here already as it is, on or off, and never restarts T3 Code: the updater does, once no chat is working.
on() { # unit, and "again" to restart it, so that a new version takes effect
  if [ -n "${CATHOUSE_UPDATING:-}" ] && [[ $had == *" $1 "* ]]; then [ -z "${2:-}" ] || systemctl --user try-restart "$1"; return; fi
  systemctl --user enable -q "$1"; if [ -n "${2:-}" ]; then systemctl --user restart "$1"; else systemctl --user start "$1"; fi
}
if [ -z "${CATHOUSE_UPDATING:-}" ]; then   # never at the same moment as an update by itself
  mkdir -p "$APP"; exec 9>"$APP/install.lock"; flock -n 9 || { echo "cathouse: Waiting for an update that's being installed..."; flock 9; }
fi
mkdir -p "$APP" "$UNITS" "$(dirname "$ENVFILE")" "$T3_HOME/userdata" "$T3_HOME/claude"
cp -r "$SRC/bin" "$SRC/shell" "$SRC/ui" "$SRC/uninstall.sh" "$APP/"
# A version that somebody chose, or their own copy, is never replaced by an update.
version=$(cat "$SRC/VERSION") channel=releases
if [ -n "${CATHOUSE_UPDATING:-}" ]; then version=${CATHOUSE_REF#v}
elif [ -e "$SRC/.git" ] || [ -n "${CATHOUSE_REF:-}" ]; then channel=own; fi
echo "$version" >"$APP/version"; echo "$channel" >"$APP/channel"
mkdir -p "$HOME/.local/bin"; ln -sf "$APP/bin/cathouse" "$HOME/.local/bin/cathouse"
# Pi ships as a Node package. Its managed installer hoists dependencies into
# the release directory, while a global npm install keeps them in the package.
rm -f "$APP/bin/"{claude-real,pi-real,pi-node,pi-package,opencode-real}
if [ -n "$CLAUDE" ]; then
  if [ "$(head -c 4 "$(readlink -f "$CLAUDE")")" = $'\x7fELF' ]; then
    ln -s "$CLAUDE" "$APP/bin/claude-real"   # not where it points now, as updates change that
  else
    echo "Skipping Claude Code, because it isn't the native version. Install that with:  curl -fsSL https://claude.ai/install.sh | bash" >&2
    CLAUDE=
  fi
fi
if [ -n "$PI" ]; then
  entry=$(readlink -f "$PI")
  managed=${entry%/bin/pi}/install
  if [ -f "$managed/current-version" ]; then
    package=$managed/releases/$(cat "$managed/current-version")/node_modules
    entry=$(readlink -f "$package/.bin/pi")
  else
    package=${entry%/dist/*}
  fi
  if [ ! -f "$package/package.json" ] && [ ! -x "$package/.bin/pi" ]; then
    echo "Skipping Pi, because its files aren't where they should be. Install it again from pi.dev or npm." >&2; PI=
  elif ! portable "$(readlink -f "$(command -v node)")"; then
    echo "Skipping Pi, because this computer's Node can't run inside the containers. Use install.sh, which gets one that can." >&2; PI=
  fi
fi
if [ -n "$PI" ]; then
  ln -s "$package" "$APP/bin/pi-package"
  ln -s "$(readlink -f "$(command -v node)")" "$APP/bin/pi-node"
  ln -s "$entry" "$APP/bin/pi-real"
  mkdir -p -m 700 "$T3_HOME/pi"
fi
if [ -n "$OPENCODE" ] && ! "$OPENCODE" --version </dev/null | grep -E '(^| )v?2\.' >/dev/null; then
  echo "Skipping OpenCode. Install OpenCode 2 from opencode.ai." >&2
  OPENCODE=
fi
if [ -n "$OPENCODE" ]; then
  native=$(readlink -f "$OPENCODE")
  if [ "$(head -c 4 "$native")" != $'\x7fELF' ]; then
    for candidate in "${native%/bin/*}"/{node_modules/@opencode/,../}cli-linux-*/bin/opencode; do
      if [ -x "$candidate" ]; then native=$(readlink -f "$candidate"); break; fi
    done
  fi
  if [ "$(head -c 4 "$native")" = $'\x7fELF' ]; then
    ln -s "$native" "$APP/bin/opencode-real"
    mkdir -p -m 700 "$T3_HOME/opencode"
  else
    echo "Skipping OpenCode, because it isn't the native version. Install that from opencode.ai." >&2; OPENCODE=
  fi
fi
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
fi
if [ -n "${CATHOUSE_CODEX:-}" ]; then
  fetch_codex "$CATHOUSE_CODEX"; ln -sfn "$CODEX" "$HOME/.local/bin/codex"
elif command -v codex >/dev/null && { [ ! -x "$CODEX" ] || ! portable "$CODEX" || ! complete "$CODEX"; }; then
  v=$(codex --version </dev/null 2>/dev/null) || v=latest; fetch_codex "${v#codex-cli }"
fi
[ -n "$CLAUDE$PI$OPENCODE$CODEX" ] || { echo "None of the agents here can be used. The lines above say why." >&2; exit 1; }
if [ -n "$CODEX" ]; then
  mkdir -p "$T3_HOME/codex"
else
  rm -f "$APP/bin/codex-real"
fi
if [ ! -f "$ENVFILE" ]; then
  (umask 077; cat >"$ENVFILE" <<E
# How agents reach the model. Use a key you can revoke: every container can read it.
# The front desk (cathouse frontdesk) changes all of this for you. These are for your own router or proxy:
#ANTHROPIC_BASE_URL=http://localhost:8317
#ANTHROPIC_AUTH_TOKEN=
#CATHOUSE_CODEX_URL=http://localhost:8317/v1
#CATHOUSE_CODEX_KEY=
# Sessions get your GitHub login from gh, and the variables you have set. Every agent can read them.
CATHOUSE_PASS_GITHUB=on
CATHOUSE_PASS_ENV=on
# A screen with Chrome for each session, which only runs once it's used. After switching it, run the installer again.
CATHOUSE_DESKTOP=${CATHOUSE_DESKTOP:-on}
# Installs new versions by itself, when no chat is working.
CATHOUSE_AUTO_UPDATE=on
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

if [ -n "${CATHOUSE_DESKTOP:-}" ]; then sed -i '/^CATHOUSE_DESKTOP=/d' "$ENVFILE"; [ -z "$(tail -c 1 "$ENVFILE")" ] || echo >>"$ENVFILE"; echo "CATHOUSE_DESKTOP=$CATHOUSE_DESKTOP" >>"$ENVFILE"; fi

# Its snapshots are made last, so without one it's left over from an install that was interrupted. Sessions are copies, and don't need it.
[ "${CATHOUSE_FRESH_BASE:-0}" != 1 ] || incus delete -f cathouse-base </dev/null >/dev/null 2>&1 || true
if ! incus snapshot list cathouse-base -c n -f csv </dev/null 2>/dev/null | grep -x ready >/dev/null; then
  incus delete -f cathouse-base </dev/null >/dev/null 2>&1 || true
  echo "cathouse: Building the base container. This can take a few minutes."
  echo "  - downloading Ubuntu"
  for try in 1 2 3 4; do   # the image is a large download
    if [ -t 1 ]; then incus launch "$IMAGE" cathouse-base -c security.nesting=true -c boot.autostart=false </dev/null && break   # shows its progress
    else incus launch -q "$IMAGE" cathouse-base -c security.nesting=true -c boot.autostart=false </dev/null >/dev/null && break; fi
    incus delete -f cathouse-base </dev/null >/dev/null 2>&1 || true
    [ "$try" -lt 4 ] || { echo "Couldn't download the base container. Check your connection and run this again." >&2; exit 1; }
    sleep 5
  done
  trap 'echo "Base container failed; removing it." >&2; incus delete -f cathouse-base </dev/null' ERR
  echo "  - installing Git, Docker and other tools in it"
  for _ in $(seq 1 60); do incus exec cathouse-base -- getent hosts archive.ubuntu.com </dev/null >/dev/null 2>&1 && break; sleep 1; done
  incus exec cathouse-base --env U="$(id -un)" --env N="$(id -u)" --env H="$HOME" --env DEBIAN_FRONTEND=noninteractive -- bash -ec '
    old=$(id -nu "$N" 2>/dev/null || true); [ -z "$old" ] || userdel -r "$old" 2>/dev/null || true
    mkdir -p "$(dirname "$H")"; useradd -m -d "$H" -u "$N" -K UID_MIN=500 -s /bin/bash "$U"
    apt-get -o Acquire::Retries=5 update -qq
    apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends sudo git curl ca-certificates ripgrep python3 docker.io >/dev/null
    echo "$U ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/cathouse
    usermod -aG docker "$U"; apt-get clean
    echo force-unsafe-io >/etc/dpkg/dpkg.cfg.d/cathouse' </dev/null   # faster installs; a container can be replaced
  incus stop cathouse-base </dev/null
  incus snapshot create cathouse-base ready </dev/null
  trap - ERR
fi

# Also upgrade an existing Claude-only installation. Ubuntu's AppArmor
# profiles let bubblewrap create the namespaces for sandboxed Codex turns.
if [ -n "$CODEX" ]; then
  if ! incus snapshot list cathouse-base -c n -f csv </dev/null | grep -x codex >/dev/null; then
    echo "  - adding what Codex needs"
    incus stop -f cathouse-base </dev/null >/dev/null 2>&1 || true
    incus start cathouse-base </dev/null
    trap 'incus stop -f cathouse-base </dev/null' ERR
    incus exec cathouse-base --env DEBIAN_FRONTEND=noninteractive -- bash -ec '
      apt-get -o Acquire::Retries=5 update -qq
      apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends apparmor bubblewrap zsh >/dev/null
      apt-get clean' </dev/null
    incus stop cathouse-base </dev/null
    trap - ERR
    incus snapshot create cathouse-base codex </dev/null
  fi
  ln -sfn "$CODEX" "$APP/bin/codex-real"
fi

# What the base container got later, so that an upgrade brings it too. Its snapshots are replaced, and sessions are copies, so only new ones change.
if [ "$(incus config get cathouse-base user.cathouse.tools </dev/null)" != 2 ]; then
  echo "  - adding GitHub's gh, Git LFS, Docker Compose and more terminals"
  incus stop -f cathouse-base </dev/null >/dev/null 2>&1 || true
  incus start cathouse-base </dev/null
  trap 'incus stop -f cathouse-base </dev/null' ERR
  for _ in $(seq 1 60); do incus exec cathouse-base -- getent hosts archive.ubuntu.com </dev/null >/dev/null 2>&1 && break; sleep 1; done
  # /tmp would be in memory, which counts towards the limit and is gone after every stop.
  incus exec cathouse-base --env DEBIAN_FRONTEND=noninteractive -- bash -ec '
    apt-get -o Acquire::Retries=5 update -qq
    apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends gh git-lfs docker-compose-v2 docker-buildx python3-venv ncurses-term kitty-terminfo >/dev/null
    infocmp -x ghostty | sed "s/^ghostty|/xterm-&/" | tic -x -   # the name Ghostty uses
    git lfs install --system --skip-repo >/dev/null
    systemctl -q mask tmp.mount; apt-get clean' </dev/null
  incus stop cathouse-base </dev/null
  trap - ERR
  for s in $(incus snapshot list cathouse-base -c n -f csv </dev/null); do incus snapshot create --reuse cathouse-base "$s" </dev/null; done
  incus config set cathouse-base user.cathouse.tools=2 </dev/null
fi

# A screen for each session, with Chrome. It's only in the base container once, and only runs in a session that uses it. Everything else works without
# it, so if this fails, such as where Google can't be reached, the next run of the installer or update tries again.
change_base() (   # <script> <what the base has afterwards>
  set -e
  incus stop -f cathouse-base </dev/null >/dev/null 2>&1 || true
  incus start cathouse-base </dev/null
  incus exec cathouse-base --env DEBIAN_FRONTEND=noninteractive -- bash -ec "$1; sync" </dev/null
  incus stop --timeout 60 cathouse-base </dev/null 2>/dev/null || incus stop -f cathouse-base </dev/null   # a slow shutdown shouldn't throw all that away
  for s in $(incus snapshot list cathouse-base -c n -f csv </dev/null); do incus snapshot create --reuse cathouse-base "$s" </dev/null; done
  incus config set cathouse-base user.cathouse.desktop="$2" </dev/null
)
restore_base() {   # without what's half done
  incus stop -f cathouse-base </dev/null >/dev/null 2>&1 || true
  incus snapshot restore cathouse-base "$(incus snapshot list cathouse-base -c n -f csv </dev/null | tail -n 1)" </dev/null || true
  incus config set cathouse-base user.cathouse.tools=2 user.cathouse.desktop="$has_desktop" </dev/null || true   # the snapshot is from before these were set
}
screen_tools="tigervnc-standalone-server tigervnc-tools novnc websockify openbox xdotool maim x11-utils x11-xserver-utils xterm fonts-dejavu-core fonts-noto-color-emoji fonts-noto-core fonts-wqy-zenhei"
add_desktop='
  for _ in $(seq 1 60); do getent hosts dl.google.com >/dev/null 2>&1 && break; sleep 1; done
  get=$(mktemp -d); chmod 755 "$get"
  curl -fsSL --retry 5 --retry-all-errors --connect-timeout 20 --speed-limit 2000 --speed-time 30 "https://dl.google.com/linux/direct/google-chrome-stable_current_$(dpkg --print-architecture).deb" -o "$get/chrome.deb" & chrome=$!
  apt-get -o Acquire::Retries=5 update -qq
  apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends '$screen_tools' >/dev/null
  wait $chrome
  apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends "$get/chrome.deb" >/dev/null
  rm -r "$get"; apt-get clean'
remove_desktop='apt-get purge -y -qq --autoremove google-chrome-stable '$screen_tools' >/dev/null'
has_desktop=$(incus config get cathouse-base user.cathouse.desktop </dev/null)
if grep -qiE '^CATHOUSE_DESKTOP=(off|0|no|false)$' "$ENVFILE"; then
  if [ "$has_desktop" = 1 ]; then
    echo "  - taking the screen and Chrome out of new sessions, as you switched that off"
    set +e; change_base "$remove_desktop" ""; done=$?; set -e
    [ $done = 0 ] || { echo "cathouse: Couldn't take them out. They do no harm there. To try again, run the installer again." >&2; restore_base; }
  fi
elif [ "$has_desktop" != 1 ]; then
  pool=$(incus query /1.0/instances/cathouse-base </dev/null | jq -r .expanded_devices.root.pool)
  if [ "$(incus query "/1.0/storage-pools/$pool/resources" </dev/null | jq '.space.total - .space.used')" -lt 3221225472 ]; then
    echo "cathouse: Not adding a screen for sessions, because the storage for containers has less than 3 GB left. Remove sessions you don't need and run the installer again." >&2
  else
    echo "  - adding a screen that sessions can turn on, with Chrome. That downloads about 400 MB"
    set +e; change_base "$add_desktop" 1; added=$?; set -e   # inside an "if", it would go on after an error
    if [ $added != 0 ]; then
      echo "cathouse: Couldn't add a screen for sessions. Everything else works. To try again, run the installer again." >&2
      restore_base
    fi
  fi
fi

for place in HOME APP T3 T3_HOME; do declare "u$place=${!place//%/%%}"; done   # as systemd wants them
if [ -n "$T3" ]; then
S=$T3_HOME/userdata/settings.json; [ -f "$S" ] || echo '{}' >"$S"
# T3 Code runs our wrappers instead of the agents. All at once or not at all: with half of it, chats would run outside containers.
have() { [ -x "$APP/bin/$1-real" ] && echo true || echo false; }
jq --arg bin "$APP/bin" --arg home "$T3_HOME/codex" --argjson claude "$(have claude)" --argjson codex "$(have codex)" --argjson pi "$(have pi)" --argjson opencode "$(have opencode)" '
  def file: if . == "claudeAgent" then "claude" else . end;
  def provider(name; on; more): .providerInstances[name] = ((.providerInstances[name] // {}) * {driver: name, enabled: on, config: ({binaryPath: ($bin + "/" + (name | file))} + more)});
  .defaultThreadEnvMode //= "worktree"
  | provider("claudeAgent"; $claude; {}) | provider("codex"; $codex; {homePath: $home})
  | provider("pi"; $pi; {}) | provider("opencode"; $opencode; {serverUrl: ""})' "$S" >"$S.new" && [ -s "$S.new" ] && mv "$S.new" "$S" || {
  rm -f "$S.new"; echo "Couldn't update T3 Code's settings in $S. Is that file damaged? Move it away and run this again." >&2; exit 1; }

cat >"$UNITS/cathouse.service" <<E
[Unit]
Description=T3 Code server with one container per chat
[Service]
Environment="PATH=$uHOME/.local/bin:/usr/local/bin:/usr/bin:/bin" "SHELL=$uAPP/shell/bash"
Environment="CATHOUSE_T3_HOME=$uT3_HOME" CATHOUSE_T3_PORT=$PORT "CLAUDE_CONFIG_DIR=$uT3_HOME/claude"
Environment="PI_CODING_AGENT_DIR=$uT3_HOME/pi"
EnvironmentFile=${ENVFILE//%/%%}
WorkingDirectory=$uHOME
ExecStartPre=-"$uAPP/bin/agent" wait
ExecStart="$uT3" serve --base-dir "$uT3_HOME" --host ${CATHOUSE_BIND:-127.0.0.1} --port $PORT --no-browser
Restart=on-failure
[Install]
WantedBy=default.target
E
fi
cat >"$UNITS/cathouse-ports.service" <<E
[Unit]
Description=Make dev servers in sessions reachable from this computer
[Service]
Environment=CATHOUSE_T3_PORT=$PORT CATHOUSE_BIND=${CATHOUSE_BIND:-127.0.0.1} CATHOUSE_PORTS=${CATHOUSE_PORTS:-}
ExecStart="$uAPP/bin/cathouse-ports"
Restart=on-failure
[Install]
WantedBy=default.target
E
cat >"$UNITS/cathouse-clean.service" <<E
[Unit]
Description=Stop idle containers, and remove those of archived or deleted chats
[Service]
Type=oneshot
Environment="CATHOUSE_T3_HOME=$uT3_HOME" CATHOUSE_T3_PORT=$PORT "CLAUDE_CONFIG_DIR=$uT3_HOME/claude"
EnvironmentFile=${ENVFILE//%/%%}
ExecStart="$uAPP/bin/cathouse" clean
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
Environment="PATH=$uHOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
Environment="CATHOUSE_T3_HOME=$uT3_HOME" CATHOUSE_T3_PORT=$PORT "CATHOUSE_T3=$uT3"
Environment=CATHOUSE_UI_PORT=${CATHOUSE_UI_PORT:-3781} CATHOUSE_BIND=${CATHOUSE_BIND:-127.0.0.1}
ExecStart="$uAPP/bin/cathouse-ui"
Restart=on-failure
UMask=0077
[Install]
WantedBy=default.target
E
if [ -z "${CATHOUSE_ON_MAC:-}" ]; then   # there, the Mac itself has to do it
uPATH=${PATH//%/%%}   # finds the agents where they are now
cat >"$UNITS/cathouse-update.service" <<E
[Unit]
Description=Update cathouse when no chat is working
[Service]
Type=oneshot
TimeoutStartSec=infinity
Environment="PATH=$uPATH" "CATHOUSE_T3=${uT3:-$uHOME/.local/bin/t3}" "CATHOUSE_T3_HOME=$uT3_HOME" CATHOUSE_T3_PORT=$PORT
Environment=CATHOUSE_UI_PORT=${CATHOUSE_UI_PORT:-3781} CATHOUSE_BIND=${CATHOUSE_BIND:-127.0.0.1} CATHOUSE_PORTS=${CATHOUSE_PORTS:-}
ExecStart=/bin/sh -c 'cd "\$\$0" && if [ -x previous/bin/cathouse-update ]; then exec previous/bin/cathouse-update --auto; else exec bin/cathouse-update --auto; fi' "$uAPP"
E
cat >"$UNITS/cathouse-update.timer" <<E
[Timer]
OnBootSec=15min
OnUnitActiveSec=2h
RandomizedDelaySec=20min
[Install]
WantedBy=timers.target
E
fi
systemctl --user daemon-reload
[ -n "${CATHOUSE_ON_MAC:-}" ] || on cathouse-update.timer
on cathouse-ui.service again
on cathouse-clean.timer
on cathouse-ports.service again
[ -z "$T3" ] || on cathouse.service
[ -n "${CATHOUSE_UPDATING:-}" ] || rm -rf "$APP/previous" "$APP/update.json"   # what became of an earlier update doesn't matter any more
