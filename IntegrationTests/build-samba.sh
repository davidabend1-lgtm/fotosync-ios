#!/usr/bin/env bash
# Baut einen schlanken Samba-Server für die Integrationstests nach $1 (macOS, GitHub-Runner).
#
# Bewusst ohne «brew install samba»: Homebrew liefert für Intel-Macs keine fertigen Pakete mehr
# und baut dann über 20 Abhängigkeiten mit (Python, CMake, OpenSSL ...). Das dauerte über eine
# Stunde und hing am Server git.openldap.org (lmdb). Hier kommen talloc, tdb, tevent, ldb und popt
# aus dem Samba-Archiv selbst, GnuTLS und Kerberos sind auf dem Runner schon installiert.
set -euo pipefail

PREFIX=${1:?Zielordner fehlt}

# Aus dem Zwischenspeicher wiederhergestellt und lauffähig? Dann ist nichts zu tun.
if [ -x "$PREFIX/bin/smbpasswd" ] && "$PREFIX/sbin/smbd" --version; then
  echo "Samba ist schon gebaut"
  exit 0
fi

VERSION=4.25.4
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Lädt $2 nach $1 und prüft die SHA-256-Summe $3.
fetch() {
  curl -fsSL --retry 4 --retry-all-errors --connect-timeout 20 --max-time 600 -o "$1" "$2" \
    && echo "$3  $1" | shasum -a 256 -c -
}

fetch "$WORK/samba.tar.gz" "https://download.samba.org/pub/samba/stable/samba-$VERSION.tar.gz" \
    1a9e4545100e412e5404879689e07be8d9ded2b9675745984dbe115ec3e61355 \
  || fetch "$WORK/samba.tar.gz" "https://gitlab.com/samba-team/samba/-/archive/samba-$VERSION/samba-samba-$VERSION.tar.gz" \
    f62a6742b9bd124db3e46fec3252a17b0b8ba2b922a1456bae679bfdc36a5164 \
  || { echo "::error::Samba-Quelltext nicht ladbar"; exit 1; }
# Damit die Bibliotheken unter macOS nach der Installation gefunden werden (Samba-MR 4729).
fetch "$WORK/rpath.diff" "https://gitlab.com/samba-team/samba/-/commit/0da9389015101a855f4230a340165347f3f7b99c.diff" \
    089018252c79648a6e8227b5e05c2c859a211a60f1b30b0333606256e1e7f68d \
  || { echo "::error::Samba-Patch nicht ladbar"; exit 1; }

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1
for formula in gnutls krb5 pkgconf; do
  brew list --versions "$formula" || brew install "$formula"
done
KRB5=$(brew --prefix krb5)
export PATH="$KRB5/bin:$PATH" PKG_CONFIG_PATH="$KRB5/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
export PERL=/usr/bin/perl LDFLAGS="-Wl,-dead_strip_dylibs"

mkdir "$WORK/src"
tar xzf "$WORK/samba.tar.gz" -C "$WORK/src" --strip-components=1
cd "$WORK/src"
patch -p1 < "$WORK/rpath.diff"

rm -rf "$PREFIX"
./configure --prefix="$PREFIX" \
  --bundled-libraries=talloc,tdb,tevent,ldb,popt,cmocka \
  --with-system-mitkrb5 --with-shared-modules='!vfs_snapper' \
  --disable-python --without-ad-dc --without-ads --without-ldap --without-ldb-lmdb \
  --without-winbind --without-acl-support --without-libarchive --without-json --without-pam \
  --without-regedit --without-syslog --without-utmp --without-gettext --disable-cephfs \
  --disable-cups --disable-iprint --disable-glusterfs --disable-avahi --disable-spotlight \
  > "$WORK/configure.log" 2>&1 \
  || { echo "::error::Samba: configure gescheitert"; tail -n 60 "$WORK/configure.log"; exit 1; }
make -j"$(getconf _NPROCESSORS_ONLN)" > "$WORK/make.log" 2>&1 \
  || { echo "::error::Samba: make gescheitert"; grep -n "error:" "$WORK/make.log" | head -40; tail -n 60 "$WORK/make.log"; exit 1; }
make install > "$WORK/install.log" 2>&1 \
  || { echo "::error::Samba: make install gescheitert"; tail -n 60 "$WORK/install.log"; exit 1; }
"$PREFIX/sbin/smbd" --version
