#!/bin/sh
# Fjerner Drift Panel for Odoo Community fra serveren. / Removes Drift Panel from the server.
#
#   Standard: stopper og fjerner panelet, databasen og instansene, men BEHOLDER alle data (backuper, filer, panelets database).
#   --purge:  sletter også alle data og mappen med .env. Kan ikke angres. Ta backup først.
#
# Kjør fra mappen du installerte fra (der install.sh ligger):
#   sudo sh uninstall.sh
#   sudo sh uninstall.sh --purge
#
# Valg (miljøvariabler): DRIFT_DATA (datamappen, standard /data/odoo-upgrade), OUP_YES=1 (ikke spør; --purge krever likevel at du
#   skriver SLETT), OUP_CONFIRM=SLETT (bekreftelse for --purge uten terminal), DRIFT_LANG=nb eller en.

set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
L="${DRIFT_LANG:-}"
case "$L" in nb|en) ;; *) L="$(sed -n 's/^DEFAULT_LANG=//p' "$HERE/.env" 2>/dev/null | tail -1)" ;; esac
case "$L" in nb|en) ;; *) L=en ;; esac
T() { if [ "$L" = nb ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }
say()  { printf '%s\n' "$*"; }
die()  { printf '%s %s\n%s\n' "$(T FEIL ERROR):" "$*" "$(T "Ingenting er slettet med mindre skriptet sa at det var ferdig." "Nothing is deleted unless the script said it was done.")" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

PURGE=0
for a in "$@"; do
  case "$a" in
    --purge) PURGE=1 ;;
    -h|--help) sed -n 2,12p "$0"; exit 0 ;;
    *) die "$(T "Ukjent valg: $a (bruk --purge eller ingenting)." "Unknown option: $a (use --purge or nothing).")" ;;
  esac
done

[ "$(uname -s)" = Linux ] || die "$(T "Dette skriptet er for Linux-servere." "This script is for Linux servers.")"
[ "$(id -u)" -eq 0 ] || die "$(T "Kjør som administrator: sudo sh uninstall.sh" "Run as administrator: sudo sh uninstall.sh")"
[ -f "$HERE/docker-compose.yml" ] || die "$(T "Fant ikke docker-compose.yml her ($HERE). Kjør skriptet fra mappen du installerte fra." "Could not find docker-compose.yml here ($HERE). Run the script from the folder you installed from.")"
have docker || die "$(T "Docker finnes ikke på denne maskinen, så det er ingenting å fjerne her." "Docker is not installed on this machine, so there is nothing to remove here.")"
docker info >/dev/null 2>&1 || die "$(T "Docker svarer ikke. Start Docker og prøv igjen." "Docker is not responding. Start Docker and try again.")"

