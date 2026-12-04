#!/usr/bin/env bash
# Startet einen Samba-Server (Homebrew) auf Port 4450 und führt die SMB-Integrationstests aus.
# Für macOS (GitHub-Runner). AMSMB2 3.x baut unter Linux nicht, daher macOS.
set -euo pipefail

if ! brew list samba >/dev/null 2>&1; then
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install samba >/dev/null
fi
SAMBA=$(brew --prefix samba)
# Homebrew benennt smbd um (macOS hat ein eigenes /usr/sbin/smbd), daher suchen.
find_tool() {
  for name in "$@"; do
    for dir in "$SAMBA/sbin" "$SAMBA/bin" "$SAMBA/libexec" "$(brew --prefix)/sbin" "$(brew --prefix)/bin"; do
      [ -x "$dir/$name" ] && { echo "$dir/$name"; return 0; }
    done
  done
  found=$(find -L "$SAMBA" -type f -perm -u+x \( -name "$1" -o -name "*$1" \) 2>/dev/null | head -1)
  [ -n "$found" ] && { echo "$found"; return 0; }
  return 1
}
SMBD=$(find_tool samba-dot-org-smbd smbd) || { echo "::error::smbd nicht gefunden"; find "$SAMBA" -maxdepth 2 | head -50; exit 1; }
SMBPASSWD=$(find_tool smbpasswd) || { echo "::error::smbpasswd nicht gefunden"; exit 1; }
echo "smbd: $SMBD"; echo "smbpasswd: $SMBPASSWD"

# Echter Pfad ohne Symlinks (/tmp -> /private/tmp), sonst verweigert Samba den Zugriff.
BASE=$(cd "$(mktemp -d /tmp/fotonest-smb.XXXXXX)" && pwd -P)
mkdir -p "$BASE"/{share,private,lock,state,cache,log,pid,ncalrpc}
chmod 755 "$BASE"
chmod 777 "$BASE/share"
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
   log level = 2
   disable spoolss = yes
   load printers = no
[FRITZ.NAS]
   path = $BASE/share
   read only = no
   valid users = $USER_NAME
   force user = $USER_NAME
   create mask = 0666
   directory mask = 0777
   vfs objects =
   ea support = no
   store dos attributes = no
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
# libsmb2 liefert Makefiles für AmigaOS mit, die SwiftPM (ohne Xcode) fälschlich
# als Quelldateien kompilieren will. Für den Test einfach entfernen.
swift package resolve
find .build/checkouts -name 'Makefile.AMIGA*' -delete
status=0
swift test || status=$?
if [ $status -ne 0 ]; then
  echo "---- Samba-Logs ----"
  sudo sh -c "tail -n 80 '$BASE'/log/*" 2>/dev/null || true
  ls -la "$BASE/share" || true
fi
sudo pkill -f "$BASE/smb.conf" || true
exit $status
