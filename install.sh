#!/bin/sh
# Installerer Drift Panel for Odoo Community på en Linux-server (Ubuntu/Debian anbefalt). Kjør fra mappen du har klonet repoet til:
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
#   --lang nb|en   språk for meldingene og for innlogging/veiviseren (standard: engelsk)
# Kjør den på nytt for å oppdatere: .env og passordene dine beholdes.

set -eu
umask 077   # .env med passord er bare lesbar for eieren

# Språk: --lang nb|en, ellers DRIFT_LANG, ellers DEFAULT_LANG i en .env fra før, ellers engelsk.
HERE="$(cd "$(dirname "$0")" && pwd)"
L="" LANG_GIVEN=0 prev=""
for a in "$@"; do if [ "$prev" = --lang ]; then L="$a"; LANG_GIVEN=1; fi; prev="$a"; done
if [ "$LANG_GIVEN" = 1 ] && [ -z "$L" ]; then printf 'Unknown language / Ukjent språk: (empty) (use nb or en)\n' >&2; exit 1; fi
[ -n "$L" ] || L="${DRIFT_LANG:-}"
[ -n "$L" ] || L="$(sed -n 's/^DEFAULT_LANG=//p' "$HERE/.env" 2>/dev/null | tail -1)"
case "$L" in nb|en) ;; "") L=en ;; *) printf 'Unknown language / Ukjent språk: %s (use nb or en)\n' "$L" >&2; exit 1 ;; esac
t() { if [ "$L" = nb ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }   # t "norsk" "english"

say()  { printf '%s\n' "$*"; }
warn() { printf '%s %s\n' "$(t 'OBS:' 'NOTE:')" "$*" >&2; }
die()  { printf '%s %s\n%s\n' "$(t 'FEIL:' 'ERROR:')" "$*" "$(t 'Du kan trygt kjøre kommandoen på nytt.' 'You can safely run the command again.')" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
help() {
  if [ "$L" = nb ]; then sed -n '2,18p' "$HERE/install.sh"; else cat <<'EOF'
Installs Drift Panel for Odoo Community on a Linux server (Ubuntu/Debian recommended): sudo ./install.sh
It only brings the system up. Administrator, two-factor, domain and HTTPS, e-mail and backup are set up in the
setup wizard in the panel afterwards. Options (all optional):
  --domain D     set the domain now instead of in the wizard (must point to this server's IP)
  --email E      e-mail for Let's Encrypt (together with --domain)
  --direct       give the panel the docker.sock itself instead of the hardened proxy. Not recommended.
  --test         run the live test (tools/live_test.py) when the panel is up (needs PANEL_PASSWORD in .env)
  --dry-run      create .env and show what would happen, but do not install or start anything
  --yes          do not ask
  --lang nb|en   language for the messages and for the login page and wizard (default: English)
Run it again to update: .env and your passwords are kept.
EOF
  fi
}

DOMAIN="" EMAIL="" DIRECT=0 RUN_TEST=0 DRY=0 YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --domain) [ $# -ge 2 ] || die "$(t '--domain mangler verdi' '--domain needs a value')"; DOMAIN="$2"; shift ;;
    --email)  [ $# -ge 2 ] || die "$(t '--email mangler verdi' '--email needs a value')"; EMAIL="$2"; shift ;;
    --lang)   [ $# -ge 2 ] || die "$(t '--lang mangler verdi' '--lang needs a value')"; shift ;;
    --direct) DIRECT=1 ;;
    --test)   RUN_TEST=1 ;;
    --dry-run) DRY=1 ;;
    --yes|-y) YES=1 ;;
    -h|--help) help; exit 0 ;;
    *) die "$(t "Ukjent valg: $1 (se --help)" "Unknown option: $1 (see --help)")" ;;
  esac
  shift
done

