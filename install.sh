#!/bin/sh
# Installs cathouse: every coding agent session gets its own Incus container.
# If T3 Code is installed, its chats each get one automatically.
#
#   curl -fsSL https://raw.githubusercontent.com/alimohammed1624/cathouse/main/install.sh | sh
#
# Environment:
#   CATHOUSE_YES=1        don't ask before making system changes
#   CATHOUSE_POOL=15GiB   the most disk that containers can use together (only when Incus isn't set up yet)
#   CATHOUSE_T3=PATH      the T3 Code command to run (default: ~/.local/bin/t3)
#   CATHOUSE_REF=main     branch, tag or commit to install
#   CATHOUSE_FRESH_BASE=1 rebuild the base container, so new sessions start with up-to-date packages
#
# Running it again upgrades an existing install.
set -eu

REPO=alimohammed1624/cathouse
MAC_PORTS=3800-3849   # dev servers in sessions appear on these
MIN_T3=0.1.17   # older versions don't tell terminals which chat they belong to

say() { printf '%s\n' "cathouse: $*"; }
die() { printf '%s\n' "cathouse: error: $*" >&2; exit 1; }
later() { printf '%s\n' "cathouse: $*" >&2; exit 3; }   # nothing was changed, and an update by itself can't go on
have() { command -v "$1" >/dev/null 2>&1; }
has_pool() { incus query /1.0/storage-pools </dev/null 2>/dev/null | grep -q /storage-pools/; }   # some versions print help, and succeed, when Incus is stopped
lost_network() { # prints the bridge that containers use, if Incus has it but Linux doesn't. Only a restart of Incus brings that back.
  net=$(incus profile device get default eth0 network </dev/null 2>/dev/null) && [ -n "$net" ] && [ ! -e "/sys/class/net/$net" ] || return 0
  ! incus query "/1.0/networks/$net" </dev/null 2>/dev/null | grep -q '"type": *"bridge"' || echo "$net"
}
has_tty() { (: </dev/tty) 2>/dev/null; }
ask() { printf '%s' "$1" >/dev/tty; IFS= read -r REPLY </dev/tty || REPLY=; }
dots() { while [ -t 1 ] && sleep 3 && kill -0 $$ 2>/dev/null; do printf .; done; }   # something to look at while it works
secret() { # reads in a subshell, as the trap would otherwise wait for Enter
  trap 'stty echo </dev/tty; echo >/dev/tty; exit 130' INT
  stty -echo </dev/tty; REPLY=$(trap - INT; ask "$1"; printf %s "$REPLY"); stty echo </dev/tty; echo >/dev/tty
  trap - INT
}
save() { [ -z "$2" ] || { [ -z "$(tail -c 1 "$env" 2>/dev/null)" ] || echo >>"$env"; printf '%s=%s\n' "$1" "$2" >>"$env"; }; }
gateway() { # may already have one, from the question before
  [ -z "${url:-}" ] && ask "Address, such as http://localhost:8317: " || ask "Address (Enter for $url as well): "
  until case $REPLY in ""|http://?*|https://?*) ;; *) false ;; esac; do ask "It has to start with http:// or https://. Address: "; done
  [ -n "$REPLY" ] || return 0
  url=${REPLY%/}; url=${url%/v1}; secret "Key (Enter if it needs none): "; key=${REPLY:-none}
}

# The agent's own command signs in, in a container that's removed afterwards. It gets an empty folder, as that gets shared.
sign_in() { # agent arguments...
  room=$HOME/.local/share/cathouse/login/$1; mkdir -p "$room"
  CATHOUSE_EXTRA=1 "$HOME/.local/bin/cathouse" run "$room" "$@" </dev/tty || say "That sign-in didn't finish. Try again with:  cathouse frontdesk"
  "$HOME/.local/bin/cathouse" rm "$room" >/dev/null 2>&1 || true
}

