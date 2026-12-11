#!/bin/sh
# Installerer ITILITI Drift på en Linux-server (Ubuntu/Debian anbefalt). Kjør fra mappen du har klonet repoet til:
#
#   sudo ./install.sh
#
# Skriptet får bare systemet opp (Docker, panel, database, Caddy, herdet Docker-proxy). Alt annet (administrator,
# tofaktor, domene og HTTPS, e-post, backup) setter du opp i veiviseren i panelet etterpå. Første gang nås veiviseren
# gjennom en SSH-tunnel, så oppsettskoden og passordet aldri sendes ukryptert over nettet.
#
# Valg (alle valgfrie):
#   --domain D     legg inn domenet allerede nå i stedet for i veiviseren (må peke på denne serverens IP)
#   --email E      e-post for Let's Encrypt (sammen med --domain)
#   --direct       gi panelet selve docker.sock i stedet for den herdede proxyen (som Coolify). Ikke anbefalt.
#   --test         kjør live-testen (tools/live_test.py) når panelet er oppe (krever PANEL_PASSWORD i .env)
#   --dry-run      lag .env og vis hva som ville skjedd, men ikke installer eller start noe
#   --yes          ikke spør
# Kjør den på nytt for å oppdatere: .env og passordene dine beholdes.

set -eu
umask 077   # .env med passord er bare lesbar for eieren

say()  { printf '%s\n' "$*"; }
warn() { printf 'OBS: %s\n' "$*" >&2; }
die()  { printf 'FEIL: %s\nDu kan trygt kjøre kommandoen på nytt.\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

DOMAIN="" EMAIL="" DIRECT=0 RUN_TEST=0 DRY=0 YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --domain) [ $# -ge 2 ] || die "--domain mangler verdi"; DOMAIN="$2"; shift ;;
    --email)  [ $# -ge 2 ] || die "--email mangler verdi"; EMAIL="$2"; shift ;;
    --direct) DIRECT=1 ;;
    --test)   RUN_TEST=1 ;;
    --dry-run) DRY=1 ;;
    --yes|-y) YES=1 ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) die "Ukjent valg: $1 (se --help)" ;;
  esac
  shift
done

cd "$(dirname "$0")"
# Ferdigbygd installasjon (hentet med get.sh): ingen kildekode i mappen, så panelet hentes som image i stedet for å bygges.
RELEASE=0
if [ -f docker-compose.release.yml ] && [ ! -f panel/Dockerfile ]; then RELEASE=1; fi
[ -f docker-compose.yml ] && [ -f docker-compose.hardened.yml ] || die "Kjør skriptet fra mappen der docker-compose.yml ligger."

ask() {  # ask "spørsmål" standardsvar: skriver svaret; uten terminal eller med --yes brukes standardsvaret
  if [ "$YES" = 1 ] || [ ! -r /dev/tty ]; then printf '%s' "$2"; return; fi
  printf '%s [%s] ' "$1" "$2" > /dev/tty
  read -r a < /dev/tty || a=""
  printf '%s' "${a:-$2}"
}

# ---------------------------------------------------------------- sjekker
[ "$(uname -s)" = Linux ] || die "Dette skriptet er for Linux."
[ "$DRY" = 1 ] || [ "$(id -u)" -eq 0 ] || die "Kjør som administrator: sudo ./install.sh"
case "$(uname -m)" in x86_64|amd64|aarch64|arm64) ;; *) die "Maskintypen $(uname -m) støttes ikke (trenger 64-bit x86 eller ARM).";; esac
if [ -r /etc/os-release ]; then
  . /etc/os-release
  case "${ID:-}${ID_LIKE:-}" in *debian*|*ubuntu*) ;; *) warn "Testet på Ubuntu/Debian. Du kjører ${PRETTY_NAME:-ukjent}. Systemstatus viser oppdateringer via apt, så det kan mangle på andre systemer." ;; esac
