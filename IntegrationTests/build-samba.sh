#!/usr/bin/env bash
# Baut einen schlanken Samba-Server für die Integrationstests nach $1 (macOS, GitHub-Runner).
#
# Bewusst ohne «brew install samba»: Homebrew liefert für Intel-Macs keine fertigen Pakete mehr
# und baut dann über 20 Abhängigkeiten mit (Python, CMake, OpenSSL ...). Das dauerte über eine
# Stunde und hing am Server git.openldap.org (lmdb). Hier kommen talloc, tdb, tevent, ldb und popt
# aus dem Samba-Archiv selbst, GnuTLS und Kerberos sind auf dem Runner schon installiert.
#
# Aufruf: build-samba.sh <Zielordner> [fetch|configure|make]
# Ohne Schritt läuft alles. In der CI sind es einzelne Schritte mit eigenem Zeitlimit: Bricht die
# Verbindung zum Runner ab, gibt es keine Logs, aber man sieht noch, welcher Schritt hing.
set -euo pipefail

PREFIX=${1:?Zielordner fehlt}
STAGE=${2:-all}
WORK=${SAMBA_WORK:-${TMPDIR:-/tmp}/fotonest-samba-build}

# Aus dem Zwischenspeicher wiederhergestellt und lauffähig? Dann ist nichts zu tun.
if [ -x "$PREFIX/bin/smbpasswd" ] && "$PREFIX/sbin/smbd" --version; then
  echo "Samba ist schon gebaut"
  exit 0
fi

VERSION=4.25.4

# Lädt $2 nach $1 und prüft die SHA-256-Summe $3.
fetch() {
  curl -fsSL --retry 4 --retry-all-errors --connect-timeout 20 --max-time 600 -o "$1" "$2" \
    && echo "$3  $1" | shasum -a 256 -c -
}

fetch_sources() {
  rm -rf "$WORK"
  mkdir -p "$WORK/src"
  fetch "$WORK/samba.tar.gz" "https://download.samba.org/pub/samba/stable/samba-$VERSION.tar.gz" \
      1a9e4545100e412e5404879689e07be8d9ded2b9675745984dbe115ec3e61355 \
    || fetch "$WORK/samba.tar.gz" "https://gitlab.com/samba-team/samba/-/archive/samba-$VERSION/samba-samba-$VERSION.tar.gz" \
      f62a6742b9bd124db3e46fec3252a17b0b8ba2b922a1456bae679bfdc36a5164 \
    || { echo "::error::Samba-Quelltext nicht ladbar"; exit 1; }
  # Damit die Bibliotheken unter macOS nach der Installation gefunden werden (Samba-MR 4729).
  fetch "$WORK/rpath.diff" "https://gitlab.com/samba-team/samba/-/commit/0da9389015101a855f4230a340165347f3f7b99c.diff" \
      089018252c79648a6e8227b5e05c2c859a211a60f1b30b0333606256e1e7f68d \
    || { echo "::error::Samba-Patch nicht ladbar"; exit 1; }
  tar xzf "$WORK/samba.tar.gz" -C "$WORK/src" --strip-components=1
  cd "$WORK/src"
  patch -p1 < "$WORK/rpath.diff"
}

configure_samba() {
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_INSTALL_CLEANUP=1 \
         HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1
  # Das Bison von macOS (2.3) ist für Samba zu alt (Homebrew hat ein fertiges Paket), und dem
  # Readline von macOS (libedit) fehlen Funktionen.
  for formula in gnutls krb5 pkgconf readline bison; do
    brew list --versions "$formula" || brew install "$formula" || { sleep 30; brew install "$formula"; }
  done
  KRB5=$(brew --prefix krb5)
  export PATH="$(brew --prefix bison)/bin:$KRB5/bin:$PATH"
  export PKG_CONFIG_PATH="$KRB5/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
  bison --version | head -1
  READLINE=$(brew --prefix readline)
  export PERL=/usr/bin/perl CPPFLAGS="-I$READLINE/include" \
         LDFLAGS="-L$READLINE/lib -Wl,-dead_strip_dylibs"
  cd "$WORK/src"
  ./configure --prefix="$PREFIX" \
    --bundled-libraries=talloc,tdb,tevent,ldb,popt,cmocka \
    --with-system-mitkrb5 --with-shared-modules='!vfs_snapper' \
    --disable-python --without-ad-dc --without-ads --without-ldap --without-ldb-lmdb \
    --without-winbind --without-acl-support --without-libarchive --without-json --without-pam \
    --without-regedit --without-syslog --without-utmp --without-gettext --disable-cephfs \
    --disable-cups --disable-iprint --disable-glusterfs --disable-avahi --disable-spotlight \
    < /dev/null
}

make_samba() {
  cd "$WORK/src"
  # Ein Kern bleibt frei und der Bau läuft mit niedriger Priorität, damit der Runner-Dienst
  # die Verbindung zu GitHub halten kann.
  local jobs=$(($(getconf _NPROCESSORS_ONLN) - 1))
  if [ "$jobs" -lt 1 ]; then jobs=1; fi
  rm -rf "$PREFIX"
  if ! nice -n 10 make -j"$jobs" < /dev/null; then
    # Rest trotzdem bauen, damit das Log alle Fehler auf einmal zeigt.
    echo "::group::Weitere Fehler"
    PYTHONHASHSEED=1 WAF_MAKE=1 nice -n 10 python3 ./buildtools/bin/waf build -k -j"$jobs" < /dev/null || true
    echo "::endgroup::"
    echo "::error::Samba liess sich nicht bauen"
    exit 1
  fi
  nice -n 10 make install < /dev/null
  "$PREFIX/sbin/smbd" --version
  rm -rf "$WORK"
}

case "$STAGE" in
  fetch) fetch_sources ;;
  configure) configure_samba ;;
  make) make_samba ;;
  all) fetch_sources; configure_samba; make_samba ;;
  *) echo "Unbekannter Schritt: $STAGE"; exit 2 ;;
esac