# Runs as root. Only does what's missing.
prepare_system='
set -eu
user=$1 pool=$2 packages=$3 lost=$4
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1
if [ -n "$packages" ]; then
  log=$(mktemp)
  if command -v pacman >/dev/null; then
    # Never refreshes the package list alone: on Arch, that leads to a half-updated system.
    n=0
    until pacman -S --noconfirm --needed $packages </dev/null >"$log" 2>&1; do   # keeps what it already downloaded
      n=$((n + 1)); [ $n -lt 4 ] || break; sleep 3
    done
    [ $n -lt 4 ] || {
      tail -n 20 "$log" >&2; echo "cathouse: if packages could not be found or downloaded, update first with  sudo pacman -Syu" >&2; exit 1; }
  else
    { apt-get -o Acquire::Retries=5 update -qq && apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends $packages; } </dev/null >"$log" 2>&1 || { tail -n 20 "$log" >&2; exit 1; }
  fi
fi
# Containers need a range of user IDs. Ubuntu sets one aside when it installs Incus, and Arch leaves it to you.
for f in /etc/subuid /etc/subgid; do
  grep -qs "^root:" "$f" || { echo "root:1000000:1000000000" >>"$f"; systemctl stop incus.service incus.socket 2>/dev/null || true; }
done
systemctl enable -q --now incus.socket   # Arch leaves it off, so nothing would work after a restart
systemctl start incus.service
if [ -n "$lost" ]; then
  systemctl restart incus.service
  [ -e "/sys/class/net/$lost" ] || { echo "cathouse: Incus could not bring back its network $lost. See:  journalctl -u incus" >&2; exit 1; }
fi
if ! incus query /1.0/storage-pools </dev/null 2>/dev/null | grep -q /storage-pools/; then
  incus admin init --preseed <<P
storage_pools:
- name: cathouse
  driver: btrfs
  config: {size: $pool}
networks:
- name: incusbr0
  type: bridge
  config: {ipv4.address: auto, ipv6.address: none}
profiles:
- name: default
  devices:
    root: {path: /, pool: cathouse, type: disk}
    eth0: {name: eth0, network: incusbr0, type: nic}
