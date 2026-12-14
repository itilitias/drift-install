#!/bin/sh
# Oppdaterer Drift når du trykker «Oppdater» i panelet (herdet modus, ferdig image).
#
# Panelet har ikke Docker-tilgang i herdet modus, og skal ikke ha det. I stedet legger det en forespørsel i en fil, og denne
# lille tjenesten på serveren (systemd, som root) gjør jobben. Panelet kan bare be om en versjon på formen 1.2.3; alt annet
# (hvor filene hentes fra, hva som kjøres) ligger fast her i skriptet.
#
#   sudo sh /opt/drift/drift-update.sh --install     slår på tjenesten (en gang)
#   sudo sh /opt/drift/drift-update.sh --uninstall   slår den av
#   (--run kjøres av systemd)
# Språk: det panelet ber om (.update/lang), ellers DRIFT_LANG, ellers DEFAULT_LANG i .env, ellers engelsk.
#
# Gjør: henter installasjonsfilene for den nye versjonen, sjekker sjekksummene, tar vare på de gamle filene, setter
# DRIFT_VERSION i .env, henter bildet, starter på nytt og venter på at panelet blir friskt. Blir det ikke det, rulles filene
# og versjonen tilbake. Loggen ligger i <data>/.update/log og vises i panelet.
set -u

DIR="$(cd "$(dirname "$0")" && pwd)"
DATA="${DRIFT_DATA:-/data/odoo-upgrade}"
UPD="$DATA/.update"
BASE="${DRIFT_BASE_URL:-https://raw.githubusercontent.com/itilitias/drift-install/main}"
HEALTH="${DRIFT_HEALTH_URL:-http://127.0.0.1:8090/healthz}"
WAIT="${DRIFT_HEALTH_WAIT:-300}"
FILES="docker-compose.yml docker-compose.hardened.yml docker-compose.caddy.yml docker-compose.release.yml docker-compose.release-proxy.yml drift-update.sh VERSION"
UNIT_DIR="${DRIFT_UNIT_DIR:-/etc/systemd/system}"