cd "$(dirname "$0")"
# Ferdigbygd installasjon (hentet med get.sh): ingen kildekode i mappen, så panelet hentes som image i stedet for å bygges.
RELEASE=0
if [ -f docker-compose.release.yml ] && [ ! -f panel/Dockerfile ]; then RELEASE=1; fi
[ -f docker-compose.yml ] && [ -f docker-compose.hardened.yml ] || die "$(t 'Kjør skriptet fra mappen der docker-compose.yml ligger.' 'Run the script from the folder where docker-compose.yml is.')"

ask() {  # ask "spørsmål" standardsvar: skriver svaret; uten terminal eller med --yes brukes standardsvaret
  if [ "$YES" = 1 ] || [ ! -r /dev/tty ]; then printf '%s' "$2"; return; fi
  printf '%s [%s] ' "$1" "$2" > /dev/tty
  read -r a < /dev/tty || a=""
  printf '%s' "${a:-$2}"
}

# ---------------------------------------------------------------- sjekker
[ "$(uname -s)" = Linux ] || die "$(t 'Dette skriptet er for Linux.' 'This script is for Linux.')"
[ "$DRY" = 1 ] || [ "$(id -u)" -eq 0 ] || die "$(t 'Kjør som administrator: sudo ./install.sh' 'Run as administrator: sudo ./install.sh')"
case "$(uname -m)" in x86_64|amd64|aarch64|arm64) ;; *) die "$(t "Maskintypen $(uname -m) støttes ikke (trenger 64-bit x86 eller ARM)." "The machine type $(uname -m) is not supported (needs 64-bit x86 or ARM).")";; esac
if [ -r /etc/os-release ]; then
  . /etc/os-release
  case "${ID:-}${ID_LIKE:-}" in *debian*|*ubuntu*) ;; *) warn "$(t "Testet på Ubuntu/Debian. Du kjører ${PRETTY_NAME:-ukjent}. Systemstatus viser oppdateringer via apt, så det kan mangle på andre systemer." "Tested on Ubuntu/Debian. You are running ${PRETTY_NAME:-unknown}. System status shows updates through apt, so it may be missing on other systems.")" ;; esac
fi
MEM_GB=$(( $(awk '/MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || echo 0) / 1048576 ))
[ "$MEM_GB" -ge 3 ] || warn "$(t "Serveren har bare ca. $MEM_GB GB minne. Anbefalt: minst 8 GB for flere instanser (4 GB virker for én liten)." "The server has only about $MEM_GB GB of memory. Recommended: at least 8 GB for several instances (4 GB works for one small one).")"

# Domene (valgfritt her; ellers settes det i veiviseren)
if [ -n "$DOMAIN" ]; then
  case "$DOMAIN" in
    *[!a-zA-Z0-9.-]*|.*|*.|*..*|-*) die "$(t "«$DOMAIN» ser ikke ut som et gyldig domene." "“$DOMAIN” does not look like a valid domain.")" ;;
    *.*) ;;
    *) die "$(t "«$DOMAIN» ser ikke ut som et gyldig domene (mangler punktum)." "“$DOMAIN” does not look like a valid domain (missing a dot).")" ;;
  esac
  case "$EMAIL" in ""|*@*.*) ;; *) die "$(t "«$EMAIL» ser ikke ut som en e-postadresse." "“$EMAIL” does not look like an e-mail address.")" ;; esac
  # Sjekk at domenet peker hit (bare en advarsel: DNS kan være under endring)
  if have getent && have ip; then
    DNS_IP="$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk '{print $1; exit}')"
    if [ -z "$DNS_IP" ]; then
      warn "$(t "Fant ingen DNS-oppføring for $DOMAIN ennå. Lag en A-record som peker på serverens IP, ellers får ikke Caddy sertifikat." "No DNS record for $DOMAIN yet. Create an A record that points to the server's IP, otherwise Caddy cannot get a certificate.")"
    elif ! ip -4 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | grep -qx "$DNS_IP"; then
      warn "$(t "$DOMAIN peker på $DNS_IP, som ikke er en adresse på denne serveren. Er det riktig (for eksempel bak NAT eller Cloudflare)? Ellers får ikke Caddy sertifikat." "$DOMAIN points to $DNS_IP, which is not an address on this server. Is that right (for example behind NAT or Cloudflare)? Otherwise Caddy cannot get a certificate.")"
    else
      say "$(t "DNS ser riktig ut: $DOMAIN peker på $DNS_IP." "DNS looks right: $DOMAIN points to $DNS_IP.")"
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
  say "$(t 'Fant .env fra før: passordene beholdes.' 'Found an existing .env: the passwords are kept.')"
