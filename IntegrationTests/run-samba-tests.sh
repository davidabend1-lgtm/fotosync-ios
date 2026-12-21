#!/usr/bin/env bash
# Startet einen Samba-Server (gebaut von build-samba.sh) auf Port 4450 und führt die SMB-Integrationstests aus.
# Für macOS (GitHub-Runner). AMSMB2 3.x baut unter Linux nicht, daher macOS.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SAMBA=${SAMBA_PREFIX:-$HOME/fotonest-samba}
"$HERE/build-samba.sh" "$SAMBA"
SMBD="$SAMBA/sbin/smbd"
SMBPASSWD="$SAMBA/bin/smbpasswd"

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
   # Unverschlüsselte Verbindungen müssen signiert sein: prüft die Signatur-Pflicht von FotoNest.
   server signing = mandatory
   # Wenige Credits wie bei der FRITZ!Box: deckt Fehler beim gleichzeitigen Schreiben auf.
   smb2 max credits = 128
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
cd "$HERE"
status=0
swift test || status=$?

# Vergleichsmessung mit künstlicher Netzwerk-Verzögerung (wie WLAN zur FRITZ!Box, je 5 ms pro
# Richtung). Nur zur Information: scheitert sie, bleibt der Test grün.
if [ $status -eq 0 ] && command -v dnctl >/dev/null; then
  if sudo dnctl pipe 1 config delay 5 \
     && (cat /etc/pf.conf; echo 'dummynet-anchor "fotonest"'; echo 'anchor "fotonest"') | sudo pfctl -q -f - \
     && printf 'dummynet out quick on lo0 proto tcp from any to any port 4450 pipe 1\ndummynet out quick on lo0 proto tcp from any port 4450 to any pipe 1\n' | sudo pfctl -q -a fotonest -f - \
     && sudo pfctl -q -E; then
    for depth in 1 8; do
      echo "==== Messung mit 10 ms Latenz, $depth Schreib-Anfrage(n) gleichzeitig ===="
      FOTONEST_PIPELINE_DEPTH=$depth swift test --filter "testThroughputVariants|testSpeedMeasurement|testPerFileOperationTimings" 2>&1 \
        | grep -E "Durchsatz|Gemessen|Zeit pro Datei|passed|failed" || true
    done
    sudo pfctl -q -a fotonest -F all || true
    sudo dnctl -q flush || true
  else
    echo "Latenz-Messung nicht möglich (dummynet)"
  fi
fi

if [ $status -ne 0 ]; then
  echo "---- Samba-Logs ----"
  sudo sh -c "tail -n 80 '$BASE'/log/*" 2>/dev/null || true
  ls -la "$BASE/share" || true
fi
sudo pkill -f "$BASE/smb.conf" || true
exit $status
