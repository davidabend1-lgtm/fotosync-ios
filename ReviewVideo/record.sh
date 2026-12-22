#!/usr/bin/env bash
# Nimmt das Drehbuch fürs Prüfvideo im iPhone-Simulator auf (macOS, GitHub-Runner).
#
# Die App ist der echte Store-Build. Nachgestellt sind: das iPhone (Simulator), der App Store
# (StoreKit-Test) und die FRITZ!Box: ein Samba-Server auf diesem Rechner, unter „fritz.nas“.
# Aufruf: record.sh <Ausgabeordner>, vorher muss build-samba.sh gelaufen sein.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$HERE")
SAMBA=${SAMBA_PREFIX:-$HOME/fotonest-samba}
mkdir -p "$1"
OUT=$(cd "$1" && pwd -P)
PASSWORD=$(openssl rand -hex 6)

# --- NAS ---------------------------------------------------------------------------------------
BASE=$(cd "$(mktemp -d /tmp/review-smb.XXXXXX)" && pwd -P)
mkdir -p "$BASE"/{share,private,lock,state,cache,log,pid,ncalrpc}
chmod 755 "$BASE"
chmod 777 "$BASE/share"
ME=$(id -un)
echo "$ME = anna" > "$BASE/users.map"
cat > "$BASE/smb.conf" <<CONF
[global]
   smb ports = 445
   bind interfaces only = yes
   interfaces = lo0 127.0.0.1
   server min protocol = SMB2_10
   smb encrypt = desired
   username map = $BASE/users.map
   map to guest = never
   passdb backend = tdbsam:$BASE/private/passdb.tdb
   private dir = $BASE/private
   lock directory = $BASE/lock
   state directory = $BASE/state
   cache directory = $BASE/cache
   pid directory = $BASE/pid
   ncalrpc dir = $BASE/ncalrpc
   log file = $BASE/log/%m.log
   disable spoolss = yes
   load printers = no
[FRITZ.NAS]
   path = $BASE/share
   read only = no
   valid users = $ME
   force user = $ME
   vfs objects =
   ea support = no
   store dos attributes = no
CONF
printf '%s\n%s\n' "$PASSWORD" "$PASSWORD" | sudo "$SAMBA/bin/smbpasswd" -c "$BASE/smb.conf" -s -a "$ME"
sudo "$SAMBA/sbin/smbd" -D -s "$BASE/smb.conf"
echo "127.0.0.1 fritz.nas" | sudo tee -a /etc/hosts >/dev/null
sleep 3
nc -z fritz.nas 445 || { echo "::error::Samba läuft nicht"; sudo sh -c "cat '$BASE'/log/*"; exit 1; }

# Tempo wie im WLAN an einer FRITZ!Box, sonst wäre die Sicherung in einer Sekunde fertig.
sudo dnctl pipe 1 config bw 20Mbit/s delay 2 queue 100
(cat /etc/pf.conf; echo 'dummynet-anchor "review"'; echo 'anchor "review"') | sudo pfctl -q -f -
echo 'dummynet out quick on lo0 proto tcp from any to any port 445 pipe 1' | sudo pfctl -q -a review -f -
sudo pfctl -q -E || true

# --- iPhone ------------------------------------------------------------------------------------
# iOS 26.2: neuere Simulatoren nehmen den nachgebauten App Store nicht an (siehe tests.yml).
UDID=$(xcrun simctl create "Review-Video" \
  com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-26-2)
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3
# Der Runner zeichnet ohne Grafikkarte: ruhige Übergänge statt ruckelnder Dauer-Animationen.
xcrun simctl spawn "$UDID" defaults write com.apple.Accessibility ReduceMotionEnabled -bool true
xcrun simctl spawn "$UDID" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true
python3 -m venv "$BASE/venv"
"$BASE/venv/bin/pip" -q install pillow
"$BASE/venv/bin/python" "$HERE/make-photos.py" "$BASE/photos"
xcrun simctl addmedia "$UDID" "$BASE"/photos/*.JPG

cd "$ROOT"
BUILD=(-project FotoSync.xcodeproj -scheme ReviewVideo -destination "id=$UDID" -derivedDataPath build
       PICTURENEST_SALE=STORE_BUILD CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=-)
xcodebuild build-for-testing "${BUILD[@]}" | tail -30
test "${PIPESTATUS[0]}" -eq 0

# --- Aufnahme ----------------------------------------------------------------------------------
xcrun simctl io "$UDID" recordVideo --codec h264 --force "$OUT/raw.mov" 2> "$OUT/recorder.log" &
RECORDER=$!
for _ in $(seq 60); do grep -q "Recording started" "$OUT/recorder.log" && break; sleep 0.5; done
python3 -c 'import time; print(time.time())' > "$OUT/recording-start.txt"

status=0
TEST_RUNNER_REVIEW_OUTPUT="$OUT" TEST_RUNNER_REVIEW_PASSWORD="$PASSWORD" \
  xcodebuild test-without-building "${BUILD[@]}" > "$OUT/xcodebuild.log" 2>&1 || status=$?
kill -INT "$RECORDER"
wait "$RECORDER" || true

grep -E "error:|Assertion|passed|failed" "$OUT/xcodebuild.log" | tail -20 || true
(cd "$BASE/share" && find . -type f | sort) > "$OUT/nas-files.txt"
head -60 "$OUT/nas-files.txt"
sudo sh -c "tail -n 40 '$BASE'/log/*" > "$OUT/samba.log" 2>/dev/null || true
sudo pkill -f "$BASE/smb.conf" || true
exit $status
