#!/bin/sh
set -e

if ! getent group mumble-server >/dev/null 2>&1; then
    groupadd --system mumble-server
fi

if ! getent passwd mumble-server >/dev/null 2>&1; then
    useradd --system --gid mumble-server \
        --home-dir /var/lib/mumble-server --no-create-home \
        --shell /usr/sbin/nologin \
        --comment "Mumble Server daemon" mumble-server
fi

install -d -m 0750 -o root -g mumble-server /etc/mumble
if [ -f /etc/mumble/mumble-server.ini ]; then
    chown root:mumble-server /etc/mumble/mumble-server.ini
    chmod 0640 /etc/mumble/mumble-server.ini
fi

install -d -m 0750 -o mumble-server -g mumble-server /var/lib/mumble-server
chown -R mumble-server:mumble-server /var/lib/mumble-server
