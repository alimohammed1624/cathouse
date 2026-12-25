# The Linux side of cathouse on a Mac: a small Ubuntu with systemd, in one privileged container.
FROM ubuntu:26.04
ARG USER_NAME USER_ID
RUN apt-get -o Acquire::Retries=5 update && DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 install -y --no-install-recommends \
      systemd systemd-sysv dbus dbus-user-session libpam-systemd sudo ca-certificates curl git jq sqlite3 python3 acl bsdextrautils \
      incus-base incus-client btrfs-progs dnsmasq-base uidmap iptables procps iproute2 xz-utils \
    && rm -rf /var/lib/apt/lists/* \
    && (userdel -r ubuntu 2>/dev/null || true) \
    && useradd -m -u "$USER_ID" -K UID_MIN=500 -G systemd-journal,incus-admin -s /bin/bash "$USER_NAME" \
    && echo "$USER_NAME ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/cathouse \
    && printf 'root:%s:1\n' "$USER_ID" | tee -a /etc/subuid >>/etc/subgid \
    && systemctl mask systemd-udevd.service systemd-udevd-kernel.socket systemd-udevd-control.socket getty.target console-getty.service \
    && touch /etc/cathouse-mac && mkdir -p /var/lib/systemd/linger && touch "/var/lib/systemd/linger/$USER_NAME"
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