# Språk (bare «nb» eller «en» godtas)
L="${DRIFT_LANG:-}"
[ "${1:-}" = --run ] && [ -f "$UPD/lang" ] && L="$(head -c 8 "$UPD/lang" | tr -d ' \r\n')"
case "$L" in nb|en) ;; *) L="$(sed -n 's/^DEFAULT_LANG=//p' "$DIR/.env" 2>/dev/null | tail -1)" ;; esac
case "$L" in nb) ;; *) L=en ;; esac
t() { if [ "$L" = nb ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }   # t "norsk" "english"

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

install_units() {
  [ "$(id -u)" -eq 0 ] || { echo "$(t "Kjør som administrator: sudo sh $0 --install" "Run as administrator: sudo sh $0 --install")" >&2; exit 1; }
  have systemctl || { t 'systemd mangler: oppdatering fra panelet støttes ikke her.' 'systemd is missing: updating from the panel is not supported here.' >&2; echo >&2; exit 1; }
  mkdir -p "$UPD" && chmod 700 "$UPD"
  cat > "$UNIT_DIR/drift-update.service" <<UNIT
[Unit]
Description=Drift: oppdatering bestilt fra panelet

[Service]
Type=oneshot
Environment=DRIFT_DATA=$DATA
ExecStart=/bin/sh $DIR/drift-update.sh --run
UNIT
  cat > "$UNIT_DIR/drift-update.path" <<UNIT
[Unit]
Description=Drift: venter på bestilling om oppdatering fra panelet

[Path]
PathExists=$UPD/request
Unit=drift-update.service

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable --now drift-update.path >/dev/null 2>&1 || { echo "$(t 'Kunne ikke slå på drift-update.path' 'Could not turn on drift-update.path')" >&2; exit 1; }
  printf '1\n' > "$UPD/installed"
  echo "$(t 'Ferdig. Du kan nå oppdatere fra panelet (System → Oppdatering).' 'Done. You can now update from the panel (System → Update).')"
}

uninstall_units() {
  [ "$(id -u)" -eq 0 ] || { echo "$(t 'Kjør som administrator.' 'Run as administrator.')" >&2; exit 1; }
  systemctl disable --now drift-update.path >/dev/null 2>&1 || true
  rm -f "$UNIT_DIR/drift-update.path" "$UNIT_DIR/drift-update.service" "$UPD/installed"
  systemctl daemon-reload 2>/dev/null || true
  echo "$(t 'Oppdatering fra panelet er slått av.' 'Updating from the panel is turned off.')"
}

setenvv() { # setenvv NAVN VERDI  (verdien er alltid validert først)
  if grep -q "^$1=" .env 2>/dev/null; then sed -i "s|^$1=.*|$1=$2|" .env; else printf '%s=%s\n' "$1" "$2" >> .env; fi
}

# Etter en vellykket oppdatering: behold den nye og den forrige versjonen (til tilbakerulling) og alt nyere,
# fjern eldre panelbilder. Bare bilder med versjonsnummer i vårt eget repo røres, aldri «latest» eller andre bilder.
# Feil her stopper aldri oppdateringen, og ved feil/tilbakerulling kjøres dette ikke.
cleanup_images() {
  IMG="${DRIFT_IMAGE:-ghcr.io/itilitias/drift-panel}"
  TAGS="$(docker image ls --format '{{.Tag}}' "$IMG" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -uV)" || return 0
  printf '%s\n' "$TAGS" | grep -qx "$1" || return 0   # den nye versjonen finnes ikke her: rør ingenting
  prev=""; n=0
  # shellcheck disable=SC2086
  for t in $TAGS; do
    [ "$t" = "$1" ] && break
    if [ -n "$prev" ]; then
      if docker rmi "$IMG:$prev" >/dev/null 2>&1; then n=$((n + 1)); else log "$(t "Kunne ikke fjerne gammelt bilde $prev (fortsetter)." "Could not remove the old image $prev (continuing).")"; fi
    fi
    prev="$t"
  done
  [ "$n" -gt 0 ] && log "$(t "Ryddet bort $n gamle panelbilder (beholdt $1${prev:+ og $prev})." "Removed $n old panel images (kept $1${prev:+ and $prev}).")"
  return 0
}

restore() {
  [ -n "${BK:-}" ] && [ -d "$BK" ] || return 1
  for f in $FILES .env; do [ -f "$BK/$f" ] && cp "$BK/$f" "$DIR/$f"; done
  return 0
}

healthy() {
  i=0
  while [ "$i" -lt "$WAIT" ]; do
    curl -fsS --max-time 4 "$HEALTH" >/dev/null 2>&1 && return 0
    i=$((i + 5)); sleep "${DRIFT_SLEEP:-5}"
  done
  return 1
}

fail() {
  log "$(t 'FEIL:' 'ERROR:') $*"
  if restore; then
    log "$(t "Ruller tilbake til forrige versjon ($OLDV)." "Rolling back to the previous version ($OLDV).")"
    if ( cd "$DIR" && docker compose up -d >/dev/null 2>&1 ) && healthy; then
      log "$(t "Tilbakerullet. Panelet kjører $OLDV." "Rolled back. The panel is running $OLDV.")"
    else
      log "$(t "Tilbakerullingen ble ikke bekreftet. Se: cd $DIR && docker compose logs panel" "The rollback was not confirmed. See: cd $DIR && docker compose logs panel")"
    fi
  fi
  echo failed > "$UPD/state"
  exit 1
}

run() {
  [ -f "$UPD/request" ] || exit 0
  VER="$(head -c 64 "$UPD/request" | tr -d ' \r\n')"
  KEY=""; [ -f "$UPD/key" ] && KEY="$(head -c 512 "$UPD/key" | tr -d '\r\n')"
  rm -f "$UPD/request" "$UPD/key"
  : > "$UPD/log"; chmod 600 "$UPD/log"; echo running > "$UPD/state"
  exec >> "$UPD/log" 2>&1
  OLDV=""; BK=""
  case "$VER" in
    [0-9]*.[0-9]*.[0-9]*) case "$VER" in *[!0-9.]*|*..*|.*|*.) fail "$(t 'Ugyldig versjon.' 'Invalid version.')" ;; esac ;;
    *) fail "$(t 'Ugyldig versjon.' 'Invalid version.')" ;;
  esac
  cd "$DIR" || fail "$(t "Fant ikke installasjonsmappen $DIR." "Could not find the installation folder $DIR.")"
  [ -f .env ] || fail "$(t ".env mangler i $DIR." ".env is missing in $DIR.")"
  OLDV="$(grep '^DRIFT_VERSION=' .env | head -1 | cut -d= -f2)"
  log "$(t "Oppdaterer fra ${OLDV:-ukjent} til $VER" "Updating from ${OLDV:-unknown} to $VER")"
  have curl || fail "$(t 'curl mangler.' 'curl is missing.')"
  have docker || fail "$(t 'docker mangler.' 'docker is missing.')"
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  PROTO="--proto =https"; case "$BASE" in file://*) PROTO="" ;; esac
  for f in $FILES SHA256SUMS; do
    # shellcheck disable=SC2086
    curl -fsSL $PROTO --retry 3 -o "$T/$f" "$BASE/$f" || fail "$(t "Kunne ikke hente $f." "Could not fetch $f.")"
  done
  # SHA256SUMS i bundlen dekker også filer vi ikke henter her (install.sh). Vi krever en linje for hver fil
  # vi bruker, og sjekker akkurat dem. Mangler en linje, avbrytes det.
  : > "$T/SUMS.use"
  for f in $FILES; do
    grep -E "^[0-9a-f]{64}  $f\$" "$T/SHA256SUMS" >> "$T/SUMS.use" || fail "$(t "Sjekksummen for $f mangler. Ingenting er endret." "The checksum for $f is missing. Nothing has been changed.")"
  done
  ( cd "$T" && sha256sum -c SUMS.use >/dev/null 2>&1 ) || fail "$(t 'Sjekksummene stemmer ikke. Ingenting er endret.' 'The checksums do not match. Nothing has been changed.')"
  NEW="$(tr -d ' \r\n' < "$T/VERSION")"
  [ "$NEW" = "$VER" ] || fail "$(t "Den publiserte versjonen er $NEW, ikke $VER. Prøv igjen om litt." "The published version is $NEW, not $VER. Try again in a little while.")"
  BK="$DIR/.backup/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$BK" && for f in $FILES .env; do [ -f "$DIR/$f" ] && cp "$DIR/$f" "$BK/$f"; done
  log "$(t "Gamle filer er lagret i $BK" "The old files are saved in $BK")"
  if [ -n "$KEY" ]; then
    printf '%s' "$KEY" | docker login ghcr.io -u lisens --password-stdin >/dev/null 2>&1 || fail "$(t 'Innloggingen mot registeret feilet (er lisensen gyldig?).' 'Login to the registry failed (is the license valid?).')"
  fi
  for f in $FILES; do cp "$T/$f" "$DIR/$f.new" && mv "$DIR/$f.new" "$DIR/$f"; done
  setenvv DRIFT_VERSION "$VER"
  log "$(t 'Laster ned bildene (kan ta noen minutter)' 'Downloading the images (may take a few minutes)')"
  docker compose pull >/dev/null || fail "$(t 'Nedlastingen feilet. Ingenting er endret på det som kjører.' 'The download failed. Nothing has changed in what is running.')"
  log "$(t 'Starter på nytt' 'Restarting')"
  docker compose up -d >/dev/null || fail "$(t 'Kunne ikke starte tjenestene.' 'Could not start the services.')"
  log "$(t 'Venter på at panelet blir friskt' 'Waiting for the panel to become healthy')"
  healthy || fail "$(t "Panelet ble ikke friskt innen $((WAIT / 60)) minutter." "The panel did not become healthy within $((WAIT / 60)) minutes.")"
  cleanup_images "$VER"
  log "$(t "FERDIG: panelet kjører nå $VER" "DONE: the panel is now running $VER")"
  echo ok > "$UPD/state"
}

case "${1:-}" in
  --install) install_units ;;
  --uninstall) uninstall_units ;;
  --run) run ;;
  *) echo "$(t 'Bruk' 'Usage'): sh drift-update.sh --install | --uninstall" >&2; exit 2 ;;
esac
