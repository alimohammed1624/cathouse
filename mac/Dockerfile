# The Linux side of cathouse on a Mac: a small Ubuntu with systemd, in one privileged container.
FROM ubuntu:26.04
ARG USER_NAME USER_ID
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      systemd systemd-sysv dbus dbus-user-session libpam-systemd sudo ca-certificates curl git jq sqlite3 python3 acl bsdextrautils \
      incus-base incus-client btrfs-progs dnsmasq-base uidmap iptables procps iproute2 xz-utils \
    && rm -rf /var/lib/apt/lists/* \
    && (userdel -r ubuntu 2>/dev/null || true) \
    && useradd -m -u "$USER_ID" -s /bin/bash "$USER_NAME" \
    && echo "$USER_NAME ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/cathouse \
    && printf 'root:%s:1\n' "$USER_ID" | tee -a /etc/subuid >>/etc/subgid \
    && systemctl mask systemd-udevd.service systemd-udevd-kernel.socket systemd-udevd-control.socket getty.target console-getty.service \
    && mkdir -p /var/lib/systemd/linger && touch "/var/lib/systemd/linger/$USER_NAME"
# Publish only on Mac loopback with -p 127.0.0.1:3781:3781.
EXPOSE 3781
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