fi
MEM_GB=$(( $(awk '/MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || echo 0) / 1048576 ))
[ "$MEM_GB" -ge 3 ] || warn "Serveren har bare ca. $MEM_GB GB minne. Anbefalt: minst 8 GB for flere instanser (4 GB virker for én liten)."

# Domene (valgfritt her; ellers settes det i veiviseren)
if [ -n "$DOMAIN" ]; then
  case "$DOMAIN" in
    *[!a-zA-Z0-9.-]*|.*|*.|*..*|-*) die "«$DOMAIN» ser ikke ut som et gyldig domene." ;;
    *.*) ;;
    *) die "«$DOMAIN» ser ikke ut som et gyldig domene (mangler punktum)." ;;
  esac
  case "$EMAIL" in ""|*@*.*) ;; *) die "«$EMAIL» ser ikke ut som en e-postadresse." ;; esac
  # Sjekk at domenet peker hit (bare en advarsel: DNS kan være under endring)
  if have getent && have ip; then
    DNS_IP="$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk '{print $1; exit}')"
    if [ -z "$DNS_IP" ]; then
      warn "Fant ingen DNS-oppføring for $DOMAIN ennå. Lag en A-record som peker på serverens IP, ellers får ikke Caddy sertifikat."
    elif ! ip -4 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | grep -qx "$DNS_IP"; then
      warn "$DOMAIN peker på $DNS_IP, som ikke er en adresse på denne serveren. Er det riktig (for eksempel bak NAT eller Cloudflare)? Ellers får ikke Caddy sertifikat."
    else
      say "DNS ser riktig ut: $DOMAIN peker på $DNS_IP."
    fi
  fi
fi

# ---------------------------------------------------------------- .env
rand() { head -c 48 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c1-"$1"; }
getenvv() { sed -n "s/^$1=//p" .env 2>/dev/null | tail -1; }
setenvv() {  # setenvv NAVN verdi: legg til eller bytt linjen (verdier uten linjeskift og &|\ i bytte-delen håndteres med awk)
  tmp=".env.new"; : > "$tmp"
  if [ -f .env ]; then awk -v k="$1" -v v="$2" 'BEGIN{FS=OFS="="} $1==k {next} {print}' .env > "$tmp"; fi
  printf '%s=%s\n' "$1" "$2" >> "$tmp"; mv "$tmp" .env; chmod 600 .env
}

NEW_CODE=""
if [ -f .env ]; then
  say "Fant .env fra før: passordene beholdes."
else
  NEW_CODE="$(rand 24)"
  : > .env
  setenvv SERVICE_PASSWORD_POSTGRES "$(rand 40)"
  setenvv SERVICE_PASSWORD_64_SECRET "$(rand 64)"
  setenvv SETUP_CODE "$NEW_CODE"
  say "Laget .env med tilfeldige passord og en oppsettskode."
fi

FILES="docker-compose.yml"
[ "$DIRECT" = 1 ] || FILES="$FILES:docker-compose.hardened.yml"
FILES="$FILES:docker-compose.caddy.yml"
if [ "$RELEASE" = 1 ]; then
  [ -f VERSION ] || die "VERSION mangler. Hent installasjonen på nytt med get.sh."
  VER="$(tr -d ' \r\n' < VERSION)"
  case "$VER" in ""|*[!a-zA-Z0-9._-]*) die "VERSION ser ikke riktig ut: «$VER»." ;; esac
  FILES="$FILES:docker-compose.release.yml"
  [ "$DIRECT" = 1 ] || FILES="$FILES:docker-compose.release-proxy.yml"
  setenvv DRIFT_VERSION "$VER"
fi
setenvv COMPOSE_FILE "$FILES"
if [ -n "$DOMAIN" ]; then
  setenvv PANEL_DOMAIN "$DOMAIN"; setenvv PANEL_URL "https://$DOMAIN"; setenvv REQUIRE_HTTPS 1
  [ -z "$EMAIL" ] || setenvv ACME_EMAIL "$EMAIL"
fi

say ""
say "Oppsett:  $( [ "$DIRECT" = 1 ] && echo 'direkte docker.sock (ikke anbefalt)' || echo 'herdet (Docker-proxy)' )  |  $( [ -n "$DOMAIN" ] && echo "HTTPS på $DOMAIN" || echo 'domene settes i veiviseren' )"
say "Compose-filer: $FILES"
if [ "$DRY" = 1 ]; then say "Prøvekjøring: .env er laget, men ingenting er installert eller startet."; exit 0; fi

# ---------------------------------------------------------------- Docker
if ! have docker; then
  say "Docker er ikke installert. Installerer Docker Engine (offisielt skript fra get.docker.com) ..."
  have curl || { have apt-get && apt-get update -qq && apt-get install -y -qq curl; }
  have curl || die "curl mangler. Installer curl og prøv igjen."
  curl -fsSL https://get.docker.com | sh
  have systemctl && systemctl enable --now docker >/dev/null 2>&1 || true
fi
docker info >/dev/null 2>&1 || die "Docker svarer ikke. Prøv: systemctl start docker"
docker compose version >/dev/null 2>&1 || die "«docker compose» mangler. Installer docker-compose-plugin (https://docs.docker.com/compose/install/)."