P
fi
usermod -aG incus-admin "$user"
# Every container needs about 15 of these, and Linux allows 128 by default.
for limit in fs.inotify.max_user_instances:8192 kernel.keys.maxkeys:5000 kernel.keys.maxbytes:2000000; do   # never lowers one
  have=$(sysctl -n "${limit%%:*}"); [ "$have" -gt "${limit#*:}" ] || have=${limit#*:}
  echo "${limit%%:*}=$have"
done >/etc/sysctl.d/60-cathouse.conf
sysctl -q -p /etc/sysctl.d/60-cathouse.conf
# Services that are already running only notice a new group after a restart, so allow this user directly, each time Incus starts.
for unit in socket service; do
  mkdir -p "/etc/systemd/system/incus.$unit.d"
  part=Service; [ $unit = service ] || part=Socket
  printf "[%s]\nExecStartPost=-$(command -v setfacl) -m u:%s:rw /var/lib/incus/unix.socket\n" $part "$user" >"/etc/systemd/system/incus.$unit.d/cathouse.conf"
done
systemctl daemon-reload
setfacl -m "u:$user:rw" /var/lib/incus/unix.socket
loginctl enable-linger "$user"
if command -v docker >/dev/null 2>&1; then           # Docker blocks other bridges by default
  cat >/etc/systemd/system/cathouse-network.service <<S
[Unit]
Description=Let Incus containers reach the network alongside Docker
After=docker.service incus.service
PartOf=docker.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -ec "iptables -N DOCKER-USER 2>/dev/null || true; iptables -C DOCKER-USER -i incusbr0 -j ACCEPT 2>/dev/null || iptables -I DOCKER-USER -i incusbr0 -j ACCEPT; iptables -C DOCKER-USER -o incusbr0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -I DOCKER-USER -o incusbr0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
[Install]
WantedBy=multi-user.target docker.service
S
  systemctl daemon-reload
  systemctl enable -q --now cathouse-network.service
fi
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "^Status: active"; then
  ufw allow in on incusbr0 to any port 67 proto udp >/dev/null
  ufw allow in on incusbr0 to any port 53 >/dev/null
  ufw route allow in on incusbr0 >/dev/null
fi
'

# Finds the files next to this script in a checkout, or downloads them. Sets $src.
get_source() {
  src=$(cd "$(dirname "$0")" && pwd)
  if [ ! -f "$src/setup.sh" ] || [ ! -f "$src/bin/cathouse" ]; then
    tmp=$(mktemp -d); trap 'rm -rf "${tmp:?}"' EXIT
    curl -fsSL --retry 6 --retry-delay 2 --retry-all-errors --speed-limit 2000 --speed-time 20 "https://codeload.github.com/$REPO/tar.gz/${CATHOUSE_REF:-main}" -o "$tmp/cathouse.tar.gz" ||
      die "couldn't download cathouse. Check your connection and run this again."
    mkdir "$tmp/src"; tar -xzf "$tmp/cathouse.tar.gz" -C "$tmp/src" --strip-components=1; src=$tmp/src
  fi
}

# On a Mac, everything runs in one Docker container called cathouse, and this script runs again inside it.
mac() {
  PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.local/bin:$HOME/.opencode/bin:$HOME/.pi/agent/bin"; export PATH
  export DOCKER_CLI_HINTS=false BUILDX_NO_DEFAULT_ATTESTATIONS=1   # or an unchanged image would look new every time
  user=$(id -un)
  have docker || die "Docker isn't installed. Get Docker Desktop from https://docs.docker.com/desktop/setup/install/mac-install/"
  docker info >/dev/null 2>&1 || die "Docker isn't running. Start it, then run this again."
  if ! docker inspect cathouse >/dev/null 2>&1; then
    say "cathouse will set up one Docker container on this Mac:"
    echo "  - it's called cathouse, and starts whenever Docker does"
    echo "  - it's privileged, and can read and change files in $HOME; each session only gets its own folder"
    echo "  - sessions can use up to ${CATHOUSE_POOL:-15GiB} of disk"
    echo "  - it uses ports 3780, 3781 and $MAC_PORTS on this Mac only"
    if [ "${CATHOUSE_YES:-0}" != 1 ]; then
      has_tty || die "no terminal to ask on. Set CATHOUSE_YES=1 to go ahead."
      ask "Go ahead? [y/N] "
      case $REPLY in y|Y|yes|Yes) ;; *) die "nothing was changed." ;; esac
    fi
  fi
  get_source
  image=$(cksum <"$src/mac/Dockerfile")
  if [ -n "${CATHOUSE_AUTO:-}" ]; then   # an update by itself never replaces the Linux side, which would stop everything in it
    [ "$(docker exec -u "$user" cathouse cat "/home/$user/.config/cathouse/image" 2>/dev/null)" = "$image" ] || later "this version needs a new Linux side."
  else
  say "Building the Linux side. This can take a few minutes..."
  docker build -q -t cathouse --build-arg USER_NAME="$user" --build-arg USER_ID="$(id -u)" "$src/mac" >/dev/null
  if [ "$(docker inspect -f '{{.Image}}' cathouse 2>/dev/null)" != "$(docker inspect -f '{{.Id}}' cathouse:latest)" ]; then
    if [ "$(docker exec -u "$user" cathouse pgrep -fc '^incus exec' 2>/dev/null || true)" -gt 0 ] 2>/dev/null; then
      say "this upgrade restarts cathouse's Linux side, which stops the sessions that are working now. Their files and history stay."
      [ "${CATHOUSE_YES:-0}" = 1 ] || { ask "Go ahead? [y/N] "; case $REPLY in y|Y|yes|Yes) ;; *) die "nothing was changed." ;; esac; }
    fi
    docker rm -f cathouse >/dev/null 2>&1 || true   # sessions and settings are in the volumes
    docker run -d --name cathouse --hostname cathouse --privileged --cgroupns private --tmpfs /run --restart unless-stopped \
      -v cathouse-incus:/var/lib/incus -v cathouse-home:"/home/$user" -v "$HOME:$HOME" \
      -p 127.0.0.1:3780:3780 -p 127.0.0.1:3781:3781 -p "127.0.0.1:$MAC_PORTS:$MAC_PORTS" cathouse >/dev/null
  fi
  fi
  docker start cathouse >/dev/null || die "Docker couldn't start it. If it says a port is in use, close what's using it, then run this again."
  tries=0
  until docker exec -u "$user" -e XDG_RUNTIME_DIR="/run/user/$(id -u)" cathouse systemctl --user list-units >/dev/null 2>&1; do
    tries=$((tries + 1)); [ "$tries" -lt 40 ] || die "the container didn't start. See:  docker logs cathouse"; sleep 1
  done
  agents=
  for agent in claude codex pi opencode; do ! have "$agent" || agents="$agents $agent"; done
  [ -n "$agents" ] || agents=claude
  ! have t3 || agents="$agents t3"
  printf '%s\n' "$HOME" | docker exec -i cathouse sh -c 'cat >/etc/cathouse-mac'   # which folder is the Mac's own home
  # The Git menu in T3 Code runs in there too, and commits as you.
  for key in user.name user.email; do
    value=$(git config --global "$key" 2>/dev/null) || continue
    docker exec -u "$user" -e HOME="/home/$user" cathouse git config --global "$key" "$value"
  done
  tar -C "$src" -cf - bin shell ui VERSION setup.sh install.sh uninstall.sh | docker exec -i cathouse sh -c 'rm -rf /opt/cathouse; mkdir /opt/cathouse; tar -C /opt/cathouse --warning=no-unknown-keyword -xf -; chmod -R a+rX /opt/cathouse'
  has_tty && [ "${CATHOUSE_YES:-0}" != 1 ] && tty=-it || tty=-i
  if [ "$tty" = -it ]; then exec 3</dev/tty; else exec 3</dev/null; fi
  docker exec $tty -u "$user" -e XDG_RUNTIME_DIR="/run/user/$(id -u)" -e HOME="/home/$user" -e USER="$user" -e LANG=C.UTF-8 \
    -e CATHOUSE_ON_MAC=1 -e CATHOUSE_REF="$([ -e "$src/.git" ] && echo own || echo "${CATHOUSE_REF:-}")" -e CATHOUSE_UPDATING -e CATHOUSE_AUTO -e CATHOUSE_AGENTS="$agents" -e CATHOUSE_BIND=0.0.0.0 -e CATHOUSE_PORTS="$MAC_PORTS" \
    -e CATHOUSE_YES="${CATHOUSE_YES:-0}" -e CATHOUSE_FRESH_BASE="${CATHOUSE_FRESH_BASE:-0}" -e CATHOUSE_POOL="${CATHOUSE_POOL:-15GiB}" -e CATHOUSE_DESKTOP="${CATHOUSE_DESKTOP:-}" cathouse sh /opt/cathouse/install.sh <&3
  docker exec -u "$user" -e HOME="/home/$user" cathouse sh -c 'git config --global --replace-all credential.https://github.com.helper "!$HOME/.local/bin/cathouse git-login"'
  docker exec -u "$user" cathouse sh -c 'printf "%s\n" "$1" >"/home/$2/.config/cathouse/image"' sh "$image" "$user"
  mkdir -p "$HOME/.local/bin"; cp "$src/mac/cathouse" "$HOME/.local/bin/cathouse.new"; chmod +x "$HOME/.local/bin/cathouse.new"
  mv -f "$HOME/.local/bin/cathouse.new" "$HOME/.local/bin/cathouse"   # not in place, as the old one may be running this
  agent=$HOME/Library/LaunchAgents/io.github.alimohammed1624.cathouse.plist; mkdir -p "${agent%/*}"   # for updates by itself
  cat >"$agent" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>io.github.alimohammed1624.cathouse</string>
