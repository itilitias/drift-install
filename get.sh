#!/bin/sh
# Installerer Drift Panel for Odoo Community med én kommando på en ny Linux-server (Ubuntu/Debian anbefalt):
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
# Språk: legg til  --lang nb  (norsk) eller  --lang en  (engelsk, standard). Valget følger med til install.sh og panelet.
set -eu

BASE="${DRIFT_BASE_URL:-https://raw.githubusercontent.com/itilitias/drift-install/main}"
DIR="${DRIFT_DIR:-/opt/drift}"
FILES="install.sh uninstall.sh docker-compose.yml docker-compose.hardened.yml docker-compose.caddy.yml docker-compose.release.yml docker-compose.release-proxy.yml drift-update.sh VERSION IMAGE_DIGEST"
# Offentlig nøkkel utgivelser er signert med.
SIGN_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPMwm9UdOceINoSLpU27DZ+O/0mxLCQz5+oyJijDvVXj"

# Språk: --lang nb|en, ellers DRIFT_LANG, ellers DEFAULT_LANG i en .env fra før, ellers engelsk.
L="" prev="" GIVEN=0
for a in "$@"; do if [ "$prev" = --lang ]; then L="$a"; GIVEN=1; fi; prev="$a"; done
if [ "$GIVEN" = 1 ] && [ -z "$L" ]; then printf 'Unknown language / Ukjent språk: (empty) (use nb or en)\n' >&2; exit 1; fi
[ -n "$L" ] || L="${DRIFT_LANG:-}"
LANG_EXPLICIT="$L"      # bare et uttrykkelig valg (--lang eller DRIFT_LANG) sendes videre og skrives i .env
[ -n "$L" ] || L="$(sed -n 's/^DEFAULT_LANG=//p' "$DIR/.env" 2>/dev/null | tail -1)"
case "$L" in nb|en) ;; "") L=en ;; *) printf 'Unknown language / Ukjent språk: %s (use nb or en)\n' "$L" >&2; exit 1 ;; esac
t() { if [ "$L" = nb ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }   # t "norsk" "english"

die() { printf '%s %s\n' "$(t 'FEIL:' 'ERROR:')" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

[ "$(uname -s)" = Linux ] || die "$(t 'Dette skriptet er for Linux.' 'This script is for Linux.')"
[ "$(id -u)" -eq 0 ] || die "$(t 'Kjør som administrator: ... | sudo sh' 'Run as administrator: ... | sudo sh')"
case "$DIR" in /*) ;; *) die "$(t 'DRIFT_DIR må være en absolutt sti.' 'DRIFT_DIR must be an absolute path.')" ;; esac
if ! have curl; then
  have apt-get || die "$(t 'curl mangler. Installer curl og prøv igjen.' 'curl is missing. Install curl and try again.')"
  apt-get update -qq && apt-get install -y -qq curl || die "$(t 'Kunne ikke installere curl.' 'Could not install curl.')"
fi
have sha256sum || die "$(t 'sha256sum mangler (pakken coreutils).' 'sha256sum is missing (the coreutils package).')"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
printf '%s %s ...\n' "$(t 'Laster ned installasjonsfilene fra' 'Downloading the installation files from')" "$BASE"
for f in $FILES SHA256SUMS; do
  curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$TMP/$f" "$BASE/$f" || die "$(t "Kunne ikke hente $f fra $BASE." "Could not fetch $f from $BASE.")"
done
if [ -n "$SIGN_KEY" ]; then
  if ! have ssh-keygen; then
    have apt-get && apt-get update -qq && apt-get install -y -qq openssh-client || die "$(t 'ssh-keygen mangler (pakken openssh-client).' 'ssh-keygen is missing (the openssh-client package).')"
  fi
  curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$TMP/SHA256SUMS.sig" "$BASE/SHA256SUMS.sig" || die "$(t 'Denne versjonen er ikke signert ennå. Prøv igjen senere.' 'This version is not signed yet. Try again later.')"
  printf 'drift-release %s\n' "$SIGN_KEY" > "$TMP/signers"
  ssh-keygen -Y verify -f "$TMP/signers" -I drift-release -n drift-release -s "$TMP/SHA256SUMS.sig" < "$TMP/SHA256SUMS" >/dev/null 2>&1 \
    || die "$(t 'Signaturen stemmer ikke. Ingenting er installert. Prøv igjen om litt.' 'The signature does not match. Nothing has been installed. Try again in a little while.')"
fi
for f in $FILES; do
  grep -qE "^[0-9a-f]{64}  $f\$" "$TMP/SHA256SUMS" || die "$(t "Sjekksummen for $f mangler." "The checksum for $f is missing.")"
done
( cd "$TMP" && sha256sum -c SHA256SUMS >/dev/null 2>&1 ) || die "$(t 'Sjekksummene stemmer ikke. Filene er ikke endret, men noe er galt med nedlastingen: prøv igjen.' 'The checksums do not match. The files have not been changed, but something is wrong with the download: try again.')"

mkdir -p "$DIR"
for f in $FILES; do
  cp "$TMP/$f" "$DIR/$f.new" && mv "$DIR/$f.new" "$DIR/$f"
done
chmod 755 "$DIR/install.sh" "$DIR/uninstall.sh" "$DIR/drift-update.sh"
cd "$DIR"
if [ -n "$LANG_EXPLICIT" ]; then exec sh ./install.sh --lang "$LANG_EXPLICIT" "$@"; fi
exec sh ./install.sh "$@"
