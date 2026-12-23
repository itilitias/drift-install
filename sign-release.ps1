# Signerer en utgivelse av Drift Panel fra en Windows-PC. Kjøres på utgiverens egen PC, aldri på GitHub eller en server.
#
#   powershell -ExecutionPolicy Bypass -File sign-release.ps1 0.3.164
#
# Henter installasjonsfilene til utgivelsen, sjekker dem og signerer sjekksumlisten med din private nøkkel.
# Resultatet (SHA256SUMS.sig) laster du opp til drift-install. Signer bare en versjon du selv nettopp har publisert.
# Nøkkelen lages én gang:  ssh-keygen -t ed25519 -f "$HOME\drift-signeringsnokkel" -C drift-release
# Ta vare på dette skriptet lokalt, og hent det ikke på nytt uten grunn.
param([string]$Versjon)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

function Stopp($melding) { Write-Host "FEIL: $melding" -ForegroundColor Red; if ($tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }; exit 1 }

$ver = "$Versjon" -replace '^v', ''
if (-not $ver) { Stopp 'Skriv versjonsnummeret til slutt i kommandoen, for eksempel 0.3.164' }
$key = if ($env:DRIFT_KEY) { $env:DRIFT_KEY } else { Join-Path $HOME 'drift-signeringsnokkel' }
$base = if ($env:DRIFT_BASE_URL) { $env:DRIFT_BASE_URL } else { 'https://raw.githubusercontent.com/itilitias/drift-install/main' }
$out = if ($env:DRIFT_SIGN_OUT) { $env:DRIFT_SIGN_OUT } else { Join-Path $HOME 'drift-signatur' }
$files = 'install.sh', 'uninstall.sh', 'docker-compose.yml', 'docker-compose.hardened.yml', 'docker-compose.caddy.yml',
         'docker-compose.release.yml', 'docker-compose.release-proxy.yml', 'drift-update.sh', 'VERSION', 'IMAGE_DIGEST'
if (-not (Test-Path $key)) { Stopp "Fant ikke nøkkelen $key" }
if (-not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) { Stopp 'ssh-keygen mangler. Slå på «OpenSSH-klient» under Innstillinger, System, Valgfrie funksjoner.' }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('drift-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
foreach ($f in $files + 'SHA256SUMS') {
  $dest = Join-Path $tmp $f
  try {
    if ($base.StartsWith('file://')) { Copy-Item (Join-Path $base.Substring(7) $f) $dest }
    else { Invoke-WebRequest -UseBasicParsing -Uri "$base/$f" -OutFile $dest }
  } catch { Stopp "Kunne ikke hente $f. Er bygget på GitHub ferdig?" }
}
$sums = @{}
foreach ($line in Get-Content (Join-Path $tmp 'SHA256SUMS')) {
  if ($line -cmatch '^([0-9a-f]{64})  (\S+)$') { $sums[$Matches[2]] = $Matches[1] }
}
foreach ($f in $files) {
  if (-not $sums.ContainsKey($f)) { Stopp "Sjekksummen for $f mangler." }
  if ((Get-FileHash -Algorithm SHA256 (Join-Path $tmp $f)).Hash -ne $sums[$f]) { Stopp "Sjekksummen for $f stemmer ikke. Vent et par minutter og prøv igjen." }
}
# Listen skal ikke dekke noe annet enn filene over: ellers signerer du noe du ikke har sjekket
foreach ($f in $sums.Keys) { if ($files -notcontains $f) { Stopp "Listen inneholder en ukjent fil: $f" } }
$publisert = "$(Get-Content (Join-Path $tmp 'VERSION') -TotalCount 1)".Trim()
if ($publisert -ne $ver) { Stopp "Publisert versjon er $publisert, ikke $ver. Er bygget på GitHub ferdig? Vent litt og prøv igjen." }

New-Item -ItemType Directory -Force -Path $out | Out-Null
# Samme versjonsnummer signeres aldri med nytt innhold: to gyldige utgaver av én versjon kunne byttes om av andre
$historikk = Join-Path $out 'signerte-versjoner.txt'
$sum = (Get-FileHash -Algorithm SHA256 (Join-Path $tmp 'SHA256SUMS')).Hash.ToLower()
$gammel = $null
if (Test-Path $historikk) {
  foreach ($line in Get-Content $historikk) { $del = $line -split ' '; if ($del[0] -eq $ver) { $gammel = $del[1]; break } }
}
if ($gammel -and $gammel -ne $sum) { Stopp "Du har allerede signert versjon $ver med et annet innhold. Utgi et nytt versjonsnummer i stedet." }
$liste = Join-Path $out 'SHA256SUMS'
Remove-Item -Force $liste, "$liste.sig" -ErrorAction SilentlyContinue
Copy-Item (Join-Path $tmp 'SHA256SUMS') $liste
Remove-Item -Recurse -Force $tmp
ssh-keygen -Y sign -f $key -n drift-release $liste
if ($LASTEXITCODE -ne 0 -or -not (Test-Path "$liste.sig")) { Stopp 'Signeringen feilet (feil passord?).' }

if (-not $gammel) { Add-Content -Path $historikk -Value "$ver $sum" -Encoding ascii }
Write-Host "`nFerdig. Versjon $ver er signert." -ForegroundColor Green
Write-Host "Last opp denne ene filen:  $liste.sig"
Write-Host 'her:  https://github.com/itilitias/drift-install/upload/main'
