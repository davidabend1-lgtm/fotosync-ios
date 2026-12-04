#!/usr/bin/env bash
# Startet einen Samba-Server (Homebrew) auf Port 4450 und führt die SMB-Integrationstests aus.
# Für macOS (GitHub-Runner). AMSMB2 3.x baut unter Linux nicht, daher macOS.
set -euo pipefail

BREW=$(brew --prefix)
if [ ! -x "$BREW/sbin/smbd" ]; then
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install samba >/dev/null
fi
SMBD="$BREW/sbin/smbd"
SMBPASSWD="$BREW/bin/smbpasswd"
[ -x "$SMBPASSWD" ] || SMBPASSWD="$BREW/sbin/smbpasswd"

BASE=$(mktemp -d)
mkdir -p "$BASE"/{share,private,lock,state,cache,log,pid,ncalrpc}
USER_NAME=$(id -un)
cat > "$BASE/smb.conf" <<CONF
[global]
   smb ports = 4450
   bind interfaces only = yes
   interfaces = lo0 127.0.0.1
   server min protocol = SMB2_10
   smb encrypt = desired
   map to guest = never
   passdb backend = tdbsam:$BASE/private/passdb.tdb
   private dir = $BASE/private
   lock directory = $BASE/lock
   state directory = $BASE/state
   cache directory = $BASE/cache
   pid directory = $BASE/pid
   ncalrpc dir = $BASE/ncalrpc
   log file = $BASE/log/%m.log
   log level = 1
   disable spoolss = yes
   load printers = no
[FRITZ.NAS]
   path = $BASE/share
   read only = no
   valid users = $USER_NAME
CONF

printf 'geheim123\ngeheim123\n' | sudo "$SMBPASSWD" -c "$BASE/smb.conf" -s -a "$USER_NAME"
sudo "$SMBD" -D -s "$BASE/smb.conf"
sleep 3
if ! nc -z 127.0.0.1 4450; then
  echo "::error::Samba läuft nicht"; cat "$BASE"/log/* || true; exit 1
fi
echo "Samba läuft auf 127.0.0.1:4450 (Freigabe FRITZ.NAS, Benutzer $USER_NAME)"

export SMB_TEST_HOST=127.0.0.1:4450 SMB_TEST_SHARE=FRITZ.NAS SMB_TEST_USER="$USER_NAME" SMB_TEST_PASSWORD=geheim123
cd "$(dirname "$0")"
status=0
swift test || status=$?
if [ $status -ne 0 ]; then cat "$BASE"/log/* 2>/dev/null | tail -50 || true; fi
sudo pkill -f "$BASE/smb.conf" || true
exit $status