DATA="${DRIFT_DATA:-/data/odoo-upgrade}"
case "$DATA" in
  /data/*) ;;
  *) die "$(T "Datamappen må ligge under /data/ ($DATA). Sett DRIFT_DATA riktig." "The data folder must be under /data/ ($DATA). Set DRIFT_DATA correctly.")" ;;
esac
case "$DATA" in *..*|*" "*|/data/|/data) die "$(T "Nektet: $DATA er ikke en datamappe for panelet." "Refused: $DATA is not a data folder for the panel.")" ;; esac
case "$HERE" in
  /|/bin|/boot|/dev|/etc|/home|/lib|/opt|/root|/sbin|/usr|/var) die "$(T "Nektet: $HERE er ikke en panelmappe." "Refused: $HERE is not a panel folder.")" ;;
esac

PROJ="$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' "$HERE/.env" 2>/dev/null | tail -1)"
[ -n "$PROJ" ] || PROJ="$(basename "$HERE" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9_-')"
compose() { ( cd "$HERE" && docker compose -p "$PROJ" "$@" ); }
has_tty() { ( : < /dev/tty ) 2>/dev/null; }
ask_yes() {  # Enter betyr ja. Uten terminal og uten OUP_YES regnes det som nei.
  [ "${OUP_YES:-0}" = "1" ] && return 0
  has_tty || return 1
  printf '%s [%s/n] ' "$1" "$(T J Y)" > /dev/tty
  read -r ans < /dev/tty || ans=""
  case "$ans" in n|N|nei|Nei|no|No) return 1 ;; *) return 0 ;; esac
}
count() { [ -n "$1" ] && printf '%s\n' "$1" | wc -l | tr -d ' ' || echo 0; }

say ""
say "$(T "Denne avinstallasjonen har 3 steg: se hva som finnes, bekrefte, og fjerne." "This uninstall has 3 steps: see what is there, confirm, and remove.")"
say "$(T "Du blir spurt før noe fjernes. Standard fjerner programmene, men beholder dataene dine." "You are asked before anything is removed. By default the programs are removed, but your data is kept.")"

# ---------------------------------------------------------------- 1. hva finnes (bare det som hører til panelet)
say ""
say "$(T "Steg 1 av 3: Se hva som finnes" "Step 1 of 3: See what is there")"
PROJ_CONTS="$(docker ps -a --filter "label=com.docker.compose.project=$PROJ" --format '{{.Names}}')"
INST_CONTS="$(docker ps -a --filter label=oup.instance --format '{{.Names}}')"
IMAGES="$(docker images --filter 'reference=oup-odoo' --format '{{.Repository}}:{{.Tag}}')"
INST_VOLS="$(docker volume ls --filter label=oup.instance --format '{{.Name}}')"
PROJ_VOLS="$(docker volume ls --filter "label=com.docker.compose.project=$PROJ" --format '{{.Name}}')"
OUP_VOLS="$(docker volume ls --format '{{.Name}}' | grep -E '^oup-(dockersock|proxy-state)$' || true)"
N_PC="$(count "$PROJ_CONTS")"; N_IC="$(count "$INST_CONTS")"; N_IM="$(count "$IMAGES")"
N_V="$(count "$(printf '%s\n%s\n%s\n' "$INST_VOLS" "$PROJ_VOLS" "$OUP_VOLS" | sed '/^$/d' | sort -u)")"
HAVE_UNIT=0; [ -f /etc/systemd/system/drift-update.path ] && HAVE_UNIT=1

# ---------------------------------------------------------------- 2. bekreft
say ""
say "$(T "Steg 2 av 3: Bekrefte hva som fjernes" "Step 2 of 3: Confirm what will be removed")"
say "$(T "Dette fjernes:" "This will be removed:")"
say "  - $(T "$N_PC containere fra panelpakken (panel, database, Caddy, proxy, tunnel)" "$N_PC containers from the panel package (panel, database, Caddy, proxy, tunnel)")"
say "  - $(T "$N_IC instans-containere som panelet har laget (Odoo-instansene dine)" "$N_IC instance containers created by the panel (your Odoo instances)")"
say "  - $(T "$N_IM Odoo-bilder som panelet har bygget, og bildene til panelpakken" "$N_IM Odoo images built by the panel, and the panel package images")"
[ "$HAVE_UNIT" = 0 ] || say "  - $(T "Oppdateringstjenesten drift-update (systemd)" "The drift-update service (systemd)")"
if [ "$PURGE" = 1 ]; then
  say "  - $(T "ALLE DATA: $N_V Docker-volumer (panelets database og instansenes data)" "ALL DATA: $N_V Docker volumes (the panel database and the instances' data)")"
  say "  - $(T "Datamappen $DATA (backuper, filer, git)" "The data folder $DATA (backups, files, git)")"
  say "  - $(T "Mappen $HERE (inkludert .env)" "The folder $HERE (including .env)")"
  say ""
  say "$(T "Dette kan ikke angres. Har du tatt backup av det du vil beholde?" "This cannot be undone. Have you backed up what you want to keep?")"
  if has_tty; then
    printf '%s ' "$(T "Skriv SLETT for å bekrefte:" "Type SLETT to confirm:")" > /dev/tty
    read -r CONFIRM < /dev/tty || CONFIRM=""
  else
    CONFIRM="${OUP_CONFIRM:-}"
  fi
  [ "$CONFIRM" = "SLETT" ] || die "$(T "Ikke bekreftet." "Not confirmed.")"
else
  say "  - $(T "Dataene beholdes ($N_V volumer og $DATA). Kjør med --purge for å slette dem også." "The data is kept ($N_V volumes and $DATA). Run with --purge to delete it too.")"
  ask_yes "$(T "Fortsette?" "Continue?")" || die "$(T "Avbrutt. Ingenting er endret." "Cancelled. Nothing was changed.")"
fi

# ---------------------------------------------------------------- 3. fjern
say ""
say "$(T "Steg 3 av 3: Fjerne panelet" "Step 3 of 3: Removing the panel")"
if [ -n "$PROJ_CONTS" ]; then
  say ""
  if ask_yes "$(T "Frigjøre lisensnøkkelen først? Da kan du bruke den på en annen server (anbefalt)." "Release the license key first? Then you can use it on another server (recommended).")"; then
    PANEL_ID="$(docker ps --filter "label=com.docker.compose.project=$PROJ" --filter 'label=com.docker.compose.service=panel' -q 2>/dev/null | head -1)"
    if [ -z "$PANEL_ID" ]; then
      say "  $(T "Panelet kjører ikke, så nøkkelen ble ikke frigjort. Bruk «Bruk nøkkelen her» i det nye panelet." "The panel is not running, so the key was not released. Use \"Use the key here\" in the new panel.")"
    else
      OUT="$(docker exec "$PANEL_ID" python -c "from app import license as l; print(l.release() or 'OK')" 2>&1 | tail -1)" || OUT=""
      case "$OUT" in
        OK) say "  $(T "Lisensnøkkelen er frigjort." "The license key has been released.")" ;;
        "Ingen nøkkel"*) say "  $(T "Det var ikke lagt inn noen lisensnøkkel." "No license key had been entered.")" ;;
        *) say "  $(T "Kunne ikke frigjøre nøkkelen ($OUT). Bruk «Bruk nøkkelen her» i det nye panelet." "Could not release the key ($OUT). Use \"Use the key here\" in the new panel.")" ;;
      esac
    fi
  fi
fi

if [ "$HAVE_UNIT" = 1 ]; then
  say "$(T "Slår av oppdateringstjenesten ..." "Turning off the update service ...")"
  systemctl disable --now drift-update.path >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/drift-update.path /etc/systemd/system/drift-update.service
  systemctl daemon-reload 2>/dev/null || true
fi
if [ -n "$INST_CONTS" ]; then
  say "$(T "Fjerner instanser ..." "Removing instances ...")"
  # shellcheck disable=SC2086
  docker rm -f $INST_CONTS >/dev/null 2>&1 || true
fi
say "$(T "Stopper og fjerner panelpakken ..." "Stopping and removing the panel package ...")"
if [ "$PURGE" = 1 ]; then
  COMPOSE_PROFILES="*" compose down --remove-orphans --rmi all --volumes 2>&1 | sed 's/^/  /' || true
else
  COMPOSE_PROFILES="*" compose down --remove-orphans --rmi all 2>&1 | sed 's/^/  /' || true
fi
if [ -n "$PROJ_CONTS" ]; then
  # shellcheck disable=SC2086
  docker rm -f $PROJ_CONTS >/dev/null 2>&1 || true
fi
if [ -n "$IMAGES" ]; then
  # shellcheck disable=SC2086
  docker rmi -f $IMAGES >/dev/null 2>&1 || true
fi
if [ "$PURGE" = 1 ]; then
  say "$(T "Sletter data ..." "Deleting data ...")"
  # shellcheck disable=SC2086
  [ -z "$INST_VOLS" ] || docker volume rm -f $INST_VOLS >/dev/null 2>&1 || true
  # shellcheck disable=SC2086
  [ -z "$PROJ_VOLS" ] || docker volume rm -f $PROJ_VOLS >/dev/null 2>&1 || true
  # shellcheck disable=SC2086
  [ -z "$OUP_VOLS" ] || docker volume rm -f $OUP_VOLS >/dev/null 2>&1 || true
  rm -rf "$DATA"
  # Mappen slettes bare hvis den ser ut som panelets mappe
  if [ -f "$HERE/docker-compose.yml" ] && [ -f "$HERE/install.sh" ]; then
    cd / && rm -rf "$HERE"
  fi
fi

say ""
say "$(T "Ferdig." "Done.")"
if [ "$PURGE" != 1 ]; then
  say "$(T "Dataene er beholdt. Installerer du på nytt, tas de i bruk igjen (ta vare på .env, den har databasepassordet)." "The data is kept. If you reinstall, it is picked up again (keep .env, it has the database password).")"
fi
say "$(T "Dette gjør du selv, om du brukte det:" "Do these yourself, if you used them:")"
say "  - $(T "Koble fra Microsoft 365: fjern «Drift Panel» på myaccount.microsoft.com → «Apper du har gitt tilgang»." "Disconnect Microsoft 365: remove \"Drift Panel\" at myaccount.microsoft.com → \"Apps you have given access\".")"
say "  - $(T "Fjern tunnelen og vertsnavnet i Cloudflare Zero Trust, og DNS-postene for domenet." "Remove the tunnel and hostname in Cloudflare Zero Trust, and the DNS records for the domain.")"
say "  - $(T "Si opp abonnementet hvis det er betalt, og slett backuper i skyen (Backblaze eller tilsvarende)." "Cancel the subscription if it is paid, and delete cloud backups (Backblaze or similar).")"
say "  - $(T "Docker selv er ikke fjernet." "Docker itself is not removed.")"