else
  NEW_CODE="$(rand 24)"
  : > .env
  setenvv SERVICE_PASSWORD_POSTGRES "$(rand 40)"
  setenvv SERVICE_PASSWORD_64_SECRET "$(rand 64)"
  setenvv SETUP_CODE "$NEW_CODE"
  setenvv DEFAULT_LANG "$L"
  say "$(t 'Laget .env med tilfeldige passord og en oppsettskode.' 'Created .env with random passwords and a setup code.')"
fi

[ "$LANG_GIVEN" = 0 ] || setenvv DEFAULT_LANG "$L"   # eksplisitt valg skrives også på en eksisterende installasjon
FILES="docker-compose.yml"
[ "$DIRECT" = 1 ] || FILES="$FILES:docker-compose.hardened.yml"
FILES="$FILES:docker-compose.caddy.yml"
if [ "$RELEASE" = 1 ]; then
  [ -f VERSION ] || die "$(t 'VERSION mangler. Hent installasjonen på nytt med get.sh.' 'VERSION is missing. Fetch the installation again with get.sh.')"
  VER="$(tr -d ' \r\n' < VERSION)"
  case "$VER" in ""|*[!a-zA-Z0-9._-]*) die "$(t "VERSION ser ikke riktig ut: «$VER»." "VERSION does not look right: “$VER”.")" ;; esac
  FILES="$FILES:docker-compose.release.yml"
  [ "$DIRECT" = 1 ] || FILES="$FILES:docker-compose.release-proxy.yml"
  # Alltid sammen med versjonen: en gammel sjekksum ville ellers vinne over den nye taggen
  [ -f IMAGE_DIGEST ] || die "$(t 'IMAGE_DIGEST mangler. Hent installasjonen på nytt med get.sh.' 'IMAGE_DIGEST is missing. Fetch the installation again with get.sh.')"
  DIG="$(tr -d ' \r\n' < IMAGE_DIGEST)"
  printf '%s\n' "$DIG" | grep -qE '^sha256:[0-9a-f]{64}$' || die "$(t 'IMAGE_DIGEST ser ikke riktig ut.' 'IMAGE_DIGEST does not look right.')"
  setenvv DRIFT_VERSION "$VER"
  setenvv DRIFT_IMAGE_DIGEST "@$DIG"
fi
setenvv COMPOSE_FILE "$FILES"
if [ -n "$DOMAIN" ]; then
  setenvv PANEL_DOMAIN "$DOMAIN"; setenvv PANEL_URL "https://$DOMAIN"; setenvv REQUIRE_HTTPS 1
  [ -z "$EMAIL" ] || setenvv ACME_EMAIL "$EMAIL"
fi

say ""
say "$(t 'Oppsett:' 'Setup:')  $( [ "$DIRECT" = 1 ] && t 'direkte docker.sock (ikke anbefalt)' 'direct docker.sock (not recommended)' || t 'herdet (Docker-proxy)' 'hardened (Docker proxy)' )  |  $( [ -n "$DOMAIN" ] && t "HTTPS på $DOMAIN" "HTTPS on $DOMAIN" || t 'domene settes i veiviseren' 'domain is set in the wizard' )"
say "$(t 'Compose-filer:' 'Compose files:') $FILES"
if [ "$DRY" = 1 ]; then say "$(t 'Prøvekjøring: .env er laget, men ingenting er installert eller startet.' 'Dry run: .env is created, but nothing is installed or started.')"; exit 0; fi