# Ny .env, men databasen fra en tidligere installasjon ligger igjen: Postgres setter passordet bare første gang volumet
# lages, så det nye passordet ville ikke stemme og panelet ville krasje i en løkke. Stopp med en forklaring i stedet.
if [ -n "$NEW_CODE" ]; then
  PROJ="$(getenvv COMPOSE_PROJECT_NAME)"
  [ -n "$PROJ" ] || PROJ="$(basename "$(pwd)" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9_-')"
  if [ -n "$(docker volume ls -q --filter "label=com.docker.compose.project=$PROJ" --filter "label=com.docker.compose.volume=pgdata" 2>/dev/null)" ]; then
    die "Det finnes allerede en database fra en tidligere installasjon ($PROJ), men .env er ny og har et annet databasepassord. \
Har du den gamle .env, legg den tilbake i $(pwd) og kjør på nytt. Vil du starte helt på nytt (SLETTER den gamle databasen): docker compose down -v og så ./install.sh."
  fi
fi

# Automatiske sikkerhetsoppdateringer av serveren (Ubuntu/Debian)
if have apt-get && ! dpkg -s unattended-upgrades >/dev/null 2>&1; then
  if [ "$(ask 'Slå på automatiske sikkerhetsoppdateringer av serveren (unattended-upgrades)? (j/n)' j)" = j ]; then
    apt-get install -y -qq unattended-upgrades >/dev/null 2>&1 && say "Automatiske sikkerhetsoppdateringer er slått på." || warn "Kunne ikke installere unattended-upgrades."
  fi
fi

# ---------------------------------------------------------------- start
say ""
if [ "$RELEASE" = 1 ]; then
  say "Henter og starter panelet (versjon $VER) ..."
  docker compose pull
  docker compose up -d
else
  say "Bygger og starter panelet (første gang tar det noen minutter) ..."
  docker compose up -d --build
fi

i=0
until curl -fsS http://127.0.0.1:8090/healthz >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -le 90 ] || die "Panelet svarer ikke etter 3 minutter. Se: docker compose logs panel"
  sleep 2
done

# Oppdatering fra panelet (herdet modus, ferdig image): slå på tjenesten som utfører oppdateringen på serveren
if [ "$RELEASE" = 1 ] && [ "$DIRECT" != 1 ] && [ -f drift-update.sh ] && have systemctl; then
  if sh ./drift-update.sh --install >/dev/null 2>&1; then
    say "Oppdatering fra panelet er slått på (System → Oppdatering)."
  else
    warn "Kunne ikke slå på oppdatering fra panelet. Prøv senere:  sudo sh $(pwd)/drift-update.sh --install"
  fi
fi

say ""
say "Ferdig. Panelet kjører. Nå setter du opp resten i veiviseren."
if [ -n "$DOMAIN" ]; then
  say "  Åpne:  https://$DOMAIN   (sertifikatet hentes første gang; gir det feil, sjekk at DNS peker hit og at port 80/443 er åpne)"
else
  say "  1. På din egen maskin, åpne en SSH-tunnel (la vinduet stå åpent):"
  say "       ssh -L 8090:127.0.0.1:8090 <bruker>@<server-ip>"
  say "  2. Åpne i nettleseren:  http://localhost:8090"
fi
if [ -n "$NEW_CODE" ]; then
  say "  Oppsettskode:  $NEW_CODE"
  say "  (Koden brukes bare én gang, for å opprette administratoren. Den står også i $(pwd)/.env, som bare administrator kan lese.)"
else
  say "  Oppsettskoden står i $(pwd)/.env (SETUP_CODE). Den brukes bare mens ingen administrator er opprettet."
fi
if [ "$RELEASE" = 1 ]; then
  say "  Oppdatere senere:  curl -fsSL https://raw.githubusercontent.com/itilitias/drift-install/main/get.sh | sudo sh"
else
  say "  Oppdatere senere: hent ny kode med git (se INSTALL.md, «Oppdatere») og kjør  sudo ./install.sh"
fi
say ""
say "Husk: brannmur (22, og 80/443 når du har lagt inn domene), SSH med nøkkel, og offsite-backup i panelet (Backup og lagring). Se INSTALL.md."

if [ "$RUN_TEST" = 1 ]; then
  say ""; say "Kjører live-test ..."
  [ -n "$(getenvv PANEL_PASSWORD)" ] || die "Live-testen bruker innlogging med delt passord: sett PANEL_PASSWORD i .env (bare på en testmaskin; da er veiviseren stengt og delt innlogging brukes)."
  python3 tools/live_test.py --url http://127.0.0.1:8090 --password "$(getenvv PANEL_PASSWORD)"
fi
