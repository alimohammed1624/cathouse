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
#
# Running it again upgrades an existing install.
set -eu

REPO=alimohammed1624/cathouse
MIN_T3=0.1.17   # older versions don't tell terminals which chat they belong to

say() { printf '%s\n' "cathouse: $*"; }
die() { printf '%s\n' "cathouse: error: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
has_tty() { (: </dev/tty) 2>/dev/null; }
ask() { printf '%s' "$1" >/dev/tty; IFS= read -r REPLY </dev/tty || REPLY=; }

# Runs as root. Only does what's missing.
prepare_system='
set -eu
user=$1 pool=$2 packages=$3
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1
if [ -n "$packages" ]; then
  log=$(mktemp)
  { apt-get update -qq && apt-get install -y -qq --no-install-recommends $packages; } </dev/null >"$log" 2>&1 || { tail -n 20 "$log" >&2; exit 1; }
fi
systemctl start incus.socket incus.service
if [ -z "$(incus storage list -f csv </dev/null 2>/dev/null)" ]; then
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
setfacl -m "u:$user:rw" /var/lib/incus/unix.socket   # until the next login picks up the group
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

main() {
  [ "$(uname -s)" = Linux ] && have apt-get && have systemctl || die "this needs Ubuntu or Debian with systemd."
  [ "$(id -u)" != 0 ] || die "run this as your normal user. It asks for sudo when it needs it."
  PATH="$HOME/.local/bin:$PATH"; export PATH
  t3=${CATHOUSE_T3:-$HOME/.local/bin/t3}
  have claude || have codex || die "install Claude Code or Codex first. For Claude Code:  curl -fsSL https://claude.ai/install.sh | bash"
  if [ -x "$t3" ]; then
    version=$("$t3" --version </dev/null | sed 's/[^0-9.]//g; s/^3//')
    [ "$(printf '%s\n' "$MIN_T3" "$version" | sort -V | head -n 1)" = "$MIN_T3" ] || die "T3 Code $version is too old; cathouse needs $MIN_T3 or newer. Run:  t3 update"
  else
    say "T3 Code isn't installed, so you'll use cathouse from the terminal. Run this again if you add it later."
  fi

  packages=
  have incus || packages="incus-base incus-client btrfs-progs dnsmasq-base uidmap"
  for pair in git:git jq:jq sqlite3:sqlite3 python3:python3 setfacl:acl curl:curl; do
    have "${pair%%:*}" || packages="$packages ${pair#*:}"
  done
  if [ -n "$packages" ] || ! incus storage list -f csv </dev/null 2>/dev/null | grep -q .; then
    say "cathouse needs to change a few things on this computer, using sudo:"
    [ -z "$packages" ] || echo "  - install packages: $packages"
    echo "  - set up Incus if it isn't already, with up to ${CATHOUSE_POOL:-15GiB} of disk for containers"
    echo "  - add you to the incus-admin group, which is equivalent to root access"
    echo "  - keep your services running after you log out"
    ! have docker || echo "  - add a firewall rule so containers can get online alongside Docker"
    if [ "${CATHOUSE_YES:-0}" != 1 ]; then
      has_tty || die "no terminal to ask on. Set CATHOUSE_YES=1 to go ahead."
      ask "Go ahead? [y/N] "
      case $REPLY in y|Y|yes|Yes) ;; *) die "nothing was changed." ;; esac
    fi
    say "Setting up the system..."
    sudo sh -c "$prepare_system" cathouse "$(id -un)" "${CATHOUSE_POOL:-15GiB}" "$packages"
  fi

  # Use the files next to this script in a checkout, or download them.
  src=$(dirname "$0")
  if [ ! -f "$src/setup.sh" ] || [ ! -f "$src/bin/cathouse" ]; then
    tmp=$(mktemp -d); trap 'rm -rf "${tmp:?}"' EXIT
    curl -fsSL "https://codeload.github.com/$REPO/tar.gz/${CATHOUSE_REF:-main}" -o "$tmp/cathouse.tar.gz"
    mkdir "$tmp/src"; tar -xzf "$tmp/cathouse.tar.gz" -C "$tmp/src" --strip-components=1; src=$tmp/src
  fi
  CATHOUSE_T3=$t3 bash "$src/setup.sh" </dev/null

  env=$HOME/.config/cathouse/env
  if ! grep -qE '^(ANTHROPIC|CATHOUSE_CODEX)_' "$env" && has_tty && [ "${CATHOUSE_YES:-0}" != 1 ]; then
    say "Where should agents find their models? Press Enter to skip and edit $env later."
    ask "CLIProxyAPI address, such as http://192.168.1.10:8317: "; url=${REPLY%/}; url=${url%/v1}
    if [ -n "$url" ]; then
      stty -echo </dev/tty; ask "Key (hidden; containers can read it, so use one you can revoke): "; stty echo </dev/tty; echo >/dev/tty
      printf 'ANTHROPIC_BASE_URL=%s\nANTHROPIC_AUTH_TOKEN=%s\nCATHOUSE_CODEX_URL=%s/v1\nCATHOUSE_CODEX_KEY=%s\n' "$url" "$REPLY" "$url" "$REPLY" >>"$env"
    fi
  fi
  if [ ! -x "$t3" ]; then
    echo; say "Open for business. Try:  cathouse hookup ~/some/project claude"; return
  fi
  systemctl --user restart cathouse

  home=${CATHOUSE_T3_HOME:-$HOME/.t3-cathouse}; tries=0
  until link=$("$t3" pair --base-dir "$home" --ttl 1h </dev/null 2>/dev/null | grep -oE 'https?://[^ ]+/pair#[^ ]+' | head -n 1) && [ -n "$link" ]; do
    tries=$((tries + 1)); [ "$tries" -lt 20 ] || die "the server didn't start. See:  journalctl --user -u cathouse"; sleep 1
  done
  echo
  say "Open for business. In T3 Code, go to Settings > Environments > Add environment and paste:"
  echo "  $link"
  say "The link works for an hour. From the terminal, try:  cathouse hookup ~/some/project claude"
  say "T3 Code on another device? Run:  $t3 pair --base-dir $home --tailscale --tailscale-serve-port 8443"
}

main "$@"