# ---------------------------------------------------------------- Docker
if ! have docker; then
  say "$(t 'Docker er ikke installert. Installerer Docker Engine (offisielt skript fra get.docker.com) ...' 'Docker is not installed. Installing Docker Engine (official script from get.docker.com) ...')"
  have curl || { have apt-get && apt-get update -qq && apt-get install -y -qq curl; }
  have curl || die "$(t 'curl mangler. Installer curl og prøv igjen.' 'curl is missing. Install curl and try again.')"
  curl -fsSL https://get.docker.com | sh
  have systemctl && systemctl enable --now docker >/dev/null 2>&1 || true
fi
docker info >/dev/null 2>&1 || die "$(t 'Docker svarer ikke. Prøv: systemctl start docker' 'Docker does not respond. Try: systemctl start docker')"
docker compose version >/dev/null 2>&1 || die "$(t '«docker compose» mangler. Installer docker-compose-plugin (https://docs.docker.com/compose/install/).' '“docker compose” is missing. Install docker-compose-plugin (https://docs.docker.com/compose/install/).')"

# Ny .env, men databasen fra en tidligere installasjon ligger igjen: Postgres setter passordet bare første gang volumet
# lages, så det nye passordet ville ikke stemme og panelet ville krasje i en løkke. Stopp med en forklaring i stedet.
if [ -n "$NEW_CODE" ]; then
  PROJ="$(getenvv COMPOSE_PROJECT_NAME)"
  [ -n "$PROJ" ] || PROJ="$(basename "$(pwd)" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9_-')"
  if [ -n "$(docker volume ls -q --filter "label=com.docker.compose.project=$PROJ" --filter "label=com.docker.compose.volume=pgdata" 2>/dev/null)" ]; then
    die "$(t "Det finnes allerede en database fra en tidligere installasjon ($PROJ), men .env er ny og har et annet databasepassord. Har du den gamle .env, legg den tilbake i $(pwd) og kjør på nytt. Vil du starte helt på nytt (SLETTER den gamle databasen): docker compose down -v og så ./install.sh." "A database from a previous installation ($PROJ) already exists, but .env is new and has a different database password. If you have the old .env, put it back in $(pwd) and run again. To start completely over (DELETES the old database): docker compose down -v and then ./install.sh.")"
  fi
fi

# Automatiske sikkerhetsoppdateringer av serveren (Ubuntu/Debian)
if have apt-get && ! dpkg -s unattended-upgrades >/dev/null 2>&1; then
  if [ "$(ask "$(t 'Slå på automatiske sikkerhetsoppdateringer av serveren (unattended-upgrades)? (j/n)' 'Turn on automatic security updates for the server (unattended-upgrades)? (y/n)')" "$(t j y)")" = "$(t j y)" ]; then
    apt-get install -y -qq unattended-upgrades >/dev/null 2>&1 && say "$(t 'Automatiske sikkerhetsoppdateringer er slått på.' 'Automatic security updates are turned on.')" || warn "$(t 'Kunne ikke installere unattended-upgrades.' 'Could not install unattended-upgrades.')"
  fi
fi

# ---------------------------------------------------------------- start
say ""
if [ "$RELEASE" = 1 ]; then
  say "$(t "Henter og starter panelet (versjon $VER) ..." "Fetching and starting the panel (version $VER) ...")"
  docker compose pull
  docker compose up -d
else
  say "$(t 'Bygger og starter panelet (første gang tar det noen minutter) ...' 'Building and starting the panel (the first time takes a few minutes) ...')"
  docker compose up -d --build
fi

i=0
until curl -fsS http://127.0.0.1:8090/healthz >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -le 90 ] || die "$(t 'Panelet svarer ikke etter 3 minutter. Se: docker compose logs panel' 'The panel does not respond after 3 minutes. See: docker compose logs panel')"
  sleep 2
done

