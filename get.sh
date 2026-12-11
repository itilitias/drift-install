#!/bin/sh
# Installerer ITILITI Drift med én kommando på en ny Linux-server (Ubuntu/Debian anbefalt):
#
#   curl -fsSL https://raw.githubusercontent.com/itilitias/drift-install/main/get.sh | sudo sh
#
# Vil du lese skriptet først (anbefalt): last det ned, les det, og kjør det:
#   curl -fsSLO https://raw.githubusercontent.com/itilitias/drift-install/main/get.sh && less get.sh && sudo sh get.sh
#
# Skriptet laster ned installasjonsfilene til /opt/drift, sjekker sjekksummene, og kjører install.sh. Selve panelet hentes som
# ferdig image; du trenger ikke git, GitHub-konto eller nøkkel. Kjør det samme på nytt for å oppdatere (.env beholdes).
# Valg sendes videre til install.sh: for eksempel  sudo sh get.sh --domain drift.eksempel.no --email deg@eksempel.no
# Egen mappe: DRIFT_DIR=/srv/drift   Annen kilde (test): DRIFT_BASE_URL=https://...
set -eu

BASE="${DRIFT_BASE_URL:-https://raw.githubusercontent.com/itilitias/drift-install/main}"
DIR="${DRIFT_DIR:-/opt/drift}"
FILES="install.sh docker-compose.yml docker-compose.hardened.yml docker-compose.caddy.yml docker-compose.release.yml docker-compose.release-proxy.yml drift-update.sh VERSION"

die() { printf 'FEIL: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

[ "$(uname -s)" = Linux ] || die "Dette skriptet er for Linux."
[ "$(id -u)" -eq 0 ] || die "Kjør som administrator: ... | sudo sh"
case "$DIR" in /*) ;; *) die "DRIFT_DIR må være en absolutt sti." ;; esac
if ! have curl; then
  have apt-get || die "curl mangler. Installer curl og prøv igjen."
  apt-get update -qq && apt-get install -y -qq curl || die "Kunne ikke installere curl."
fi
have sha256sum || die "sha256sum mangler (pakken coreutils)."

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
printf 'Laster ned installasjonsfilene fra %s ...\n' "$BASE"
for f in $FILES SHA256SUMS; do
  curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$TMP/$f" "$BASE/$f" || die "Kunne ikke hente $f fra $BASE."
done
( cd "$TMP" && sha256sum -c SHA256SUMS >/dev/null 2>&1 ) || die "Sjekksummene stemmer ikke. Filene er ikke endret, men noe er galt med nedlastingen: prøv igjen."

mkdir -p "$DIR"
for f in $FILES; do
  cp "$TMP/$f" "$DIR/$f.new" && mv "$DIR/$f.new" "$DIR/$f"
done
chmod 755 "$DIR/install.sh" "$DIR/drift-update.sh"
cd "$DIR"
exec sh ./install.sh "$@"