<key>ProgramArguments</key><array><string>/bin/sh</string><string>-c</string><string>exec "\$HOME/.local/bin/cathouse" touchup --auto</string></array>
<key>StartInterval</key><integer>7200</integer><key>ProcessType</key><string>Background</string></dict></plist>
P
  [ -n "${CATHOUSE_UPDATING:-}" ] || { launchctl bootout "gui/$(id -u)" "$agent"; launchctl bootstrap "gui/$(id -u)" "$agent"; } >/dev/null 2>&1 || true
  "$HOME/.local/bin/cathouse" mac-env || true   # T3 Code's chats need these before the command is first used
  case ":$PATH_BEFORE:" in *":$HOME/.local/bin:"*) ;; *) say "Add ~/.local/bin to your PATH to use the cathouse command." ;; esac
}

# Downloads to a file, picking up where it left off if the connection drops.
fetch() { # address file
  n=0
  until curl -fsSL -C - --retry 3 --connect-timeout 20 --speed-limit 2000 --speed-time 20 "$1" -o "$2"; do   # gives up on one that stalls
    n=$((n + 1)); [ "$n" -lt 6 ] || return 1
    sleep 3
  done
}

# Pi's Node runs inside Ubuntu containers, so it can't need libraries that only this computer has.
portable_node() {
  have node && ! ldd "$(command -v node)" 2>/dev/null | grep -vqE '(linux-vdso|ld-linux.*|/lib(c|m|dl|rt|pthread|atomic|gcc_s|stdc\+\+))\.so'
}
pi_node() {
  dir=$HOME/.local/share/cathouse/node
  if [ ! -x "$dir/bin/node" ]; then
    case $(uname -m) in x86_64) arch=x64 ;; aarch64) arch=arm64 ;; *) die "Pi needs Node on this architecture." ;; esac
    node_url=https://nodejs.org/dist/latest-v24.x
    file=$(curl -fsSL "$node_url/SHASUMS256.txt" | awk "/linux-$arch.tar.gz\$/ {print \$2}")
    say "Downloading Node for Pi..."
    get=$(mktemp -d)
    mkdir -p "$dir" && fetch "$node_url/$file" "$get/node.tar.gz" && tar -xzf "$get/node.tar.gz" -C "$dir" --strip-components=1 || { rm -r "$get"; return 1; }
    rm -r "$get"
  fi
  PATH="$dir/bin:$PATH"; export PATH
}