# Oppdatering fra panelet (herdet modus, ferdig image): slå på tjenesten som utfører oppdateringen på serveren
if [ "$RELEASE" = 1 ] && [ "$DIRECT" != 1 ] && [ -f drift-update.sh ] && have systemctl; then
  if sh ./drift-update.sh --install >/dev/null 2>&1; then
    say "$(t 'Oppdatering fra panelet er slått på (System → Oppdatering).' 'Updating from the panel is turned on (System → Update).')"
  else
    warn "$(t "Kunne ikke slå på oppdatering fra panelet. Prøv senere:  sudo sh $(pwd)/drift-update.sh --install" "Could not turn on updating from the panel. Try later:  sudo sh $(pwd)/drift-update.sh --install")"
  fi
fi

say ""
say "$(t 'Ferdig. Panelet kjører. Nå setter du opp resten i veiviseren.' 'Done. The panel is running. Now set up the rest in the wizard.')"
if [ -n "$DOMAIN" ]; then
  say "$(t "  Åpne:  https://$DOMAIN   (sertifikatet hentes første gang; gir det feil, sjekk at DNS peker hit og at port 80/443 er åpne)" "  Open:  https://$DOMAIN   (the certificate is fetched the first time; if it fails, check that DNS points here and that ports 80/443 are open)")"
else
  say "$(t '  1. På din egen maskin, åpne en SSH-tunnel (la vinduet stå åpent):' '  1. On your own machine, open an SSH tunnel (leave the window open):')"
  say "$(t '       ssh -L 8090:127.0.0.1:8090 <bruker>@<server-ip>' '       ssh -L 8090:127.0.0.1:8090 <user>@<server-ip>')"
  say "$(t '  2. Åpne i nettleseren:  http://localhost:8090' '  2. Open in the browser:  http://localhost:8090')"
fi
if [ -n "$NEW_CODE" ]; then
  say "$(t "  Oppsettskode:  $NEW_CODE" "  Setup code:  $NEW_CODE")"
  say "$(t "  (Koden brukes bare én gang, for å opprette administratoren. Den står også i $(pwd)/.env, som bare administrator kan lese.)" "  (The code is used only once, to create the administrator. It is also in $(pwd)/.env, which only an administrator can read.)")"
else
  say "$(t "  Oppsettskoden står i $(pwd)/.env (SETUP_CODE). Den brukes bare mens ingen administrator er opprettet." "  The setup code is in $(pwd)/.env (SETUP_CODE). It is used only while no administrator has been created.")"
fi
if [ "$RELEASE" = 1 ]; then
  say "$(t '  Oppdatere senere:' '  Update later:')  curl -fsSL https://raw.githubusercontent.com/itilitias/drift-install/main/get.sh | sudo sh"
else
  say "$(t '  Oppdatere senere: hent ny kode med git (se INSTALL.md, «Oppdatere») og kjør  sudo ./install.sh' '  Update later: get the new code with git (see INSTALL.md, “Updating”) and run  sudo ./install.sh')"
fi
say ""
say "$(t 'Husk: brannmur (22, og 80/443 når du har lagt inn domene), SSH med nøkkel, og offsite-backup i panelet (Backup og lagring). Se INSTALL.md.' 'Remember: a firewall (22, and 80/443 once you have set a domain), SSH with a key, and offsite backup in the panel (Backup and storage). See INSTALL.md.')"

if [ "$RUN_TEST" = 1 ]; then
  say ""; say "$(t 'Kjører live-test ...' 'Running the live test ...')"
  [ -n "$(getenvv PANEL_PASSWORD)" ] || die "$(t 'Live-testen bruker innlogging med delt passord: sett PANEL_PASSWORD i .env (bare på en testmaskin; da er veiviseren stengt og delt innlogging brukes).' 'The live test uses the shared-password login: set PANEL_PASSWORD in .env (only on a test machine; the wizard is then closed and the shared login is used).')"
  python3 tools/live_test.py --url http://127.0.0.1:8090 --password "$(getenvv PANEL_PASSWORD)"
fi
