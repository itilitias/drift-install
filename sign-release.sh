#!/bin/sh
# Signerer en utgivelse av Drift Panel. Kjøres på utgiverens egen PC, aldri på GitHub eller en server.
#
#   sh sign-release.sh 0.3.164
#
# Gjør: henter installasjonsfilene til utgivelsen, sjekker dem, og signerer sjekksumlisten med din private nøkkel.
# Resultatet (SHA256SUMS.sig) laster du opp til drift-install. Signer bare en versjon du selv nettopp har publisert.
# Nøkkelen lages én gang:  ssh-keygen -t ed25519 -f ~/drift-signeringsnokkel -C drift-release
# Ta vare på dette skriptet lokalt, og hent det ikke på nytt uten grunn.
set -eu

die() { printf 'FEIL: %s\n' "$*" >&2; exit 1; }
VER="${1:-}"; VER="${VER#v}"
[ -n "$VER" ] || die "Skriv versjonsnummeret, for eksempel: sh sign-release.sh 0.3.164"
KEY="${DRIFT_KEY:-$HOME/drift-signeringsnokkel}"
BASE="${DRIFT_BASE_URL:-https://raw.githubusercontent.com/itilitias/drift-install/main}"
OUT="${DRIFT_SIGN_OUT:-$HOME/drift-signatur}"
FILES="install.sh uninstall.sh docker-compose.yml docker-compose.hardened.yml docker-compose.caddy.yml docker-compose.release.yml docker-compose.release-proxy.yml drift-update.sh VERSION IMAGE_DIGEST"
[ -f "$KEY" ] || die "Fant ikke nøkkelen $KEY"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM
for f in $FILES SHA256SUMS; do
  curl -fsSL --retry 3 -o "$TMP/$f" "$BASE/$f" || die "Kunne ikke hente $f. Er bygget på GitHub ferdig?"
done
for f in $FILES; do
  grep -qE "^[0-9a-f]{64}  $f\$" "$TMP/SHA256SUMS" || die "Sjekksummen for $f mangler."
done
( cd "$TMP" && sha256sum -c SHA256SUMS >/dev/null 2>&1 ) || die "Sjekksummene stemmer ikke. Vent et par minutter og prøv igjen."
PUB="$(tr -d ' \r\n' < "$TMP/VERSION")"
[ "$PUB" = "$VER" ] || die "Publisert versjon er $PUB, ikke $VER. Er bygget på GitHub ferdig? Vent litt og prøv igjen."

mkdir -p "$OUT"
# Samme versjonsnummer signeres aldri med nytt innhold: to gyldige utgaver av én versjon kunne byttes om av andre
HIST="$OUT/signerte-versjoner.txt"
SUM="$(sha256sum "$TMP/SHA256SUMS" | cut -d' ' -f1)"
OLD="$(awk -v v="$VER" '$1==v {print $2; exit}' "$HIST" 2>/dev/null || true)"
[ -z "$OLD" ] || [ "$OLD" = "$SUM" ] || die "Du har allerede signert versjon $VER med et annet innhold. Utgi et nytt versjonsnummer i stedet."
rm -f "$OUT/SHA256SUMS" "$OUT/SHA256SUMS.sig"
cp "$TMP/SHA256SUMS" "$OUT/SHA256SUMS"
ssh-keygen -Y sign -f "$KEY" -n drift-release "$OUT/SHA256SUMS" || die "Signeringen feilet (feil passord?)."

[ -n "$OLD" ] || printf '%s %s\n' "$VER" "$SUM" >> "$HIST"
printf '\nFerdig. Versjon %s er signert.\n' "$VER"
printf 'Last opp denne ene filen:  %s/SHA256SUMS.sig\n' "$OUT"
printf 'her:  https://github.com/itilitias/drift-install/upload/main\n'