# An older install may lack the raised limits, or not start Incus with the computer. Only asks for sudo if someone is there to answer.
needs_repair() {
  [ "$(cat /proc/sys/fs/inotify/max_user_instances)" -lt 1024 ] || [ "$(cat /proc/sys/kernel/keys/maxkeys 2>/dev/null || echo 2000)" -lt 2000 ] || [ "$(cat /proc/sys/kernel/keys/maxbytes 2>/dev/null || echo 200000)" -lt 200000 ] ||
    [ ! -e /etc/sysctl.d/60-cathouse.conf ] || [ ! -e /etc/systemd/system/incus.service.d/cathouse.conf ] ||
    ! { systemctl is-enabled -q incus.socket || systemctl is-enabled -q incus.service; } || return 1
  [ "${CATHOUSE_YES:-0}" != 1 ] && has_tty || sudo -n true 2>/dev/null
}

# Inside the Mac's container: Linux versions of the agents the Mac has.
linux_agents() {
  mkdir -p "$HOME/.local/bin"
  for agent in $CATHOUSE_AGENTS; do
    if [ "$agent" = codex ]; then CATHOUSE_CODEX=latest; export CATHOUSE_CODEX; continue; fi   # setup.sh gets that one
    if have "$agent"; then [ -n "${CATHOUSE_UPDATING:-}" ] || { say "Updating $agent for Linux..."; linux_agent "$agent" || true; }; else say "Installing $agent for Linux..."; fi
    tries=0
    until have "$agent"; do
      tries=$((tries + 1))
      [ "$tries" -le 4 ] || die "couldn't install $agent. Check your connection and run this again. It continues where it stopped."
      [ "$tries" = 1 ] || sleep 5
      linux_agent "$agent" || true
    done
  done
}
linux_agent() {
  case $1 in
    claude) curl -fsSL https://claude.ai/install.sh | bash ;;
    pi) pi_node && npm install -g --prefix "$HOME/.local" --ignore-scripts @earendil-works/pi-coding-agent ;;
    opencode) curl -fsSL https://opencode.ai/install | bash -s -- --no-modify-path ;;
    t3) curl -fsSL https://t3.codes/install.sh | sh ;;
  esac >/dev/null 2>&1
}

