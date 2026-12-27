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

# Chats' working copies and anything cloned in T3 Code are projects too, so only what's listed here is ever deleted.
HISTORY="caches claude clones codex opencode pi usage-host-id userdata"
KEYS="codex/shell_snapshots claude/shell-snapshots"   # agents keep a copy of their environment here, saved keys included
if [ -n "$mac" ]; then
  docker rm -f cathouse >/dev/null 2>&1 || true
  docker volume rm cathouse-incus >/dev/null 2>&1 || true
  image=cathouse; docker image inspect cathouse >/dev/null 2>&1 || image=ubuntu:26.04   # gone already, if this ran before
  docker run --rm -e HISTORY="$HISTORY" -e KEYS="$KEYS" -e ALL="$history" -v cathouse-home:/home/kept -w /home/kept "$image" sh -c '
    rm -rf .config/cathouse   # the saved keys go even when the history stays
    for d in $KEYS; do rm -rf ".t3-cathouse/$d"; done
    [ "$ALL" = 1 ] || exit 0
    for d in $HISTORY; do rm -rf ".t3-cathouse/$d"; done
    rm -rf .config/systemd .config/incus .local .cache .npm .t3 .claude .claude.json .codex .pi .opencode .gitconfig .bash* .profile .sudo_as_admin_successful
    rmdir .config .t3-cathouse/worktrees/* .t3-cathouse/worktrees .t3-cathouse 2>/dev/null   # never looks inside a working copy
    ls -A >/home/kept/.left; [ "$(cat .left)" = .left ] || { rm .left; exit 9; }' >/dev/null 2>&1 && code=0 || code=$?
  if [ "$history" = 1 ] && [ "$code" = 0 ]; then
    docker volume rm cathouse-home >/dev/null 2>&1 || true
  elif [ "$history" = 1 ] && [ "$code" != 9 ]; then
    say "couldn't look inside the Docker volume cathouse-home, so it was kept. Run this again to retry."
  elif [ "$history" = 1 ]; then
    say "kept the Docker volume cathouse-home, because it still holds projects or chats' working copies."
  else
    say "agent history, sign-ins and chats' working copies stay in the Docker volume cathouse-home."
  fi
  docker rmi cathouse >/dev/null 2>&1 || true
  agent=$HOME/Library/LaunchAgents/io.github.alimohammed1624.cathouse.plist
  launchctl bootout "gui/$(id -u)" "$agent" >/dev/null 2>&1 || true; rm -f "$agent" "$HOME/.local/bin/cathouse" "$HOME/.local/bin/cathouse.previous"
  say "gone. Docker itself was left alone."
  exit
fi

if command -v incus >/dev/null 2>&1 && ! incus query /1.0 </dev/null >/dev/null 2>&1; then
  say "Incus isn't running, so its containers can't be removed. Start it with  sudo systemctl start incus  and run this again. Nothing was changed." >&2; exit 1
fi
units="cathouse.service cathouse-ports.service cathouse-ui.service cathouse-clean.timer cathouse-update.timer"
for unit in $units cathouse-clean.service cathouse-update.service; do
  systemctl --user disable --now "$unit" >/dev/null 2>&1 || true
  rm -f "$HOME/.config/systemd/user/$unit"
done
systemctl --user daemon-reload
systemctl --user reset-failed 'cathouse*' 2>/dev/null || true
if command -v incus >/dev/null 2>&1; then
  names=$(incus list '^cathouse-(old-)?[0-9a-f]{12}$|^cathouse-base$' -c n -f csv </dev/null) || { say "Incus didn't list its containers. Run this again." >&2; exit 1; }
  for name in $names; do
    incus delete -f "$name" </dev/null || incus delete -f "$name" </dev/null || { say "couldn't remove the container $name. Run this again to retry." >&2; exit 1; }
  done
fi
rm -rf "$HOME/.local/share/cathouse" "$HOME/.config/cathouse" "$HOME/.cache/cathouse" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/cathouse"
rm -f "$HOME/.local/bin/cathouse"
for d in $KEYS; do rm -rf "${T3_HOME:?}/$d"; done
if [ "$history" = 1 ]; then
  for d in $HISTORY; do rm -rf "${T3_HOME:?}/$d"; done
  rmdir "$T3_HOME"/worktrees/* "$T3_HOME/worktrees" "$T3_HOME" 2>/dev/null || true   # only if empty; never looks inside a working copy
  [ ! -d "$T3_HOME" ] || say "kept $T3_HOME, because it still holds chats' working copies."
else
  say "agent history, sign-ins and chats stay in $T3_HOME."
fi
if [ -e /etc/sysctl.d/60-cathouse.conf ] || [ -e /etc/systemd/system/cathouse-network.service ]; then
  say "removing its system settings, using sudo..."
  sudo sh -c 'systemctl disable -q --now cathouse-network.service 2>/dev/null; rm -f /etc/systemd/system/cathouse-network.service /etc/sysctl.d/60-cathouse.conf /etc/systemd/system/incus.service.d/cathouse.conf /etc/systemd/system/incus.socket.d/cathouse.conf
    rmdir /etc/systemd/system/incus.service.d /etc/systemd/system/incus.socket.d 2>/dev/null; systemctl daemon-reload; setfacl -x "u:$1" /var/lib/incus/unix.socket 2>/dev/null; true' sh "$(id -un)"
fi
command -v pacman >/dev/null 2>&1 && remove="pacman -Rns incus" || remove="apt purge incus-base incus-client"
say "gone. Incus was left alone, as other things may use it. If nothing does:  sudo $remove"
echo "  The storage that containers used stays with it, in /var/lib/incus. After removing Incus, you can delete that folder too."
echo "  You're still in the incus-admin group, which is equivalent to root access. To leave it:  sudo gpasswd -d $(id -un) incus-admin"
echo "  Your services still keep running after you log out. To change that:  loginctl disable-linger"
