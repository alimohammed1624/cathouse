#!/bin/sh
# Removes cathouse: its services, containers, settings and saved keys. Project folders are never touched.
#
#   curl -fsSL https://raw.githubusercontent.com/alimohammed1624/cathouse/main/uninstall.sh | sh
#
# Environment:
#   CATHOUSE_YES=1       don't ask
#   CATHOUSE_HISTORY=1   also delete agent history, sign-ins and T3 Code chats
set -eu
T3_HOME=${CATHOUSE_T3_HOME:-$HOME/.t3-cathouse}
say() { printf '%s\n' "cathouse: $*"; }
ask() { printf '%s [y/N] ' "$1" >/dev/tty; IFS= read -r REPLY </dev/tty || REPLY=; case $REPLY in y|Y|yes|Yes) ;; *) return 1 ;; esac; }

mac=; [ "$(uname -s)" != Darwin ] || mac=1
PATH="$PATH:/usr/local/bin:/opt/homebrew/bin"; export PATH
[ -z "$mac" ] || docker info >/dev/null 2>&1 || { say "Docker isn't running. Start it, then run this again." >&2; exit 1; }
say "this removes cathouse, every session's container, and the model keys you saved in it."
echo "  Your project folders stay."
history=${CATHOUSE_HISTORY:-0}
if [ "${CATHOUSE_YES:-0}" != 1 ]; then
  (: </dev/tty) 2>/dev/null || { say "no terminal to ask on. Set CATHOUSE_YES=1 to go ahead." >&2; exit 1; }
  ask "Go ahead?" || { say "nothing was changed."; exit; }
  ! ask "Also delete agent history, sign-ins and T3 Code chats?" || history=1
fi

if [ -n "$mac" ]; then
  docker rm -f cathouse >/dev/null 2>&1 || true
  # The saved keys go even when the history stays.
  docker run --rm -v cathouse-home:/kept cathouse rm -rf /kept/.config/cathouse >/dev/null 2>&1 || true
  docker volume rm cathouse-incus >/dev/null 2>&1 || true
  [ "$history" != 1 ] || docker volume rm cathouse-home >/dev/null 2>&1 || true
  docker rmi cathouse >/dev/null 2>&1 || true
  rm -f "$HOME/.local/bin/cathouse"
  [ "$history" = 1 ] || say "agent history and sign-ins stay in the Docker volume cathouse-home. To delete them:  docker volume rm cathouse-home"
  say "gone. Docker itself was left alone."
  exit
fi

units="cathouse.service cathouse-ports.service cathouse-ui.service cathouse-clean.timer"
for unit in $units cathouse-clean.service; do
  systemctl --user disable --now "$unit" >/dev/null 2>&1 || true
  rm -f "$HOME/.config/systemd/user/$unit"
done
systemctl --user daemon-reload
if command -v incus >/dev/null 2>&1; then
  for name in $(incus list '^cathouse-(old-)?[0-9a-f]{12}$|^cathouse-base$' -c n -f csv </dev/null); do incus delete -f "$name" </dev/null; done
fi
rm -rf "$HOME/.local/share/cathouse" "$HOME/.config/cathouse" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/cathouse"
rm -f "$HOME/.local/bin/cathouse"
if [ "$history" = 1 ]; then rm -rf "$T3_HOME"; else say "agent history, sign-ins and chats stay in $T3_HOME."; fi
if [ -e /etc/sysctl.d/60-cathouse.conf ] || [ -e /etc/systemd/system/cathouse-network.service ]; then
  say "removing its system settings, using sudo..."
  sudo sh -c 'systemctl disable -q --now cathouse-network.service 2>/dev/null; rm -f /etc/systemd/system/cathouse-network.service /etc/sysctl.d/60-cathouse.conf; systemctl daemon-reload'
fi
command -v pacman >/dev/null 2>&1 && remove="pacman -Rns incus" || remove="apt purge incus-base incus-client"
say "gone. Incus was left alone, as other things may use it. If nothing does:  sudo $remove"