main() {
  PATH_BEFORE=$PATH
  [ "$(uname -s)" != Darwin ] || { mac; return; }
  [ "$(uname -s)" = Linux ] && { have apt-get || have pacman; } && have systemctl || die "this needs a Mac, or Ubuntu, Debian or Arch Linux with systemd."
  [ "$(id -u)" != 0 ] || die "run this as your normal user. It asks for sudo when it needs it."
  PATH="$HOME/.local/bin:$PATH:$HOME/.opencode/bin:$HOME/.pi/agent/bin"; export PATH
  [ -z "${CATHOUSE_ON_MAC:-}" ] || linux_agents
  t3=${CATHOUSE_T3:-$HOME/.local/bin/t3}
  have claude || have codex || have pi || have opencode || [ -n "${CATHOUSE_CODEX:-}" ] || die "install Claude Code, Codex, Pi or OpenCode first."
  if [ -x "$t3" ]; then
    version=$("$t3" --version </dev/null | sed 's/[^0-9.]//g; s/^3//')
    [ "$(printf '%s\n' "$MIN_T3" "$version" | sort -V | head -n 1)" = "$MIN_T3" ] || die "T3 Code $version is too old; cathouse needs $MIN_T3 or newer. Run:  t3 update"
  else
    say "T3 Code isn't installed, so you'll use cathouse from the terminal. Run this again if you add it later."
  fi

  packages=
  if have pacman; then
    have incus || packages="incus btrfs-progs"
    tools="git:git jq:jq sqlite3:sqlite python3:python setfacl:acl curl:curl"
  else
    have incus || packages="incus-base incus-client btrfs-progs dnsmasq-base uidmap"
    tools="git:git jq:jq sqlite3:sqlite3 python3:python3 setfacl:acl curl:curl"
  fi
  for pair in $tools; do
    have "${pair%%:*}" || packages="$packages ${pair#*:}"
  done
  lost=$(lost_network)
  if [ -n "${CATHOUSE_ON_MAC:-}" ]; then
    { has_pool && [ -z "$lost" ]; } || sudo sh -c "$prepare_system" cathouse "$(id -un)" "$CATHOUSE_POOL" "" "$lost"
  elif [ -n "${CATHOUSE_AUTO:-}" ]; then   # an update by itself never uses sudo
    [ -z "$packages" ] && has_pool && [ -z "$lost" ] || later "this version needs to change something on this computer."
  elif [ -n "$packages" ] || ! has_pool || [ -n "$lost" ] || needs_repair; then
    [ -d "/lib/modules/$(uname -r)" ] || die "this computer's kernel was updated since it started. Restart it, then run this again."
    say "cathouse needs to change a few things on this computer, using sudo:"
    [ -z "$packages" ] || echo "  - install packages: $packages"
    echo "  - start Incus with this computer, and set it up if it isn't already, with up to ${CATHOUSE_POOL:-15GiB} of disk for containers"
    [ -z "$lost" ] || echo "  - restart Incus, to bring back its network $lost, which is missing"
    echo "  - add you to the incus-admin group, which is equivalent to root access"
    echo "  - raise a few Linux limits, so many containers can run at once"
    echo "  - keep your services running after you log out"
    ! have docker || echo "  - add a firewall rule so containers can get online alongside Docker"
    if [ "${CATHOUSE_YES:-0}" != 1 ]; then
      has_tty || die "no terminal to ask on. Set CATHOUSE_YES=1 to go ahead."
      ask "Go ahead? [y/N] "
      case $REPLY in y|Y|yes|Yes) ;; *) die "nothing was changed." ;; esac
    fi
    [ -z "$packages" ] || echo "  Downloading and installing packages can take some minutes on a slow connection."
    say "Setting up the system..."
    sudo true   # asks for a password before the dots start
    dots & dots=$!
    sudo sh -c "$prepare_system" cathouse "$(id -un)" "${CATHOUSE_POOL:-15GiB}" "$packages" "$lost" || { kill $dots 2>/dev/null || true; exit 1; }
    kill $dots 2>/dev/null || true; ! [ -t 1 ] || echo   # without a terminal, the dots have already stopped
  fi

  get_source
  if have pi && ! portable_node; then
    pi_node || die "couldn't download Node for Pi. Check your connection and run this again."
  fi
  running=$(systemctl --user is-active cathouse 2>/dev/null) || true
  CATHOUSE_T3=$t3 bash "$src/setup.sh" </dev/null
  [ -z "${CATHOUSE_UPDATING:-}" ] || return 0   # bin/cathouse-update does the rest

  env=$HOME/.config/cathouse/env
  if ! grep -qE '^(ANTHROPIC_|CLAUDE_CODE_OAUTH_TOKEN|CATHOUSE_CODEX_)' "$env" && has_tty && [ "${CATHOUSE_YES:-0}" != 1 ]; then
    say "How should agents reach their models?"
    echo "  You can change this at any time with:  cathouse frontdesk"
    echo "  Containers can read what you enter here, so use keys you can revoke."
    if have claude || have pi || have opencode; then
      plan=; ! have claude || plan="1) Claude plan   "
      echo; echo "Anthropic:  ${plan}2) Anthropic API key   3) your own gateway, such as CLIProxyAPI   Enter) skip"
      ask "Choose: "
      case $REPLY in
        1) have claude || die "The Claude plan needs Claude Code."; sign_in claude auth login --claudeai ;;
        2) secret "API key: "
          case $REPLY in
            sk-ant-oat*) say "That's a setup token for a Claude plan, so only Claude Code will use it."; save CLAUDE_CODE_OAUTH_TOKEN "$REPLY" ;;
            *) save ANTHROPIC_API_KEY "$REPLY" ;;
          esac ;;
        3) gateway; save ANTHROPIC_BASE_URL "${url:-}"; save ANTHROPIC_AUTH_TOKEN "${key:-}" ;;
      esac
    fi
    if have codex || have pi || have opencode; then
      plan=; ! have codex || plan="1) ChatGPT plan   "
      echo; echo "OpenAI:  ${plan}2) OpenAI API key   3) your own gateway, such as CLIProxyAPI   Enter) skip"
      ask "Choose: "
      case $REPLY in
        1) have codex || die "The ChatGPT plan needs Codex."; sign_in codex login --device-auth ;;
        2) secret "API key: "; save CATHOUSE_CODEX_KEY "$REPLY"; [ -z "$REPLY" ] || save CATHOUSE_CODEX_URL https://api.openai.com/v1 ;;
        3) gateway; [ -z "${url:-}" ] || save CATHOUSE_CODEX_URL "$url/v1"; save CATHOUSE_CODEX_KEY "${key:-}" ;;
      esac
    fi
  fi
  # Better to find out now than in the first session.
  checked() {
    echo; say "Checking that everything works..."; live=
    if has_tty && [ "${CATHOUSE_YES:-0}" != 1 ]; then
      ask "Also have each agent say one word, to be sure? It uses a little of your plan. [Y/n] "
      case $REPLY in [nN]*) ;; *) live=--live ;; esac
    fi
    if "$HOME/.local/bin/cathouse" doctor $live; then opening="Open for business."
    else opening="Almost open for business. Look at what says NO above, then check again with  cathouse doctor."; fi
    echo
  }
  say "Sessions get your GitHub login from gh, if you have it, and the variables you have set. Agents can use and read them. To turn that off:  cathouse frontdesk"
  for agent in claude codex pi opencode; do ! have "$agent" || break; done
  case ":$PATH_BEFORE:" in *":$HOME/.local/bin:"*) ;; *) [ -n "${CATHOUSE_ON_MAC:-}" ] || say "Open a new terminal first, so it can find the cathouse command. If it still can't, add ~/.local/bin to your PATH." ;; esac
  if [ ! -x "$t3" ]; then
    checked; say "$opening Try:  cathouse entertain ~/some/project $agent"
    say "Prefer a page to a terminal? Run:  cathouse frontdesk"; return
  fi
  [ "$running" != active ] || say "Restarting T3 Code, which interrupts chats that are working. Terminal sessions carry on."
  systemctl --user restart cathouse

  home=${CATHOUSE_T3_HOME:-$HOME/.t3-cathouse}; tries=0
  until link=$("$t3" pair --base-dir "$home" --ttl 1h </dev/null 2>/dev/null | grep -oE 'https?://[^ ]+/pair#[^ ]+' | head -n 1 | sed "${CATHOUSE_ON_MAC:+s#//[^/]*/#//127.0.0.1:3780/#}") && [ -n "$link" ]; do
    tries=$((tries + 1)); [ "$tries" -lt 20 ] || die "the server didn't start. See:  journalctl --user -u cathouse"; sleep 1
  done
  checked
  say "$opening In T3 Code, go to Settings > Environments > Add environment and paste:"
  echo "  $link"
  say "The link works for an hour. From the terminal, try:  cathouse entertain ~/some/project $agent"
  say "For sessions, settings and sign-in, run:  cathouse frontdesk"
  [ -n "${CATHOUSE_ON_MAC:-}" ] || say "T3 Code on another device? Run:  $t3 pair --base-dir $home --tailscale --tailscale-serve-port 8443"
}

main "$@"
