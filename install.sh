#!/bin/bash
# ─────────────────────────────────────────────────────────────────────────────
# VoxyWatch — Installer
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/VoxyWatch/publish/main/install.sh | sudo bash
#   — or —
#   sudo bash install.sh [--version 1.2.10] [--port 3080]
#
# Supports: Debian 12/13, Ubuntu 22.04/24.04 and Amazon Linux 2023 on x86_64 or ARM64.
# Local qualification profile: Rocky Linux 10.2 on x86_64 only.
# ─────────────────────────────────────────────────────────────────────────────

# All logic inside main() — a partial download won't execute anything.
main() {
set -Eeuo pipefail

# ── Configuration ─────────────────────────────────────────────────────────────
GITHUB_ORG="VoxyWatch"
GITHUB_REPO="publish"
VERSION_MANIFEST="https://raw.githubusercontent.com/${GITHUB_ORG}/${GITHUB_REPO}/main/latest.json"
INSTALL_URL="https://raw.githubusercontent.com/${GITHUB_ORG}/${GITHUB_REPO}/main/install.sh"
RELEASES_BASE="https://github.com/${GITHUB_ORG}/${GITHUB_REPO}/releases/download"

INSTALL_DIR="/opt/voxywatch"
DATA_DIR="/var/lib/voxywatch"
CONF_DIR="/etc/voxywatch"
CONF_FILE="${CONF_DIR}/voxywatch.conf"
SERVICE_USER="voxywatch"

# ── Local application data service ───────────────────────────────────────────
# These package names are the minimum required for a reproducible installation.
# The managed service remains local to VoxyWatch; its implementation details are
# intentionally not part of the public product documentation.
DB_ENGINE="postgresql"
DB_EXTENSION="timescaledb"
DB_TUNER="${DB_EXTENSION}-tune"
PG_CLUSTER="voxywatch"
PG_PORT="5433"
PG_SOCKET_DIR="/var/run/${DB_ENGINE}"
DB_NAME="voxywatch"
DB_USER="voxywatch"              # rol = usuario OS → auth peer por socket (sin password)
# Variables de conexión inyectadas a los servicios (libpq). Solo socket local.
DB_ENV="Environment=PGHOST=${PG_SOCKET_DIR}\nEnvironment=PGPORT=${PG_PORT}\nEnvironment=PGDATABASE=${DB_NAME}\nEnvironment=PGUSER=${DB_USER}"

# ── Colors ────────────────────────────────────────────────────────────────────
if [ -t 1 ]; then
  RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
  CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; CYAN=''; BOLD=''; NC=''
fi
exec 3>&1 4>&2
INSTALL_LOG="$(mktemp /tmp/voxywatch-installer.XXXXXX.log 2>/dev/null)" || {
  printf '%b  ✗ Installation could not create its private diagnostic log.%b\n' "$RED" "$NC" >&3
  printf '    Support: support@voxywatch.com\n' >&3
  exit 1
}
chmod 600 "$INSTALL_LOG" || {
  printf '%b  ✗ Installation could not protect its diagnostic log.%b\n' "$RED" "$NC" >&3
  printf '    Support: support@voxywatch.com\n' >&3
  rm -f "$INSTALL_LOG"
  exit 1
}
exec >"$INSTALL_LOG" 2>&1 || {
  printf '%b  ✗ Installation could not open its diagnostic log.%b\n' "$RED" "$NC" >&3
  printf '    Support: support@voxywatch.com\n' >&3
  rm -f "$INSTALL_LOG"
  exit 1
}
INSTALL_STAGE="startup"
INSTALL_STAGE_CODE="startup"
VW_PROGRESS=2
VW_ERROR_HANDLED=0

_progress_draw() {
  local pct="${1:-$VW_PROGRESS}" width=32 filled empty bar
  [ "$pct" -gt 100 ] && pct=100
  filled=$((pct * width / 100)); empty=$((width - filled))
  printf -v bar '%*s' "$filled" ''; bar=${bar// /█}
  printf -v empty '%*s' "$empty" ''; empty=${empty// /░}
  printf '\r  %b[%s%s]%b %3d%%' "$CYAN" "$bar" "$empty" "$NC" "$pct" >&3
}
_progress_tick() {
  INSTALL_STAGE="${1:-working}"
  case "$INSTALL_STAGE" in
    *download*|*Download*|*signature*|*GnuPG*) INSTALL_STAGE_CODE=artifact ;;
    *service*|*Service*|*polkit*) INSTALL_STAGE_CODE=services ;;
    *Config*|*config*) INSTALL_STAGE_CODE=configuration ;;
    *SRS*|*SRTP*) INSTALL_STAGE_CODE=media ;;
    *Caddy*|*HTTPS*) INSTALL_STAGE_CODE=web_access ;;
    *) INSTALL_STAGE_CODE=installation ;;
  esac
  [ "$VW_PROGRESS" -lt 94 ] && VW_PROGRESS=$((VW_PROGRESS + 2))
  _progress_draw "$VW_PROGRESS"
}

# Installer failures are reported directly because the portal/Sentry SDK may not
# exist yet. The envelope contains no host, IP, HWID, command output or secrets.
_report_installer_failure() {
  local status="${1:-1}" line="${2:-0}" event_id
  [ "${VOXYWATCH_INSTALLER_TELEMETRY:-1}" != "0" ] || return 0
  command -v curl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1 || return 0
  event_id="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
  [ "${#event_id}" = "32" ] || event_id="$(printf '%032x' "$$")"
  if python3 - "$event_id" "${VERSION:-unknown}" "${RELEASE_ARCH:-unknown}" "${OS_FAMILY:-unknown}" "$INSTALL_STAGE_CODE" "$status" "$line" <<'PY' \
    | curl -fsS --connect-timeout 3 --max-time 6 -H 'Content-Type: application/x-sentry-envelope' --data-binary @- \
      'https://o4511453780705280.ingest.us.sentry.io/api/4511463746568192/envelope/' >/dev/null 2>&1
import datetime, json, re, sys
event_id, version, arch, os_family, stage, status, line = sys.argv[1:]
version = version if re.fullmatch(r'[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}', version) else 'unknown'
arch = arch if arch in {'x64', 'arm64', 'linux-x64', 'linux-arm64'} else 'unknown'
os_family = os_family if os_family in {'debian', 'ubuntu', 'deb', 'rpm'} else 'unknown'
stage = stage if stage in {'startup', 'artifact', 'services', 'configuration', 'media', 'web_access', 'installation'} else 'installation'
status = int(status) if re.fullmatch(r'[0-9]{1,3}', status) and 0 <= int(status) <= 255 else 1
line = int(line) if re.fullmatch(r'[0-9]{1,6}', line) else 0
sent_at = datetime.datetime.now(datetime.timezone.utc).isoformat().replace('+00:00', 'Z')
dsn = 'https://71725a65d4e8cc3e3e21bd93083b1578@o4511453780705280.ingest.us.sentry.io/4511463746568192'
event = {
  'event_id': event_id, 'timestamp': sent_at, 'platform': 'other', 'level': 'error',
  'logger': 'voxywatch.installer', 'release': f'voxywatch-installer@{version}',
  'environment': 'production', 'message': {'formatted': 'installer_failure'},
  'tags': {'component': 'installer', 'stage': stage, 'arch': arch, 'os_family': os_family},
  'extra': {'exit_status': status, 'line': line},
}
print(json.dumps({'event_id': event_id, 'dsn': dsn, 'sent_at': sent_at}, separators=(',', ':')))
print(json.dumps({'type': 'event', 'content_type': 'application/json'}, separators=(',', ':')))
print(json.dumps(event, separators=(',', ':')))
PY
  then
    printf '%s' "$event_id"
  fi
  return 0
}

_installer_fail() {
  local status="${1:-1}" line="${2:-0}" reason="${3:-Installation failed}" report_id
  [ "$VW_ERROR_HANDLED" = "0" ] || exit "$status"
  VW_ERROR_HANDLED=1
  set +e
  printf '\n' >&3
  report_id="$(_report_installer_failure "$status" "$line" "$reason")"
  printf '%b  ✗ Installation failed%b\n' "$RED" "$NC" >&3
  printf '    Error: %s\n' "$reason" >&3
  [ -n "$report_id" ] && printf '    Sentry report: %s\n' "$report_id" >&3
  printf '    Diagnostic log: %s\n' "$INSTALL_LOG" >&3
  printf '    Support: support@voxywatch.com\n' >&3
  if declare -F rollback_update >/dev/null 2>&1; then rollback_update "installer_error"; fi
  exit "$status"
}

ok()   { _progress_tick "$1"; }
warn() { INSTALL_STAGE="${1:-warning}"; }
err()  {
  _installer_fail 1 "${BASH_LINENO[0]:-0}" "$1"
}
info() { _progress_tick "$1"; }
_unexpected_installer_error() {
  local status="$1" line="$2"
  _installer_fail "$status" "$line" "Unexpected installer error during ${INSTALL_STAGE}"
}
trap '_unexpected_installer_error "$?" "$LINENO"' ERR

_wait_installer_pg_ready() {
  local attempt
  for ((attempt=1; attempt<=30; attempt++)); do
    if "$PG_ISREADY" -h "$PG_SOCKET_DIR" -p "$PG_PORT" -t 1 >/dev/null 2>&1; then return 0; fi
    if [ "$attempt" -lt 30 ]; then sleep 1; fi
  done
  err "The dedicated local data service did not become ready. Inspect its service logs before retrying."
}
# tty_ok: ¿hay terminal interactiva para prompts? Silencioso si no la hay (timer,
# ssh sin tty, curl|bash sin terminal) — evita el ruido "/dev/tty: No such device".
tty_ok() { { true </dev/tty; } 2>/dev/null; }

# Keep the first impression polished for people, but concise for timers,
# systemd and captured CI logs. The splash is deliberately dependency-free:
# a fresh/minimal server must not need figlet, tput or a working network to
# identify the installer it is about to run.
_vw_banner_full() {
  printf '\n%b' "${CYAN}${BOLD}"
  cat <<'VWBANNER'
          ╭──────────────────────────────────────────────╮
          │                                              │
          │  ───────────╲╱────────╲╱╲╱────────╲╱───────  │
          │                                              │
          │             V O X Y W A T C H                │
          ╰──────────────────────────────────────────────╯

 __     __                 __        __    _       _
 \ \   / /__  __  ___   _ \ \      / /_ _| |_ ___| |__
  \ \ / / _ \ \ \/ / | | | \ \ /\ / / _` | __/ __| '_ \
   \ V / (_) | >  <| |_| |  \ V  V / (_| | || (__| | | |
    \_/ \___/ /_/\_\\__, |   \_/\_/ \__,_|\__\___|_| |_|
                    |___/
VWBANNER
  printf '%b\n' "$NC"
  printf '             %bVOICE INTELLIGENCE. CLEAR EVIDENCE.%b\n' "$BOLD" "$NC"
  printf '                    Secure signed installer\n\n'
}

print_banner() {
  if [ -t 1 ]; then
    _vw_banner_full
  else
    printf '\n=== VoxyWatch | Secure signed installer ===\n\n'
  fi
}

# GPG is a mandatory trust dependency, not an optional media/UI helper. Install it
# before fetching the release metadata or the 42 MB artifact so a minimal host does
# not waste bandwidth and then fail. Package-manager trust remains the OS boundary;
# the VoxyWatch tarball is still verified independently with the embedded vendor key.
ensure_gpg() {
  # Minimal images can have gpg and its agent without the verifier used for the prior archive.
  if command -v gpg >/dev/null 2>&1 && command -v gpg-agent >/dev/null 2>&1 && command -v gpgv >/dev/null 2>&1; then
    return 0
  fi
  info "Complete GnuPG verifier not found — installing GPG, its agent and gpgv..."
  if command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get update >/dev/null 2>&1 \
      || warn "Could not refresh apt metadata; trying the existing package cache"
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gnupg gpgv >/dev/null 2>&1 \
      || err "Could not install mandatory GnuPG with apt. Fix the OS repositories and retry."
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y --allowerasing gnupg2 /usr/bin/gpgv >/dev/null 2>&1 \
      || err "Could not install mandatory GnuPG with dnf. Fix the OS repositories and retry."
  elif command -v yum >/dev/null 2>&1; then
    yum install -y gnupg2 /usr/bin/gpgv >/dev/null 2>&1 \
      || err "Could not install mandatory GnuPG with yum. Fix the OS repositories and retry."
  else
    err "gpg is required to authenticate VoxyWatch releases, and no supported package manager (apt, dnf or yum) was found. Install GnuPG and retry."
  fi
  command -v gpg >/dev/null 2>&1 && command -v gpg-agent >/dev/null 2>&1 && command -v gpgv >/dev/null 2>&1 \
    || err "gpg, gpg-agent and gpgv are required to authenticate VoxyWatch releases, but the complete verifier is still unavailable after package installation."
  ok "Complete GnuPG verifier available — signed release verification enabled"
}

# Clave pública GPG del vendor (VoxyWatch Release Signing Key, 80EDE252…). Embebida AQUÍ a
# propósito: la confianza se ancla en este install.sh (que el operador revisa al instalar),
# no en un archivo descargable del mismo repo. Se usa para verificar la firma del tarball.
_vw_release_pubkey() {
cat <<'VWPUBKEY'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mQINBGoWCRoBEAC0pAztq2CBfaeNmAkLmox0jWu9dthiD3XrWzshmv3GeGpcmM4L
H6hRQJBlOCvqgwgMGQ//EpbnCoHeAJDA7j5QvwfSkYZHImKHfyoUglyxu8lWrTGv
uGBWDRuod6asDK7qvOnzEHu+t38OL2a5ne9N8V5AhLPQ9yX+ltRRbeNFC6kWkiqz
JguQ/ZUy/rk19IzZWkWJNO486VI5jkJf7zenjb35796zjrHNxAqiTtB27u2IN0Uk
jpLKeawCKbdS4e3vTcBTzmOLdMNsOng5NsaR1U7NW2Vz+mDn1LZSAu4gDDrF26NO
0kmZmz19/VAtmMglSUuiOMOzRM+l7CmzVL/uih6Nt+52NwLJNceS3h3DFX4wysBi
apbkMw556RdbKoqnAh6ATFN1dbLESVgBIAzdTj8GRW+ztGS7kLLw6cUlghiHWka4
y5yvk9ulzY/wLyk/Tx8sh0X8EaY85Vnc+SYxGwcKs/W6nvk5XpAHSpVt1o2A5N7r
G19VRfaunJYn1/nrDWOirITTzPJTlfb2P0mfWXAvIOfWB3ZJhDb1mhUrcxE9vEKe
55pRV0SfWuCGgcvFD2C/uX6woWzVQZLz7HXS8M3KTMEnKP24H9Jxt+mQZee+HS5Y
+JeNV8lpJxivVf+tUET8FuTZUoKNSIu/Xk0LTRPDL8TjpXhrMyUm4ePa7wARAQAB
tDhWb3h5V2F0Y2ggKFJlbGVhc2UgU2lnbmluZyBLZXkpIDxyZWxlYXNlc0B2b3h5
d2F0Y2guY29tPokCTwQTAQoAORYhBIDt4lI3YOYi+5e8FUshu8XyFSbjBQJqFgka
AxsvBAULCQgHAgYVCgkICwIEFgIDAQIeAQIXgAAKCRBLIbvF8hUm435lD/9y4mmr
5YVUfVsTvqAF+8XgXQg5ZGIv6uPzT1e9krIUpAEmpGPrb+3icjHc3oxUqt8kr/xJ
c9WxIlE9fm2hq0zwdqiMpiuyCc6iBLQBuoHp6rFBxsU8n3uLkA81iBmmBCYasf19
8xaDW+E6AV5LGAe1ogrY+MMnWiy3RIiNrBsUKXtlY85ZH7DjiZa6//lR4osIZ4b8
EmI2/Q2ZtK9DK0aB37M4vOJaqgdhHaS7pl5mJR8bZXgBL3UmickXKGKWfrs/GN4z
eNX5sc1pwDv30ruXHFP7huzRBqHup5Xo/yh3F5x7z0vb//D8ylmLJme7O1vRdutJ
xLYLnWcBfUJ9di+OZXT5vKdfMZ0NOAwmdK8F/X0AJinNKjMr+QcoABXxC4zAPMQR
ZWRR2cEwMHy4yzuWkqPIoABlYBezgXLPfbSWw60a+MSCY0f/cqyYqON2Km/ky5Jk
MSnO5JQd1lb37LuJoEbw3RjhcYuQ5SPGDUalqCulFHrX8kK8/Z8Xi/OkwNIBdI1w
yN9Xl71FDybhNASFihhpt6H3pxRxJJS8jGC2SCMN9IcCRovwibADvJmqnWXu3Zuh
78MUwIzJuKgLX70XRp8ZKRZLmV9hLeV6SRnoqu98BXuYhwcbQLBKzq11H/7ObTay
1zdeboH8kZgiqfBImah/J1JxB8mQpACKIitvdbkCDQRqFgkaARAA2Bf0vrQueijB
aM6SoceFH6UOg5V8WbmEvI7o/XH6/SgCFMA/AU/GL+X1ezCzCrG39sGVEqv8mhOq
9Fea0Us5SiqxPiMcCnkOivls6mRe3UAxJC5yr15iFffxUODOhUQ8r7hRJVGhUwzV
vBBs9cYQlnTZdyUqhJtI7Xsoh527Qtk4Bm+2AimwRDkRHfXaLfCHpzKAmVaBKSao
2ef9WaE9MCxmJ6B4drO+THN+qHhkfOdb2/OGUPAE55+9UPe1TLX4Ib4iG0SLcn3k
j+QlnpaAfq/B+3FXXo5BHvlBKXeq5aG4RmTh2HngA6ERpdvAA09vhLlkgS+uIp2Y
mr0iJ2RjIpADYTUP28nvtCwyETlXQGSpdCx0e1Ubq91t06VYU3fiXcPh4oPregWF
gGlEgUe/fhTSxFzDZJP0KXk77NOB38yW7Ps4CWc53dH1FXZA0Ob8Y+3+djiENzWF
q5wearB01pHJR/IPrW+Z9o4Z1gFKJAV1s9Md4WPkCkLyE0EPu2AAXQc3I1lXPxHJ
E5z3WjZZkQ6LiWu1+efv4t2SSZ+OCvfz2lgaSwJ9Kqq98s3FhR+RWfNj+jEfHIqz
8PSzYobGU4NcMBsZ55ZeIGdF5NF+BcBzjCJ/8kiidAOKA7wyAhLmPKU2dNexJSn6
e+WntVQkTnTCmM4zswww4jaFQPNujFMAEQEAAYkEbAQYAQoAIBYhBIDt4lI3YOYi
+5e8FUshu8XyFSbjBQJqFgkaAhsuAkAJEEshu8XyFSbjwXQgBBkBCgAdFiEErTyn
AJ18153ks/bQD3FG8gtC1ZAFAmoWCRoACgkQD3FG8gtC1ZBqMw/+I992nHHHFZ0k
zU5SeQseVC8NqvGGxWlR5rYLkLidR0fcxsP9fMJ01rhiE//Xov1GBb7fEBsagVpB
JklHGWF87lktsZ2fpqj0/dZqZ974pxRtbpjnB6fPsMknhMNHexyN3an2WxxqhZ2Y
l3xHrbuFM/HRibBpGyGZo0xIW/huoNwXxraX+HPPo70bAOye8Obb0DwatPn1rS79
wTcYh7lbFGdOuDD2Bysva75isC3HETara7lBXGBLYf+9WMSAdjAm5DPhh15tPsWx
PHTWAlG3HF+Uxl46NXA3eeX3Hwi331uTlqBaJ/HzBqe6D7UKWj+YwcvmVZy3k8TW
ZyChDEkq1fB5w7Igy79l/xYKJDVhuCm3JMJSQwIAbREcJdDu9q9RskNTr3ypoS2M
JQqJC40Okf0cXfCGNhbSBpjhXE+XrhAiHYy82sOBDVcEhkaLbnkTXjuf6E5C4bZC
mLMVDpBY1nL04k8iCd/78w3LkPPZDzC38jW2vJp0rzGIprmIAL6W0iFe4Kmub114
lLQdLIirU850UTWYU0pHgWL1RFihvQbxIbdTNWMseySAy0p9PmTxD4mlOyZxRnVV
ryvtoMSLjmPcAMf737+ZZzpFGWNuRtCOqaFNlStrYr+JMVGKRiBf9QXGdKbnrG3/
kY0KXFK9TzeRZGvgcNuj94U2cloicmIGIA//dA/4vc3BtBUGOuHjcxnQr/iJm6Gj
P+JAr7MjLIvEEWI+NVAnEaKJF4UvEHFY0k65AJc7UESj0wdk+Zj7BoxzSpy2NfFD
spYnTSEjRWqysOwdtbFzFeZHg2vly9oHWBqn8UZN1gQWnhTRVNkuQio3FlHJ0UoU
TU1FHqlICOCDoc6TwL6RYsua3OFCpr7b7iPo/qSWFMgIy5+sJLfxY7YbhUIdqRhi
T8NrNymJxejAGTzgkeVroMJAQmLD+Jv/MKwG1gsNBvGI9+EGOjLJoJr49dQcrTkV
0FsZ4ChD41Aa3QCB2ytNOKl6PtKJpwOcp9WmYwfH6jhUCUGzCVHOcJyndOkDDuA+
j4bxxKnef4ht3iiso0DExTNcG2YewHx3zfvLyNZL4D06s/alDGgc/rIL2KhOhmiw
EJlrSLziqUJQxGeVhXrCdlolFdksq/F1YdU9mkNxJsJk7I+LldY8TYBUrlwWWxcp
Tu27GUDrf/LCPK05/yDlnpHv1JplyEADg8InGasonaV9lkTwaZP5l2x6AsF+RaCy
47WEoHF1OsWzdIcTgY2D/e9Ivc1XK4x/OurZ4lva+bLNbqoEeGGSZY2Tu2LqPPGf
LcMI2J8ZFsT5VcwHK67WHau4sjt8hNubAJW61Nl0Tyjag+a1slekm4hHLbHCO6BW
hjRBqQi7zxDox8s=
=Gmjb
-----END PGP PUBLIC KEY BLOCK-----
VWPUBKEY
}

print_banner >&3
printf '  Installing VoxyWatch securely...\n' >&3
_progress_draw "$VW_PROGRESS"

# ── Pre-flight checks ─────────────────────────────────────────────────────────
[ "$EUID" -ne 0 ] && err "Must run as root:  curl -fsSL https://raw.githubusercontent.com/${GITHUB_ORG}/${GITHUB_REPO}/main/install.sh | sudo bash"
command -v curl    &>/dev/null || err "curl is required:  apt install curl   or   yum install curl"
command -v python3 &>/dev/null || err "python3 is required:  apt install python3   or   yum install python3"
# sudo se usa para correr psql como los roles postgres/voxywatch (auth peer). Sin él, el
# provisioning fallaría A MITAD (cluster creado, sin esquema) → chequeo fail-fast aquí.
command -v sudo    &>/dev/null || err "sudo is required:  apt install sudo   or   yum install sudo"
source /etc/os-release 2>/dev/null || err "Could not identify this Linux distribution"
OS_ID="${ID:-unknown}"
OS_VERSION_ID="${VERSION_ID:-unknown}"
PG_BIN_DIR="/usr/bin"
case "$OS_ID" in
  debian)
    case "${OS_VERSION_ID%%.*}" in 12|13) ;; *) err "Unsupported Debian version: ${OS_VERSION_ID}. Certified: 12 and 13." ;; esac
    OS_FAMILY="deb"
    ;;
  ubuntu)
    case "$OS_VERSION_ID" in 22.04|24.04) ;; *) err "Unsupported Ubuntu version: ${OS_VERSION_ID}. Certified: 22.04 and 24.04." ;; esac
    OS_FAMILY="deb"
    ;;
  amzn)
    [ "${OS_VERSION_ID%%.*}" = "2023" ] || err "Unsupported Amazon Linux version: ${OS_VERSION_ID}. Certified: 2023."
    OS_FAMILY="rpm"
    ;;
  rocky)
    [ "$OS_VERSION_ID" = "10.2" ] && [ "$(uname -m)" = "x86_64" ] \
      || err "Unsupported Rocky Linux platform: ${OS_VERSION_ID}/$(uname -m). Allowed: 10.2 x86_64."
    OS_FAMILY="rpm"
    PG_BIN_DIR="/usr/pgsql-17/bin"
    ;;
  *) err "Unsupported Linux distribution: ${OS_ID} ${OS_VERSION_ID}. Supported: Debian, Ubuntu, Amazon Linux 2023 and Rocky Linux 10.2 x86_64." ;;
esac
PG_PSQL="${PG_BIN_DIR}/psql"
PG_ISREADY="${PG_BIN_DIR}/pg_isready"

# ── Mutex de instalación (v2.0.4) ─────────────────────────────────────────────
# Evita que dos instalaciones/actualizaciones corran a la vez (p.ej. un update lanzado
# desde el portal —POST /api/update— y una instalación manual simultánea).
# Un solape provocó servicios caídos: un run hacía 'systemctl stop' mientras
# el otro ya había arrancado el portal, y el segundo 'install' del binario en uso
# fallaba (set -e → aborto antes de re-arrancar). Con el lock, el segundo sale limpio.
if command -v flock &>/dev/null; then
  # Scope stderr suppression: exec's redirection must not hide later diagnostics.
  { exec 9>"/run/voxywatch-install.lock"; } 2>/dev/null || exec 9>"/tmp/voxywatch-install.lock"
  if ! flock -n 9; then
    err "Another VoxyWatch install/update is already running — aborting to avoid a clash. Retry in a few minutes."
  fi
fi

# ── Parse arguments ───────────────────────────────────────────────────────────
VERSION=""
PIN_SHA256=""
PIN_SIGNATURE_SHA256=""
PIN_ARCHITECTURE=""
PINNED_RELEASE=0
PRIOR_VERSION=""
PRIOR_SHA256=""
LOCAL_RELEASE_DIR=""
LOCAL_FRESH_RELEASE=0
COLD_PREPARATION_ONLY=0
RESUME_INITIALIZATION=0
PORT_ARG=""
HTTPS_MODE_ARG=""
HTTPS_HOST_ARG=""
UPDATE_MODE=0
REFRESH_EXTERNAL_DEPS=0
PREVIOUS_VERSION=""
EXISTING_INSTALL=0
_need_arg() {
  [ $# -ge 2 ] && [ -n "${2:-}" ] && [[ "$2" != --* ]] \
    || err "Option $1 requires a value"
}
while [ $# -gt 0 ]; do
  case "$1" in
    --update)  UPDATE_MODE=1; shift ;;
    --refresh-external-dependencies) REFRESH_EXTERNAL_DEPS=1; shift ;;
    --version) _need_arg "$@"; VERSION="$2"; shift 2 ;;
    --expected-sha256) _need_arg "$@"; PIN_SHA256="$2"; shift 2 ;;
    --expected-signature-sha256) _need_arg "$@"; PIN_SIGNATURE_SHA256="$2"; shift 2 ;;
    --expected-architecture) _need_arg "$@"; PIN_ARCHITECTURE="$2"; shift 2 ;;
    --prior-version) _need_arg "$@"; PRIOR_VERSION="$2"; shift 2 ;;
    --prior-sha256) _need_arg "$@"; PRIOR_SHA256="$2"; shift 2 ;;
    --local-release-dir) _need_arg "$@"; LOCAL_RELEASE_DIR="$2"; shift 2 ;;
    --fresh-local-release) LOCAL_FRESH_RELEASE=1; shift ;;
    --prepare-cold-profile) COLD_PREPARATION_ONLY=1; shift ;;
    --resume-initialization) RESUME_INITIALIZATION=1; shift ;;
    --port)    _need_arg "$@"; PORT_ARG="$2"; shift 2 ;;
    --https-mode) _need_arg "$@"; HTTPS_MODE_ARG="$2"; shift 2 ;;
    --https-host) _need_arg "$@"; HTTPS_HOST_ARG="$2"; shift 2 ;;
    --service-control) _need_arg "$@"; SERVICE_CONTROL_ARG="$2"; shift 2 ;;
    --replica-dsn) _need_arg "$@"; REPLICA_DSN="$2"; shift 2 ;;
    *) err "Unknown option: $1" ;;
  esac
done
if [ -n "$PRIOR_VERSION$PRIOR_SHA256" ]; then
  [[ "$PRIOR_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$PRIOR_SHA256" =~ ^[0-9a-f]{64}$ ]] \
    || err "Prior runtime requires its exact authorized version and artifact SHA-256"
fi
# Identidad fijada por un operador: nunca degradar a latest ante un pin incompleto.
if [ -n "$PIN_SHA256$PIN_SIGNATURE_SHA256$PIN_ARCHITECTURE" ]; then
  [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$PIN_SHA256" =~ ^[0-9a-f]{64}$ && "$PIN_SIGNATURE_SHA256" =~ ^[0-9a-f]{64}$ ]] \
    || err "Pinned release requires version, artifact SHA-256 and signature SHA-256"
  [[ "$PIN_ARCHITECTURE" = linux-x64 || "$PIN_ARCHITECTURE" = linux-arm64 ]] \
    || err "Pinned release requires supported architecture"
  PINNED_RELEASE=1
  command -v flock >/dev/null || err "Pinned update requires an exclusive installer lock"
fi
if [ -n "$LOCAL_RELEASE_DIR" ]; then
  if [ "${LOCAL_FRESH_RELEASE:-0}" = 1 ]; then
    [ "$UPDATE_MODE" = 0 ] && [ "$PINNED_RELEASE" = 1 ] && [ -z "$PRIOR_VERSION$PRIOR_SHA256" ] \
      && [ "${RESUME_INITIALIZATION:-0}" = 0 ] \
      || err "A fresh local release requires exact artifact and architecture pins, without update, prior or resume options"
  else
    [ "$UPDATE_MODE" = 1 ] && [ "$PINNED_RELEASE" = 1 ] && [ -n "$PRIOR_VERSION" ] \
      || err "Local release files require a pinned update with exact prior release pins"
  fi
  [[ "$LOCAL_RELEASE_DIR" = /* ]] || err "Local release directory must be absolute"
elif [ "${LOCAL_FRESH_RELEASE:-0}" = 1 ]; then
  err "A fresh local release requires a protected absolute --local-release-dir"
fi
if [ "$COLD_PREPARATION_ONLY" = 1 ]; then
  /usr/bin/python3.13 -I -c 'import sys, importlib.util; assert sys.implementation.name == "cpython" and sys.version_info[:2] == (3, 13) and importlib.util.MAGIC_NUMBER.hex() == "f30d0d0a"' \
    || err "Cold preparation requires CPython 3.13; normal installation has no new Python requirement"
  [ "$LOCAL_FRESH_RELEASE" = 1 ] || err "Cold preparation requires an explicitly pinned clean local installation"
  [ -z "${SERVICE_CONTROL_ARG:-}" ] || [ "$SERVICE_CONTROL_ARG" = disabled ] \
    || err "Cold preparation does not enable service control or start capture"
  SERVICE_CONTROL_ARG=disabled
fi
# Explicit recovery only: a durable root operation for these exact pins is not
# an orphaned installation. Validate it before relaxing the absence classifier.
if [ "$RESUME_INITIALIZATION" = 1 ]; then
  [ "$PINNED_RELEASE" = 1 ] || err "Initialization resume requires the exact pinned target release"
  python3 - "$VERSION" "$PIN_SHA256" "$LOCAL_RELEASE_DIR" "$PRIOR_VERSION" "$PRIOR_SHA256" <<'PY' || err "No matching protected initialization operation exists"
import json, os, re, stat, sys
fd = os.open('/', os.O_RDONLY | os.O_DIRECTORY)
try:
    for part in ('var', 'lib', 'voxywatch-cli'):
        nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
        os.close(fd); fd = nxt
        s = os.fstat(fd)
        assert s.st_uid == 0 and not s.st_mode & 0o022
    f = os.open('local-processing-installation.json', os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    with os.fdopen(f, 'rb') as stream:
        s = os.fstat(stream.fileno())
        assert stat.S_ISREG(s.st_mode) and s.st_uid == 0 and s.st_nlink == 1 and not s.st_mode & 0o077 and s.st_size <= 16384
        r = json.loads(stream.read(16385))
    assert set(r) == {'version','operationId','authorityEpoch','target','prior','authorizationBootId'}
    assert r['version'] == 1 and r['target']['version'] == sys.argv[1] and r['target']['artifactSha256'] == sys.argv[2]
    if sys.argv[3]:
        assert r['prior'] == {'priorVersion': sys.argv[4], 'priorArtifactSha256': sys.argv[5]}
    if r['prior'] is not None:
        assert os.path.isfile('/etc/voxywatch/voxywatch.conf') and not os.path.islink('/etc/voxywatch/voxywatch.conf')
    for key in ('operationId','authorityEpoch'):
        assert re.fullmatch(r'[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}', r[key])
finally:
    os.close(fd)
PY
fi
# The installed configuration, not the caller's flags, is authoritative. This
# also covers the documented curl | bash reinstall without --update.
if [ -L "$CONF_FILE" ]; then
  err "Installed configuration must not be a symbolic link; restore a regular voxywatch.conf before retrying"
elif [ -f "$CONF_FILE" ]; then
  [ -r "$CONF_FILE" ] || err "Installed configuration is unreadable; restore access before retrying"
  [ "${LOCAL_FRESH_RELEASE:-0}" != 1 ] || err "Fresh local release refused: an installation already exists"
  UPDATE_MODE=1
elif [ "${RESUME_INITIALIZATION:-0}" = 1 ]; then
  : # Exact root journal proven above; preserve its operation, never call it fresh.
elif [ -e "$INSTALL_DIR" ] || [ -L "$INSTALL_DIR" ] || [ -e "$CONF_FILE" ]; then
  err "Existing installation has no readable regular configuration; restore voxywatch.conf before retrying"
else
  # Missing binaries/configuration are not evidence of a new installation.
  # Preserve orphaned data, authority receipts and dedicated service/DB state;
  # never let a repair silently become first-run provisioning.
  for _prior_path in "$CONF_DIR" "$DATA_DIR" /etc/voxywatch-cold /var/lib/voxywatch-cluster-config /var/lib/voxywatch-cli \
    /etc/"${DB_ENGINE}"/*/voxywatch /var/lib/"${DB_ENGINE}"/*/voxywatch /var/lib/pgsql/voxywatch; do
    if [ -e "$_prior_path" ] || [ -L "$_prior_path" ]; then
      err "Prior VoxyWatch state exists without installed configuration; restore the installation before retrying"
    fi
  done
  # A deleted unit file can still have a live/cached systemd service. Only an
  # explicit not-found result is absence; errors and empty output are unknown.
  for _prior_unit in voxywatch.service voxywatch-node.service voxywatch-sniffer.service voxywatch-srs.service \
    voxywatch-probe.service voxywatch-capture-agent.service voxywatch-agentic.service voxywatch-"${DB_ENGINE}".service \
    voxywatch-apply-update.service voxywatch-apply-web-access.service voxywatch-apply-transcript-storage.service \
    voxywatch-update.service voxywatch-update.timer; do
    for _prior_unit_dir in /etc/systemd/system /run/systemd/system /usr/lib/systemd/system /lib/systemd/system; do
      for _prior_path in "${_prior_unit_dir}/${_prior_unit}" "${_prior_unit_dir}/${_prior_unit}.d"; do
        if [ -e "$_prior_path" ] || [ -L "$_prior_path" ]; then
          err "Prior VoxyWatch unit exists without installed configuration; restore the installation before retrying"
        fi
      done
    done
    _prior_load="$(timeout 5s systemctl show --property=LoadState,ActiveState "${_prior_unit}" 2>/dev/null)" \
      || err "Cannot establish absence of prior VoxyWatch services; installation was not started"
    case "$_prior_load" in
      $'LoadState=not-found\nActiveState=inactive'|$'ActiveState=inactive\nLoadState=not-found') ;;
      *) err "Prior VoxyWatch service state is present or unknown; restore the installation before retrying" ;;
    esac
  done
  unset _prior_path _prior_unit _prior_unit_dir _prior_load
fi
[ "$REFRESH_EXTERNAL_DEPS" = "0" ] || [ "$UPDATE_MODE" = "1" ] \
  || err "--refresh-external-dependencies requires --update and a planned maintenance window"
[ -z "$HTTPS_MODE_ARG" ] || [ "$UPDATE_MODE" = "0" ] || [ "$REFRESH_EXTERNAL_DEPS" = "1" ] \
  || err "Changing HTTPS mode during an update requires --refresh-external-dependencies"
[ -z "$HTTPS_HOST_ARG" ] || [ -n "$HTTPS_MODE_ARG" ] \
  || err "--https-host requires --https-mode public or --https-mode internal"
[ "$HTTPS_MODE_ARG" != "legacy" ] || err "--https-mode accepts only public or internal"

# This pre-download guard cannot depend on the newly distributed helper: an
# installed older helper may not support its migration subcommand yet. Admit
# only the complete generated override matching installed data; custom keys,
# uploaded certificates and unknown overrides remain protected.
_web_access_dropin_is_generated() {
  command python3 - "$CONF_FILE" /etc/systemd/system/voxywatch.service.d/web-access.conf <<'WEB_ACCESS_GUARD_PY'
import os, re, stat, sys, ipaddress
def exact_host(value):
    if not value or len(value) > 253 or re.search(r'[\s/%@]', value):
        raise ValueError('invalid host')
    try:
        if str(ipaddress.ip_address(value)) != value:
            raise ValueError('noncanonical address')
    except ValueError:
        if re.fullmatch(r'[\d.]+', value) or not all(re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', label) for label in value.split('.')):
            raise ValueError('invalid host')
    return value
def bounded(file, maximum):
    fd = os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size > maximum:
            raise ValueError('unsafe configuration')
        raw = os.read(fd, maximum + 1)
        if len(raw) > maximum:
            raise ValueError('oversized configuration')
        return raw.decode('utf-8')
    finally:
        os.close(fd)
try:
    lines = bounded(sys.argv[1], 16384).splitlines()
    def field(name, optional=False):
        values = [line[len(name)+1:] for line in lines if line.startswith(name + '=')]
        if len(values) != 1 and not (optional and not values):
            raise ValueError('ambiguous configuration')
        return values[0] if values else ''
    mode, host, aliases = field('HTTPS_MODE'), field('HTTPS_HOST'), field('HTTPS_ALIASES', True)
    exact_host(host)
    if (mode not in ('internal', 'public')
            or len(aliases) > 736 or not re.fullmatch(r'[0-9a-fA-F:.,]*', aliases)):
        raise ValueError('invalid configuration')
    legacy = f'[Service]\nEnvironment=VOXYWATCH_HTTPS_MODE={mode}\nEnvironment=VOXYWATCH_HTTPS_HOST={host}\n'
    current = legacy.replace('[Service]\n', '[Service]\nEnvironment=VOXYWATCH_BIND_HOST=127.0.0.1\n') + f'Environment=VOXYWATCH_HTTPS_ALIASES={aliases}\n'
    shapes = [legacy, current]
    policy, allowed = field('HTTPS_ACCESS_POLICY', True), field('HTTPS_ALLOWED_HOSTS', True)
    if policy:
        hosts = allowed.split(',') if allowed else []
        if policy not in ('open', 'restricted') or len(hosts) > 32 or len(set(hosts)) != len(hosts):
            raise ValueError('invalid policy')
        for value in hosts:
            exact_host(value)
        shapes = [current + f'Environment=VOXYWATCH_HTTPS_ACCESS_POLICY={policy}\nEnvironment=VOXYWATCH_HTTPS_ALLOWED_HOSTS={allowed}\n']
    elif allowed or any(line.startswith('HTTPS_ACCESS_POLICY=') for line in lines):
        raise ValueError('missing policy')
    raise SystemExit(0 if bounded(sys.argv[2], 16384) in shapes else 1)
except (OSError, ValueError):
    raise SystemExit(1)
WEB_ACCESS_GUARD_PY
}
if [ "$UPDATE_MODE" = "1" ] && { [ -n "$HTTPS_MODE_ARG" ] || [ -n "$PORT_ARG" ]; }; then
  if [ -e "${DATA_DIR:-/var/lib/voxywatch}/voxywatch.crt" ] \
     || [ -e "${DATA_DIR:-/var/lib/voxywatch}/voxywatch.key" ] \
     || { { [ -e /etc/systemd/system/voxywatch.service.d/web-access.conf ] || [ -L /etc/systemd/system/voxywatch.service.d/web-access.conf ]; } \
          && ! _web_access_dropin_is_generated; } \
     || { [ -f /etc/caddy/Caddyfile ] && awk '
       /^[[:space:]]*tls[[:space:]]/ && $2 != "internal" { custom = 1 }
       END { exit !custom }
     ' /etc/caddy/Caddyfile; }; then
    err "Existing Web Access/TLS configuration must be migrated through Settings > Web Access; CLI migration was not applied"
  fi
fi

# Read the installed version as data before replacing any files. This is used
# only for the update completion summary; never source the root-owned config.
if [ "$UPDATE_MODE" = "1" ] && [ -f "$CONF_FILE" ]; then
  EXISTING_INSTALL=1
  PREVIOUS_VERSION="$(grep -oE '^VERSION=[0-9]+\.[0-9]+\.[0-9]+$' "$CONF_FILE" 2>/dev/null | tail -1 | cut -d= -f2 || true)"
fi

# P2 (opt-in): réplica de lectura. Si se pasa --replica-dsn o está la env VOXYWATCH_DB_REPLICA_DSN,
# el portal enruta sus LECTURAS (UI/métricas/CDR) a la réplica; escrituras e ingesta van al primario.
# Replication is configured separately by the customer; this option only supplies its DSN.
REPLICA_DSN="${REPLICA_DSN:-${VOXYWATCH_DB_REPLICA_DSN:-}}"
REPLICA_ENV=""
if [ -n "$REPLICA_DSN" ]; then
  [[ "$REPLICA_DSN" != *$'\n'* && "$REPLICA_DSN" != *$'\r'* ]] \
    || err "Invalid replica DSN: multiline values are not supported"
  # Quote for systemd, not shell; do not expand specifiers or log the DSN.
  _replica_escaped="${REPLICA_DSN//\\/\\\\}"
  _replica_escaped="${_replica_escaped//\"/\\\"}"
  _replica_escaped="${_replica_escaped//%/%%}"
  REPLICA_ENV="Environment=\"VOXYWATCH_DB_REPLICA_DSN=${_replica_escaped}\""
  unset _replica_escaped
elif [ "$UPDATE_MODE" = "1" ] && [ -f /etc/systemd/system/voxywatch.service ]; then
  # Recover only the installer-generated directive, never source a unit, query
  # the effective environment (which exposes secrets), or import ExecStart.
  REPLICA_ENV="$(awk '
    /^\[/ { service = ($0 == "[Service]") }
    service && /^Environment="?VOXYWATCH_DB_REPLICA_DSN=/ { value = $0 }
    END { if (value != "") print value }
  ' /etc/systemd/system/voxywatch.service)"
  [[ "$REPLICA_ENV" != *\\ && "$REPLICA_ENV" != *$'\r'* ]] \
    || err "Unsupported replica directive; move replica configuration to a systemd drop-in before retrying"
fi

# Install the mandatory verifier only after arguments and the install mutex have
# been validated, but before any release metadata or artifact is downloaded.
ensure_gpg

# ── Fetch latest version and asset info ───────────────────────────────────────
info "Fetching signed release metadata..."
case "$(uname -m)" in
  x86_64|amd64) RELEASE_ARCH="x64" ;;
  aarch64|arm64) RELEASE_ARCH="arm64" ;;
  *) err "Unsupported CPU architecture: $(uname -m). Supported: x86_64 and ARM64." ;;
esac
MANIFEST_PLATFORM="linux_${RELEASE_ARCH}"
if [ "$PINNED_RELEASE" = "1" ]; then
  [ "$PIN_ARCHITECTURE" = "linux-${RELEASE_ARCH}" ] || err "Pinned architecture does not match this host"
  if [ "${LOCAL_FRESH_RELEASE:-0}" = 1 ]; then
    [ "$UPDATE_MODE" = 0 ] && [ -z "$PREVIOUS_VERSION" ] || err "Fresh local release refused: predecessor detected"
  else
    [ "$UPDATE_MODE" = "1" ] && [[ "$PREVIOUS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
      || err "Pinned update requires a known installed version"
    [ -z "${LOCAL_RELEASE_DIR:-}" ] || [ "${RESUME_INITIALIZATION:-0}" = 1 ] || [ "$PRIOR_VERSION" = "$PREVIOUS_VERSION" ] \
      || err "Pinned local update must name the installed predecessor version"
  fi
  MANIFEST_VERSION="$VERSION"
  if [ -n "$PREVIOUS_VERSION" ] && [ "$(printf '%s\n%s\n' "$PREVIOUS_VERSION" "$VERSION" | sort -V | head -1)" != "$PREVIOUS_VERSION" ]; then
    err "Pinned release is older than the installed version; downgrade is not allowed"
  fi
  EXPECTED_SHA256="$PIN_SHA256"
  EXPECTED_ASSET_URL="${RELEASES_BASE}/v${VERSION}/voxywatch-v${VERSION}-linux-${RELEASE_ARCH}.tar.gz"
  EXPECTED_SIG_URL="${EXPECTED_ASSET_URL}.asc"
else
MANIFEST_JSON=$(curl -fsSL --max-time 15 "$VERSION_MANIFEST" 2>/dev/null \
  || err "Could not fetch version manifest from ${VERSION_MANIFEST}")
MANIFEST_VERSION=$(echo "$MANIFEST_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)['version'])" 2>/dev/null \
  || err "Could not parse version from manifest")
EXPECTED_SHA256=$(echo "$MANIFEST_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)[sys.argv[1]]['sha256'])" "$MANIFEST_PLATFORM" 2>/dev/null \
  || err "Manifest has no ${MANIFEST_PLATFORM}.sha256")
EXPECTED_ASSET_URL=$(echo "$MANIFEST_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)[sys.argv[1]]['url'])" "$MANIFEST_PLATFORM" 2>/dev/null \
  || err "Manifest has no ${MANIFEST_PLATFORM}.url")
EXPECTED_SIG_URL=$(echo "$MANIFEST_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)[sys.argv[1]]['signature'])" "$MANIFEST_PLATFORM" 2>/dev/null \
  || err "Manifest has no ${MANIFEST_PLATFORM}.signature")
fi
[ -n "$VERSION" ] || VERSION="$MANIFEST_VERSION"
[ "$VERSION" = "$MANIFEST_VERSION" ] \
  || err "Version ${VERSION} is not the authenticated channel version (${MANIFEST_VERSION}). Refusing unsigned manual install."
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || err "Invalid release version in manifest: ${VERSION}"
[[ "$EXPECTED_SHA256" =~ ^[0-9a-fA-F]{64}$ ]] || err "Invalid or missing SHA-256 in manifest"
[[ "$EXPECTED_SIG_URL" =~ ^https:// ]] || err "Invalid or missing HTTPS signature URL in manifest"
ok "Version to install: v${VERSION} (${RELEASE_ARCH})"

# ── Internal backend port ─────────────────────────────────────────────────────
# Fresh installs always use the safe loopback default. It is not an operator-facing
# choice: users enter through Caddy on HTTPS/443. --port remains an advanced option
# for automation and updates preserve an existing installation.
if [ -n "$PORT_ARG" ]; then
  PORT="$PORT_ARG"
elif [ "$UPDATE_MODE" = "1" ] && [ -f "$CONF_FILE" ]; then
  # Preserve the installed listener unless the operator explicitly migrates it
  # with --port. Parse the root-owned config as data; never source shell code.
  PORT="$(sed -n 's/^PORT=//p' "$CONF_FILE" | tail -1)"
  [ -n "$PORT" ] || err "Installed PORT is missing or invalid; restore configuration or specify --port"
else
  PORT="3080"
fi
# Bound the decimal string before arithmetic: shell integer overflow must never
# turn an invalid installed listener into an accepted port. Treat leading zeros
# as decimal, not octal, and normalize the value sent to every consumer.
if [[ ! "$PORT" =~ ^[0-9]{1,5}$ ]] || (( 10#$PORT < 1 || 10#$PORT > 65535 )); then
  [ "$UPDATE_MODE" = "0" ] || err "Installed or requested PORT is invalid; no listener change was applied"
  warn "Invalid port '${PORT}' — using default 3080"
  PORT="3080"
fi
PORT="$((10#$PORT))"
[ -z "$PORT_ARG" ] || ok "Advanced internal backend port: ${PORT} (HTTPS remains on 443)"

# Public domains use Caddy Automatic HTTPS. Private hostnames/IPs use Caddy's
# internal CA. HTTPS is not optional on fresh installs; PORT remains a loopback
# backend and is never the operator-facing URL.
_valid_https_host() {
  python3 - "$1" <<'HTTPS_HOST_PY'
import ipaddress, re, sys
host = sys.argv[1]
if not host or len(host) > 253 or re.search(r'[\s/%@\[\]]', host):
    raise SystemExit(1)
try:
    ipaddress.ip_address(host)
except ValueError:
    if re.fullmatch(r'[\d.]+', host) or not all(re.fullmatch(r'[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?', label) for label in host.split('.')):
        raise SystemExit(1)
HTTPS_HOST_PY
}
_valid_public_https_host() {
  _valid_https_host "$1" \
    && [[ "$1" == *.* ]] \
    && [[ "$1" != *:* ]] \
    && [[ ! "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]
}
_detected_private_host() {
  local candidate
  candidate="$(hostname -I 2>/dev/null | awk '!seen {for(i=1;i<=NF;i++) if ($i ~ /\./ && $i !~ /^127\./) {print $i; seen=1; break}}')"
  _valid_https_host "$candidate" && { printf '%s' "$candidate"; return; }
  candidate="$(hostname -f 2>/dev/null || true)"
  _valid_https_host "$candidate" && [ "$candidate" != localhost ] && { printf '%s' "$candidate"; return; }
}
_read_tty_line() {
  local prompt="$1" default_value="${2:-}" input=""
  printf "  %s" "$prompt" >&2
  IFS= read -r input </dev/tty 2>/dev/null || return 1
  printf '%s' "${input:-$default_value}"
}

HTTPS_MODE=""
HTTPS_HOST=""
HTTPS_PREVIOUS_MODE=""
HTTPS_PREVIOUS_HOST=""
HTTPS_PREVIOUS_PORT=""
if [ "$UPDATE_MODE" = "1" ] && [ -f "$CONF_FILE" ]; then
  HTTPS_PREVIOUS_MODE="$(sed -n 's/^HTTPS_MODE=//p' "$CONF_FILE" | tail -1)"
  HTTPS_PREVIOUS_HOST="$(sed -n 's/^HTTPS_HOST=//p' "$CONF_FILE" | tail -1)"
  HTTPS_PREVIOUS_PORT="$(sed -n 's/^PORT=//p' "$CONF_FILE" | tail -1)"
fi
if [ "$UPDATE_MODE" = "1" ] && [ -f "$CONF_FILE" ] && [ -z "$HTTPS_MODE_ARG" ]; then
  HTTPS_MODE="$(sed -n 's/^HTTPS_MODE=//p' "$CONF_FILE" | tail -1)"
  HTTPS_HOST="$(sed -n 's/^HTTPS_HOST=//p' "$CONF_FILE" | tail -1)"
elif [ -n "$HTTPS_MODE_ARG" ]; then
  HTTPS_MODE="$HTTPS_MODE_ARG"
  HTTPS_HOST="$HTTPS_HOST_ARG"
else
  HTTPS_MODE="internal"
  HTTPS_HOST="$HTTPS_HOST_ARG"
  # Fresh installs must be immediately reachable without asking the operator to
  # make a DNS/certificate decision mid-install. Start with the detected private
  # address and Caddy's internal CA; public-domain access is configured later in
  # Settings → Web Access. Automation may still opt in explicitly with
  # --https-mode public --https-host <fqdn>.
  [ -n "$HTTPS_HOST" ] || HTTPS_HOST="$(_detected_private_host)"
  [ -n "$HTTPS_HOST" ] \
    || err "Could not detect a private hostname/IP; rerun with --https-mode internal --https-host <address>"
fi
[ -n "$HTTPS_MODE" ] || HTTPS_MODE="legacy"
case "$HTTPS_MODE" in public|internal|legacy) ;; *) err "Invalid HTTPS mode: use public or internal" ;; esac
if [ "$UPDATE_MODE" = "1" ] && [ -n "$PORT_ARG" ] && [ "$HTTPS_MODE" != "legacy" ] \
   && [ "$REFRESH_EXTERNAL_DEPS" != "1" ]; then
  err "Changing the internal portal port behind managed HTTPS requires --refresh-external-dependencies"
fi
if [ "$HTTPS_MODE" != "legacy" ]; then
  if [ "$UPDATE_MODE" = "1" ] && [ -z "$HTTPS_MODE_ARG" ] && [ -z "$HTTPS_HOST" ]; then
    err "Installed HTTPS host is missing; restore configuration before retrying"
  fi
  if [ -z "$HTTPS_HOST" ] && [ "$HTTPS_MODE" = "public" ]; then
    err "Public HTTPS requires --https-host with a DNS name that points to this server"
  fi
  [ -n "$HTTPS_HOST" ] || HTTPS_HOST="$(_detected_private_host)"
  _valid_https_host "$HTTPS_HOST" || err "Invalid HTTPS hostname/IP"
  HTTPS_AUTHORITY="$HTTPS_HOST"
  [[ "$HTTPS_HOST" != *:* ]] || HTTPS_AUTHORITY="[$HTTPS_HOST]"
  if [ "$HTTPS_MODE" = "public" ]; then
    _valid_public_https_host "$HTTPS_HOST" \
      || err "Public HTTPS requires a fully-qualified DNS name, not an IP address"
    ok "Portal URL: https://${HTTPS_AUTHORITY} (publicly trusted certificate)"
    info "Before opening it: point DNS to this server and allow inbound TCP 80 and 443"
  else
    ok "Portal URL: https://${HTTPS_AUTHORITY} (private Caddy certificate)"
    info "Before opening it: allow inbound TCP 443 and trust Caddy's root certificate on each client"
  fi
else
  warn "Legacy HTTPS compatibility is preserved for this update. The HTTP backend may remain network-accessible until you migrate to --https-mode public or internal. Diagnostics will report this as critical when the listener is not loopback-only."
fi
echo ""

# ── Service control permission (enabled by default per install/update) ────────
# Lets the unprivileged ${SERVICE_USER} user restart its OWN services and apply
# signed updates from the web portal — a scoped, non-root grant (see the generated
# enable-service-control.sh for exactly what it allows).
_service_control_choice() {
  case "${1:-yes}" in
    yes|enabled|y) printf 'yes' ;;
    no|disabled|n) printf 'no' ;;
    *) return 2 ;;
  esac
}

SERVICE_CONTROL="yes"
if [ -n "${SERVICE_CONTROL_ARG:-}" ]; then
  SERVICE_CONTROL="$(_service_control_choice "$SERVICE_CONTROL_ARG")" \
    || err "--service-control accepts only yes or no"
fi
if [ "$SERVICE_CONTROL" = "yes" ]; then
  ok "Portal service control: enabled (scoped restarts and signed updates)"

  # systemd delegates unprivileged D-Bus authorization to polkit. Minimal Debian
  # images may have systemd but no polkit daemon at all; merely writing a rule
  # then looks configured while every busctl StartUnit is rejected as denied.
  # Install it before touching product files so an apt failure cannot leave a
  # half-updated VoxyWatch installation.
  if ! command -v pkaction &>/dev/null; then
    info "Installing polkit for scoped portal service control..."
    if [ "$OS_FAMILY" = "deb" ]; then
      apt-get update >/dev/null 2>&1 || true
      apt-get install -y polkitd >/dev/null 2>&1 \
        || apt-get install -y policykit-1 >/dev/null 2>&1 \
        || err "Could not install polkit; disable service control or install polkit manually"
    else
      dnf install -y polkit >/dev/null 2>&1 \
        || err "Could not install polkit; disable service control or install polkit manually"
    fi
  fi
  command -v pkaction &>/dev/null \
    || err "Service control was requested but polkit is not available"
  ok "polkit available for scoped D-Bus authorization"
else
  ok "Portal service control: disabled by advanced option (manual restarts and updates)"
fi
echo ""

# BEGIN pinned local release staging
_stage_local_release_files() {
  python3 - "$1" "$2" "$3" <<'LOCAL_RELEASE_PY'
import os, re, shutil, stat, sys

directory, archive, stage = sys.argv[1:]
parts = directory.removeprefix('/').split('/')
if not directory.startswith('/') or any(p in ('', '.', '..') for p in parts):
    sys.exit('Invalid local release directory')
if not re.fullmatch(r'voxywatch-v[0-9]+\.[0-9]+\.[0-9]+-linux-(x64|arm64)\.tar\.gz', archive):
    sys.exit('Invalid local release filename')

# Use descriptor-relative opens so that checking ownership and copying always
# refer to the same objects. Never follow symlinks or wait on an input FIFO.
try:
    fd = os.open('/', os.O_RDONLY | os.O_DIRECTORY)
    for part in parts:
        next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
        os.close(fd)
        fd = next_fd
        info = os.fstat(fd)
        if info.st_uid != 0 or info.st_mode & 0o022:
            raise ValueError('insecure directory')
    for name in (archive, archive + '.asc'):
        source = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
        with os.fdopen(source, 'rb') as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022:
                raise ValueError('insecure input')
            dest = os.open(os.path.join(stage, name), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(dest, 'wb') as output:
                shutil.copyfileobj(stream, output, 1024 * 1024)
    os.close(fd)
except (OSError, ValueError):
    sys.exit('Local release inputs must be protected root-owned directories and regular files')
LOCAL_RELEASE_PY
}
# END pinned local release staging

# ── Stage tarball ─────────────────────────────────────────────────────────────
TARBALL_NAME="voxywatch-v${VERSION}-linux-${RELEASE_ARCH}.tar.gz"
TARBALL_DIR="voxywatch-v${VERSION}-linux-${RELEASE_ARCH}"
DOWNLOAD_URL="${RELEASES_BASE}/v${VERSION}/${TARBALL_NAME}"
[ "$EXPECTED_ASSET_URL" = "$DOWNLOAD_URL" ] \
  || err "Manifest asset URL does not match the selected version and architecture"
[ "$EXPECTED_SIG_URL" = "${DOWNLOAD_URL}.asc" ] \
  || err "Manifest signature URL does not match the selected release asset"

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

if [ -n "$LOCAL_RELEASE_DIR" ]; then
  info "Staging pinned local release files..."
  _stage_local_release_files "$LOCAL_RELEASE_DIR" "$TARBALL_NAME" "$TMPDIR" \
    || err "Could not stage pinned local release files"
else
  info "Downloading ${TARBALL_NAME}..."
  curl -fsSL --connect-timeout 15 --max-time 600 --retry 2 --progress-bar \
    "$DOWNLOAD_URL" -o "${TMPDIR}/${TARBALL_NAME}" \
    || err "Failed to download ${DOWNLOAD_URL}"
fi
ok "Package staged: $(du -sh "${TMPDIR}/${TARBALL_NAME}" | cut -f1)"

# ── Verify SHA-256 ────────────────────────────────────────────────────────────
ACTUAL_SHA256=$(python3 - "${TMPDIR}/${TARBALL_NAME}" <<'PY'
import hashlib
import sys

digest = hashlib.sha256()
with open(sys.argv[1], "rb") as source:
    for chunk in iter(lambda: source.read(1024 * 1024), b""):
        digest.update(chunk)
print(digest.hexdigest())
PY
)
if [ "$EXPECTED_SHA256" != "$ACTUAL_SHA256" ]; then
  err "SHA-256 mismatch — package may be corrupted or tampered with.
    Expected: ${EXPECTED_SHA256}
    Got:      ${ACTUAL_SHA256}"
fi
ok "SHA-256 verified: ${ACTUAL_SHA256:0:16}…"

# ── Verify GPG signature (defensa en profundidad, más allá del SHA del manifiesto) ────────────
# El SHA viene del MISMO manifiesto que la URL → no protege si el canal se compromete. La firma
# GPG (clave privada del vendor, OFFLINE) sí: quien controle el repo/Releases no puede re-firmar.
# La firma es obligatoria y fail-closed: ausencia de URL, gpg, descarga o verificación aborta.
command -v gpg >/dev/null 2>&1 \
  || err "gpg is required to authenticate VoxyWatch releases. Install gnupg and retry."
if [ -n "${EXPECTED_SIG_URL:-}" ]; then
  if command -v gpg >/dev/null 2>&1; then
    info "Verifying GPG signature..."
    if [ -n "$LOCAL_RELEASE_DIR" ] || curl -fsSL --max-time 30 "$EXPECTED_SIG_URL" -o "${TMPDIR}/${TARBALL_NAME}.asc" 2>/dev/null; then
      if [ "$PINNED_RELEASE" = "1" ]; then
        ACTUAL_SIGNATURE_SHA256=$(sha256sum "${TMPDIR}/${TARBALL_NAME}.asc")
        ACTUAL_SIGNATURE_SHA256="${ACTUAL_SIGNATURE_SHA256%% *}"
        [ "$ACTUAL_SIGNATURE_SHA256" = "$PIN_SIGNATURE_SHA256" ] || err "Pinned signature SHA-256 mismatch"
      fi
      GNUPGHOME_TMP=$(mktemp -d); chmod 700 "$GNUPGHOME_TMP"
      _vw_release_pubkey | GNUPGHOME="$GNUPGHOME_TMP" gpg --quiet --import 2>/dev/null \
        || err "Could not import the embedded release signing key"
      if GNUPGHOME="$GNUPGHOME_TMP" gpg --quiet --verify "${TMPDIR}/${TARBALL_NAME}.asc" "${TMPDIR}/${TARBALL_NAME}" 2>/dev/null; then
        ok "GPG signature verified (VoxyWatch Release Signing Key)"
      else
        rm -rf "$GNUPGHOME_TMP"
        err "GPG signature INVALID — package tampered or wrong signing key. Aborting install."
      fi
      rm -rf "$GNUPGHOME_TMP"
    else
      err "Could not download the mandatory release signature"
    fi
  else
    err "gpg is required to authenticate VoxyWatch releases"
  fi
fi

# ── Extract ───────────────────────────────────────────────────────────────────
info "Extracting..."
tar -xzf "${TMPDIR}/${TARBALL_NAME}" -C "$TMPDIR"
EXTRACTED="${TMPDIR}/${TARBALL_DIR}"
[ -d "$EXTRACTED" ] || err "Unexpected tarball layout — expected directory: ${TARBALL_DIR}"
if ! python3 - "$EXTRACTED" "$VERSION" "$RELEASE_ARCH" <<'PY'
import hashlib, json, pathlib, re, stat, sys
root = pathlib.Path(sys.argv[1]).resolve()
manifest_path = root / 'ARTIFACT-MANIFEST.json'
data = json.loads(manifest_path.read_text())
assert data.get('version') == sys.argv[2]
assert re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', data['version'])
major = int(data['version'].split('.')[0])
assert major <= 5
assert type(data.get('schema')) is int and data['schema'] == (2 if major == 5 else 1)
assert data.get('architecture') == sys.argv[3]
assert re.fullmatch(r'[0-9a-f]{40}', str(data.get('source_commit', '')))
expected = set()
for item in data.get('entries', []):
    rel = item.get('path', '')
    assert rel and not rel.startswith('/') and '..' not in pathlib.PurePosixPath(rel).parts
    assert rel not in expected
    expected.add(rel)
    target = (root / rel).resolve()
    assert target.is_relative_to(root) and target.is_file() and not target.is_symlink()
    h = hashlib.sha256()
    with target.open('rb') as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b''):
            h.update(chunk)
    assert h.hexdigest() == item.get('sha256')
    assert target.stat().st_size == item.get('size')
    assert stat.S_IMODE(target.stat().st_mode) == item.get('mode')
actual = {p.relative_to(root).as_posix() for p in root.rglob('*') if p.is_file() and p.name != 'ARTIFACT-MANIFEST.json'}
assert actual == expected
# This asset is required by the installed UI, not just optionally served from pkg.
assert 'matrix-call-detail.js' in expected
# A prior signed first-hop artifact may lack the whole private kit. Never
# install or run a subset, even when its individual signatures/hashes match.
cold_ingress = {'cold_ingress_peer.py', 'cold_ingress_peer_table.py', 'cold_ingress_frames.py', 'cold_ingress_rtp_worker.py'}
assert (expected & cold_ingress) in (set(), cold_ingress)
compiled_cold = {name + 'c' for name in cold_ingress}
assert (expected & compiled_cold) in (set(), compiled_cold)
assert not (expected & cold_ingress and expected & compiled_cold)
if int(data['version'].split('.')[0]) >= 5:
    assert compiled_cold <= expected and not (expected & cold_ingress)
for name in expected & compiled_cold:
    with (root / name).open('rb') as compiled:
        assert compiled.read(4).hex() == 'f30d0d0a'
PY
then
  err "Artifact member integrity verification failed"
fi
ok "Extracted OK"

# Never let an old readable module shadow a newly installed sourceless module.
# Published pre-V5 installations have none; preserve unpublished test artifacts
# and require explicit reconciliation instead of deleting them during upgrade.
if [ -f "${EXTRACTED}/cold_ingress_rtp_worker.pyc" ]; then
  for _cold_source in cold_ingress_peer.py cold_ingress_peer_table.py cold_ingress_frames.py cold_ingress_rtp_worker.py; do
    [ ! -e "${INSTALL_DIR}/${_cold_source}" ] && [ ! -L "${INSTALL_DIR}/${_cold_source}" ] \
      || err "Prior cold source requires controlled reconciliation before bytecode installation"
  done
fi

# First initialization is a distinct root transaction. Persist authenticated
# predecessor/new-runtime identity BEFORE replacing binaries or stopping services.
# The initial absence check above, not missing binaries here, establishes fresh.
V5_INITIALIZATION_REQUIRED=1
command -v flock >/dev/null || err "Local initialization requires the exclusive installer lock"
INIT_TARGET=$(python3 - "${EXTRACTED}/ARTIFACT-MANIFEST.json" "$ACTUAL_SHA256" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
files = {e['path']: e['sha256'] for e in m['entries']}
print(json.dumps(dict(version=m['version'], artifactSha256=sys.argv[2],
                     portalSha256=files['voxywatch-portal'], coreSha256=files['voxywatch-go-core'])))
PY
)
_init_resume=0
if [ "$COLD_PREPARATION_ONLY" = 1 ]; then
  # This fresh mode intentionally never writes a legacy ledger or starts a
  # service. The signed installer leaves a root-owned intent before any
  # binary replacement; a later explicit activator supplies the cold proof.
  install -d -o root -g root -m 0750 /etc/voxywatch-cold
  printf '%s\n' "$INIT_TARGET" | install -o root -g root -m 0600 /dev/stdin /etc/voxywatch-cold/provisioning.json
else
printf '%s\n' "$INIT_TARGET" | "${EXTRACTED}/voxywatch-portal" --installed-initialization-resume-check \
  || _init_resume=$?
if [ "$_init_resume" = 5 ]; then
  V5_INITIALIZATION_REQUIRED=0
elif [ "$_init_resume" = 6 ]; then
  # La autorización está ligada al proceso actual. Resolverla antes de detenerlo.
  [ "${RESUME_INITIALIZATION:-0}" = 1 ] || err "Pending authorization requires explicit --resume-initialization with the same pins"
  "${EXTRACTED}/voxywatch-portal" --installed-initialization-run \
    || err "Initialization remains unconfirmed. Original runtime retained"
  V5_INITIALIZATION_REQUIRED=0
elif [ "$_init_resume" = 3 ]; then
  INIT_PRIOR=null
  if [ "$UPDATE_MODE" = 1 ]; then
    [ -n "$PRIOR_SHA256" ] && [ "$PRIOR_VERSION" = "$PREVIOUS_VERSION" ] \
      || err "First local initialization requires --prior-version and the independently authorized --prior-sha256"
    _prior_name="voxywatch-v${PRIOR_VERSION}-linux-${RELEASE_ARCH}.tar.gz"
    _prior_url="${RELEASES_BASE}/v${PRIOR_VERSION}/${_prior_name}"
    curl -fsSL --connect-timeout 15 --max-time 600 --retry 2 "$_prior_url" -o "${TMPDIR}/prior.tar.gz" \
      || err "Could not obtain the pinned prior runtime"
    curl -fsSL --connect-timeout 15 --max-time 60 "${_prior_url}.asc" -o "${TMPDIR}/prior.asc" \
      || err "Could not obtain the prior runtime signature"
    _prior_home="${TMPDIR}/prior-keys"
    mkdir -m 700 "$_prior_home"
    _vw_release_pubkey | gpg --homedir "$_prior_home" --batch --quiet --import \
      || err "Could not import the embedded vendor key"
    gpg --homedir "$_prior_home" --batch --export >"${TMPDIR}/prior-keyring.gpg"
    _prior_status=$(gpg --homedir "$_prior_home" --batch --status-fd 1 --verify "${TMPDIR}/prior.asc" "${TMPDIR}/prior.tar.gz" 2>/dev/null) \
      || err "Prior vendor signature is invalid"
    _prior_signer=$(printf '%s\n' "$_prior_status" | awk '$1=="[GNUPG:]" && $2=="VALIDSIG" {print $3}')
    INIT_PRIOR=$(python3 "${EXTRACTED}/verify-prior-runtime.py" \
      --archive "${TMPDIR}/prior.tar.gz" --signature "${TMPDIR}/prior.asc" \
      --keyring "${TMPDIR}/prior-keyring.gpg" --signer "$_prior_signer" \
      --version "$PRIOR_VERSION" --sha256 "$PRIOR_SHA256" --architecture "$RELEASE_ARCH" \
      --installed-dir "$INSTALL_DIR") || err "Installed prior runtime is not authenticated"
  elif [ -n "$PRIOR_VERSION$PRIOR_SHA256" ]; then
    err "Prior runtime pins cannot describe a fresh installation"
  fi
  python3 - "$INIT_TARGET" "$INIT_PRIOR" <<'PY' | "${EXTRACTED}/voxywatch-portal" --installed-initialization-stage \
    || err "Could not persist the root installation operation"
import json, sys
print(json.dumps(dict(target=json.loads(sys.argv[1]), prior=json.loads(sys.argv[2]))))
PY
elif [ "$_init_resume" != 0 ]; then
  err "Prior initialization requires reconciliation; runtime was not replaced"
fi
fi

# ── Create service user ───────────────────────────────────────────────────────
if ! id "$SERVICE_USER" &>/dev/null; then
  info "Creating system user '${SERVICE_USER}'..."
  useradd --system --no-create-home --shell /usr/sbin/nologin "$SERVICE_USER"
  ok "User '${SERVICE_USER}' created"
else
  ok "User '${SERVICE_USER}' already exists"
fi
if [ "$COLD_PREPARATION_ONLY" = 1 ]; then
  chgrp "$SERVICE_USER" /etc/voxywatch-cold
fi

# ── Transactional file rollback for updates ──────────────────────────────────
# Database migrations are additive and remain applied; old binaries must stay
# forward-compatible with additive schema. Customer data is never copied,
# deleted or restored here. The snapshot contains only product files, config,
# units and kernel tuning, under a root-only directory.
ROLLBACK_READY=0
ROLLBACK_ARCHIVE=""
ROLLBACK_ROOT="/var/backups/voxywatch"
LICENSE_CLI_LINK_WAS_PRESENT=0
AI_KEY_CLI_LINK_WAS_PRESENT=0
SETUP_CLI_LINK_WAS_PRESENT=0
UNIFIED_CLI_LINK_WAS_PRESENT=0
CADDY_CONFIG_WAS_PRESENT=0
WEB_ACCESS_DROPIN_WAS_PRESENT=0
CADDY_WAS_ACTIVE=0
CADDY_WAS_INSTALLED=0
CADDY_CONFIG_CHANGED=0
STORAGE_SERVICE_PRESENT=0
STORAGE_TIMER_PRESENT=0
STORAGE_MAP_PRESENT=0
STORAGE_TIMER_ENABLED=0
STORAGE_TIMER_ACTIVE=0
command -v caddy >/dev/null 2>&1 && CADDY_WAS_INSTALLED=1 || true
rollback_update() {
  if [ "${STORAGE_QUIESCED:-0}" = "1" ]; then
    python3 "${EXTRACTED}/storage-headroom-install.py" rollback --psql "$PG_PSQL" --socket "$PG_SOCKET_DIR" --port "$PG_PORT" --database "$DB_NAME" --receipt "${ROLLBACK_DIR}/storage-policy.json" \
      || warn "Compression scheduling rollback needs inspection; original policy metadata retained"
    STORAGE_QUIESCED=0
  fi
  local reason="${1:-unexpected_error}"
  [ "$ROLLBACK_READY" = "1" ] || return 0
  ROLLBACK_READY=0
  trap - ERR
  warn "Update failed (${reason}); restoring the previous VoxyWatch files..."
  systemctl stop voxywatch voxywatch-sniffer 2>/dev/null || true
  if tar -xzf "$ROLLBACK_ARCHIVE" -C /; then
    # Retain newly introduced observer artifacts privately, rather than leaving
    # a timer referring to helpers removed by file rollback.
    systemctl disable --now voxywatch-storage-observer.timer 2>/dev/null || true
    systemctl stop voxywatch-storage-observer.service 2>/dev/null || true
    if [ "$STORAGE_SERVICE_PRESENT" = 0 ] && [ -f /etc/systemd/system/voxywatch-storage-observer.service ]; then
      mv /etc/systemd/system/voxywatch-storage-observer.service "$ROLLBACK_DIR/storage-observer.service.failed"
    fi
    if [ "$STORAGE_TIMER_PRESENT" = 0 ] && [ -f /etc/systemd/system/voxywatch-storage-observer.timer ]; then
      mv /etc/systemd/system/voxywatch-storage-observer.timer "$ROLLBACK_DIR/storage-observer.timer.failed"
    fi
    if [ "$STORAGE_MAP_PRESENT" = 0 ] && [ -f /etc/voxywatch-storage/topology.json ]; then
      mv /etc/voxywatch-storage/topology.json "$ROLLBACK_DIR/storage-topology.failed.json"
    fi
    systemctl daemon-reload 2>/dev/null || true
    [ "$STORAGE_TIMER_ENABLED" = 0 ] || systemctl enable voxywatch-storage-observer.timer 2>/dev/null || true
    [ "$STORAGE_TIMER_ACTIVE" = 0 ] || systemctl start voxywatch-storage-observer.timer 2>/dev/null || true
    if [ -f "${EXTRACTED}/capture-agent-service-receipt.json" ]; then
      python3 "${EXTRACTED}/capture-agent-migrate-service.py" rollback \
        "${EXTRACTED}/capture-agent.service" "${EXTRACTED}/capture-agent-service-receipt.json" \
        || warn "Capture service rollback needs inspection; receipt retained"
    fi
    [ "$LICENSE_CLI_LINK_WAS_PRESENT" = "1" ] || rm -f /usr/local/sbin/voxywatch-license
    [ "$AI_KEY_CLI_LINK_WAS_PRESENT" = "1" ] || rm -f /usr/local/sbin/voxywatch-ai-key
    [ "$SETUP_CLI_LINK_WAS_PRESENT" = "1" ] || rm -f /usr/local/sbin/voxywatch-setup
    if [ "$UNIFIED_CLI_LINK_WAS_PRESENT" != "1" ] && [ -L /usr/local/bin/voxywatch ] && [ "$(readlink /usr/local/bin/voxywatch)" = "${INSTALL_DIR}/voxywatch" ]; then
      rm -f /usr/local/bin/voxywatch
    fi
    [ "$CADDY_CONFIG_WAS_PRESENT" = "1" ] || rm -f /etc/caddy/Caddyfile
    [ "$WEB_ACCESS_DROPIN_WAS_PRESENT" = "1" ] || rm -f /etc/systemd/system/voxywatch.service.d/web-access.conf
    if [ "$CADDY_WAS_ACTIVE" = "1" ]; then
      if ! systemctl reload-or-restart caddy 2>/dev/null || ! systemctl is-active --quiet caddy; then
        warn "HTTPS rollback requires manual recovery; previous files and snapshot retained"
      fi
    else
      if ! systemctl disable --now caddy 2>/dev/null || systemctl is-active --quiet caddy; then
        warn "HTTPS rollback could not restore the previous inactive state"
      fi
    fi
    systemctl daemon-reload 2>/dev/null || true
    systemctl start voxywatch-sniffer 2>/dev/null || true
    systemctl start voxywatch 2>/dev/null || true
    if systemctl is-active --quiet voxywatch && systemctl is-active --quiet voxywatch-sniffer; then
      ok "Previous VoxyWatch files restored; core services are active"
    else
      warn "Previous files restored, but a core service needs manual inspection"
    fi
  else
    warn "Automatic rollback extraction failed; backup preserved at ${ROLLBACK_ARCHIVE}"
  fi
}
rollback_unexpected() {
  local rc=$?
  local line="${BASH_LINENO[0]:-0}"
  trap - ERR
  # Conservar el mismo reporte y correo de soporte también en fallos tardíos.
  # _installer_fail invoca rollback_update una sola vez, después de reportar.
  _unexpected_installer_error "$rc" "$line"
}

# Snapshot-only preflight before rollback activation or any service stop. A
# later lock can still arrive (TOCTOU); migrate.sh enforces the actual budgets.
if [ "$UPDATE_MODE" = "1" ] && [ -f "${EXTRACTED}/migrate.sh" ]; then
  VW_MIGRATIONS_DIR="${EXTRACTED}/migrations" VW_PSQL_BIN="$PG_PSQL" \
    bash "${EXTRACTED}/migrate.sh" --preflight \
      -h "${PG_SOCKET_DIR}" -p "${PG_PORT}" -U postgres -d "${DB_NAME}" \
    || err "Database preflight failed; existing services were not stopped"
fi

if [ "$UPDATE_MODE" = "1" ] && [ -d "$INSTALL_DIR" ] && [ -f "$CONF_FILE" ]; then
  [ ! -f /etc/systemd/system/voxywatch-storage-observer.service ] || STORAGE_SERVICE_PRESENT=1
  [ ! -f /etc/systemd/system/voxywatch-storage-observer.timer ] || STORAGE_TIMER_PRESENT=1
  [ ! -f /etc/voxywatch-storage/topology.json ] || STORAGE_MAP_PRESENT=1
  systemctl is-enabled --quiet voxywatch-storage-observer.timer 2>/dev/null && STORAGE_TIMER_ENABLED=1 || true
  systemctl is-active --quiet voxywatch-storage-observer.timer 2>/dev/null && STORAGE_TIMER_ACTIVE=1 || true
  systemctl is-active --quiet caddy 2>/dev/null && CADDY_WAS_ACTIVE=1 || true
  if [ -e /usr/local/sbin/voxywatch-license ] || [ -L /usr/local/sbin/voxywatch-license ]; then
    LICENSE_CLI_LINK_WAS_PRESENT=1
  fi
  if [ -e /usr/local/sbin/voxywatch-ai-key ] || [ -L /usr/local/sbin/voxywatch-ai-key ]; then
    AI_KEY_CLI_LINK_WAS_PRESENT=1
  fi
  if [ -e /usr/local/sbin/voxywatch-setup ] || [ -L /usr/local/sbin/voxywatch-setup ]; then
    SETUP_CLI_LINK_WAS_PRESENT=1
  fi
  if [ -e /usr/local/bin/voxywatch ] || [ -L /usr/local/bin/voxywatch ]; then
    UNIFIED_CLI_LINK_WAS_PRESENT=1
  fi
  PREVIOUS_VERSION=$(sed -n 's/^VERSION=//p' "$CONF_FILE" | sed -n '1p')
  ROLLBACK_STAMP=$(date -u '+%Y%m%dT%H%M%SZ')
  ROLLBACK_DIR="${ROLLBACK_ROOT}/${PREVIOUS_VERSION:-unknown}-${ROLLBACK_STAMP}"
  install -d -o root -g root -m 700 "$ROLLBACK_ROOT" "$ROLLBACK_DIR"
  ROLLBACK_ARCHIVE="${ROLLBACK_DIR}/system-files.tar.gz"
  _rollback_paths=(opt/voxywatch etc/voxywatch)
  for _p in \
    etc/systemd/system/voxywatch.service \
    etc/systemd/system/voxywatch-sniffer.service \
    etc/systemd/system/voxywatch-srs.service \
    etc/systemd/system/voxywatch-probe.service \
    etc/systemd/system/voxywatch-capture-agent.service \
    etc/systemd/system/voxywatch-agentic.service \
    etc/systemd/system/voxywatch-apply-update.service \
    etc/systemd/system/voxywatch-apply-web-access.service \
    etc/systemd/system/voxywatch-apply-transcript-storage.service \
    etc/systemd/system/voxywatch-node.service \
    etc/systemd/system/voxywatch-storage-observer.service \
    etc/systemd/system/voxywatch-storage-observer.timer \
    etc/voxywatch-storage \
    etc/sysctl.d/99-voxywatch.conf \
    usr/local/sbin/voxywatch-license \
    usr/local/sbin/voxywatch-ai-key; do
    [ -e "/${_p}" ] && _rollback_paths+=("$_p")
  done
  [ -e /usr/local/sbin/voxywatch-setup ] && _rollback_paths+=("usr/local/sbin/voxywatch-setup")
  if [ -e /usr/local/bin/voxywatch ] || [ -L /usr/local/bin/voxywatch ]; then
    _rollback_paths+=("usr/local/bin/voxywatch")
  fi
  if [ -e /etc/caddy/Caddyfile ]; then
    CADDY_CONFIG_WAS_PRESENT=1
    _rollback_paths+=("etc/caddy/Caddyfile")
  fi
  if [ -e /etc/systemd/system/voxywatch.service.d/web-access.conf ]; then
    WEB_ACCESS_DROPIN_WAS_PRESENT=1
    _rollback_paths+=("etc/systemd/system/voxywatch.service.d/web-access.conf")
  fi
  tar --exclude='opt/voxywatch/agentic/.venv' --exclude='opt/voxywatch/srs-venv' \
    -C / -czf "$ROLLBACK_ARCHIVE" "${_rollback_paths[@]}" \
    || err "Could not create the pre-update rollback snapshot"
  chmod 600 "$ROLLBACK_ARCHIVE"
  printf 'previous_version=%s\ncreated_at=%s\nschema_policy=additive-forward-compatible\n' \
    "${PREVIOUS_VERSION:-unknown}" "$ROLLBACK_STAMP" > "${ROLLBACK_DIR}/manifest"
  chmod 600 "${ROLLBACK_DIR}/manifest"
  ROLLBACK_READY=1
  trap rollback_unexpected ERR
  ok "Pre-update rollback snapshot ready (${PREVIOUS_VERSION:-unknown})"
fi

# Before either Debian or RPM provisioning can start/restart the data service, pause
# native compression and wait boundedly. Never cold-start a stopped old cluster
# with its unguarded scheduler. No PG configuration is changed by this preflight.
STORAGE_QUIESCED=0
if [ "$UPDATE_MODE" = "1" ]; then
  [ -n "${ROLLBACK_DIR:-}" ] || err "Storage preflight requires the existing update rollback snapshot"
  python3 "${EXTRACTED}/storage-headroom-install.py" quiesce --psql "$PG_PSQL" --socket "$PG_SOCKET_DIR" --port "$PG_PORT" --database "$DB_NAME" --receipt "${ROLLBACK_DIR}/storage-policy.json" \
    || err "Storage preflight failed; native compression could not be safely quiesced"
  STORAGE_QUIESCED=1
fi

# ── Stop existing services (ignore errors if not installed yet) ───────────────
# v2.16.1 (captura sagrada): reiniciar el SNIFFER SOLO si hep_sniffer.py cambió.
# En un update de solo-portal (lo más común: el binario del portal cambia pero el
# sniffer no), dejar el sniffer corriendo → la captura NO se interrumpe (cero drops
# por el update). El portal (voxywatch) sí se reinicia siempre: no captura tráfico.
# `systemctl start voxywatch-sniffer` más abajo es no-op si el sniffer sigue activo.
SNIFFER_CHANGED=1
# The already-installed reconstructor also owns the pure persisted RTP codec.
# Reload the writer if either module changed; older first-hop installers already
# restart here because this release changes hep_sniffer.py itself.
if [ -f "${INSTALL_DIR}/hep_sniffer.py" ] && cmp -s "${EXTRACTED}/hep_sniffer.py" "${INSTALL_DIR}/hep_sniffer.py" 2>/dev/null \
   && cmp -s "${EXTRACTED}/reconstruct_audio.py" "${INSTALL_DIR}/reconstruct_audio.py" 2>/dev/null \
   && cmp -s "${EXTRACTED}/capture_storage_policy.py" "${INSTALL_DIR}/capture_storage_policy.py" 2>/dev/null; then
  SNIFFER_CHANGED=0
fi
if [ "$SNIFFER_CHANGED" = "1" ]; then
  systemctl stop voxywatch voxywatch-sniffer 2>/dev/null || true
else
  info "hep_sniffer.py unchanged → the sniffer keeps capturing (not restarted)"
  systemctl stop voxywatch 2>/dev/null || true
fi

# ── Create directories ────────────────────────────────────────────────────────
repair_auth_state_ownership() {
  # Sólo estos dos archivos: sin recursión, glob, reescritura de bytes ni enlaces.
  python3 - "$DATA_DIR" "$SERVICE_USER" <<'PY_AUTH_STATE'
import os
import pwd
import re
import stat
import sys

def repair():
    identity = pwd.getpwnam(sys.argv[2])
    allowed = {0, identity.pw_uid}
    directory = os.path.abspath(sys.argv[1])
    parts = directory.strip('/').split('/')
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    parent = os.open('/', flags)
    files = []
    plans = []

    def same(a, b):
        return (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino)

    def revalidate(plan, links):
        fd, name, before, orphan = plan
        current = os.fstat(fd)
        named = os.stat(name, dir_fd=parent, follow_symlinks=False)
        for item in (current, named):
            if not stat.S_ISREG(item.st_mode) or not same(item, before) or item.st_nlink != links:
                raise ValueError('changed identity')
            if item.st_uid != before.st_uid or item.st_gid != before.st_gid or item.st_mode != before.st_mode:
                raise ValueError('changed identity metadata')
        if orphan and links == 2:
            temporary = os.stat(orphan, dir_fd=parent, follow_symlinks=False)
            if not stat.S_ISREG(temporary.st_mode) or not same(temporary, before) or temporary.st_nlink != 2:
                raise ValueError('changed publication')
    try:
        for index, part in enumerate(parts):
            try:
                child = os.open(part, flags, dir_fd=parent)
            except FileNotFoundError:
                if index != len(parts) - 1:
                    raise
                os.mkdir(part, 0o750, dir_fd=parent)
                child = os.open(part, flags, dir_fd=parent)
            os.close(parent)
            parent = child
        metadata = os.fstat(parent)
        if metadata.st_uid not in allowed or metadata.st_mode & 0o022:
            raise ValueError('unsafe directory')
        # Validar todos los descriptores antes de reparar; conservar estado ajeno.
        for name in ('voxywatch_jwt_secret', 'voxywatch_users.json'):
            try:
                fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
            except FileNotFoundError:
                # Un enlace colgante no equivale a identidad ausente.
                try:
                    os.stat(name, dir_fd=parent, follow_symlinks=False)
                except FileNotFoundError:
                    continue
                raise ValueError('unsafe link')
            files.append(fd)
            metadata = os.fstat(fd)
            if not stat.S_ISREG(metadata.st_mode) or metadata.st_nlink not in (1, 2) or metadata.st_uid not in allowed:
                raise ValueError('unsafe identity file')
            orphan = None
            if metadata.st_nlink == 2:
                if metadata.st_mode & 0o077 or metadata.st_gid not in (0, identity.pw_gid):
                    raise ValueError('unsafe publication metadata')
                pattern = re.compile(re.escape(name) + r'\.tmp-[1-9][0-9]*-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\Z')
                candidates = []
                for sibling in os.listdir(parent):
                    if pattern.fullmatch(sibling):
                        item = os.stat(sibling, dir_fd=parent, follow_symlinks=False)
                        if same(item, metadata):
                            candidates.append(sibling)
                if len(candidates) != 1:
                    raise ValueError('unrecognized publication')
                orphan = candidates[0]
            plans.append((fd, name, metadata, orphan))
        # Validación de AMBOS archivos antes de cualquier unlink/chown/chmod.
        # El nombre sólo reconoce el protocolo; no autentica otra UID hostil.
        for plan in plans:
            revalidate(plan, plan[2].st_nlink)
        for plan in plans:
            if plan[3]:
                revalidate(plan, 2)
                try:
                    os.unlink(plan[3], dir_fd=parent)
                except FileNotFoundError:
                    pass
                revalidate(plan, 1)
                os.fsync(parent)
        for fd in files:
            os.fchown(fd, identity.pw_uid, identity.pw_gid)
            os.fchmod(fd, 0o600)
            os.fsync(fd)
        os.fchown(parent, identity.pw_uid, identity.pw_gid)
        os.fchmod(parent, 0o750)
        os.fsync(parent)
    finally:
        for fd in files:
            os.close(fd)
        os.close(parent)

try:
    repair()
except Exception:
    sys.exit('Authentication state ownership repair refused; existing content preserved.')
PY_AUTH_STATE
}

info "Setting up directories..."
repair_auth_state_ownership
mkdir -p "$INSTALL_DIR" "$CONF_DIR"

# INSTALL_DIR: root owns, readable by voxywatch
chown root:voxywatch "$INSTALL_DIR"
chmod 750 "$INSTALL_DIR"

# DATA_DIR y los archivos exactos de autenticación se repararon por descriptor.

# CONF_DIR: root:voxywatch — el proceso puede escribir license.key desde la GUI
chown root:voxywatch "$CONF_DIR"
chmod 775 "$CONF_DIR"
ok "Directories ready"

# ── Install files ─────────────────────────────────────────────────────────────
info "Installing files to ${INSTALL_DIR}..."
# Binario: instalar a un nombre temporal y renombrar (atómico). 'mv' reemplaza aunque
# el viejo siga mapeado/en uso, evitando 'File exists' / 'Text file busy' en updates.
install -o root -g voxywatch -m 750 "${EXTRACTED}/voxywatch-portal"   "${INSTALL_DIR}/voxywatch-portal.new"
mv -f "${INSTALL_DIR}/voxywatch-portal.new" "${INSTALL_DIR}/voxywatch-portal"
install -o root -g voxywatch -m 640 "${EXTRACTED}/hep_sniffer.py"     "${INSTALL_DIR}/hep_sniffer.py"
install -o root -g voxywatch -m 640 "${EXTRACTED}/capture_storage_policy.py" "${INSTALL_DIR}/capture_storage_policy.py"
if [ -f "${EXTRACTED}/cold_ingress_rtp_worker.pyc" ]; then
  for _cold_helper in cold_ingress_peer.pyc cold_ingress_peer_table.pyc cold_ingress_frames.pyc cold_ingress_rtp_worker.pyc; do
    install -o root -g voxywatch -m 640 "${EXTRACTED}/${_cold_helper}" "${INSTALL_DIR}/${_cold_helper}"
  done
fi
install -o root -g voxywatch -m 640 "${EXTRACTED}/get-hwid.js"        "${INSTALL_DIR}/get-hwid.js"
[ -f "${EXTRACTED}/voxywatch-mcp.js" ] && install -o root -g voxywatch -m 644 "${EXTRACTED}/voxywatch-mcp.js" "${INSTALL_DIR}/voxywatch-mcp.js"
install -o root -g voxywatch -m 640 "${EXTRACTED}/migrate_to_db.js"   "${INSTALL_DIR}/migrate_to_db.js" 2>/dev/null || true
install -o root -g voxywatch -m 750 "${EXTRACTED}/apply-web-access.py" "${INSTALL_DIR}/apply-web-access.py"
install -o root -g voxywatch -m 750 "${EXTRACTED}/apply-transcript-storage.py" "${INSTALL_DIR}/apply-transcript-storage.py"
# Helpers que el portal invoca directamente: si falta uno, la instalación está incompleta
# y debe abortar en lugar de anunciar éxito con Audio/PCAP/DTMF rotos.
install -o root -g voxywatch -m 640 "${EXTRACTED}/generate_pcap.py"     "${INSTALL_DIR}/generate_pcap.py"
install -o root -g voxywatch -m 640 "${EXTRACTED}/reconstruct_audio.py" "${INSTALL_DIR}/reconstruct_audio.py"
install -o root -g voxywatch -m 640 "${EXTRACTED}/extract_dtmf.py"      "${INSTALL_DIR}/extract_dtmf.py"
STT_MODEL_SHA="60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"
STT_SMALL_MODEL_SHA="1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
STT_REPAIR=0
[ -x "${INSTALL_DIR}/speech-to-text/whisper-cli" ] || STT_REPAIR=1
[ -f "${INSTALL_DIR}/speech-to-text/MANIFEST.json" ] || STT_REPAIR=1
[ -f "${INSTALL_DIR}/speech-to-text/ggml-base.bin" ] || STT_REPAIR=1
[ -f "${INSTALL_DIR}/speech-to-text/ggml-small.bin" ] || STT_REPAIR=1
if [ "$STT_REPAIR" = "0" ] && [ "$(sha256sum "${INSTALL_DIR}/speech-to-text/ggml-base.bin" | awk '{print $1}')" != "$STT_MODEL_SHA" ]; then STT_REPAIR=1; fi
if [ "$STT_REPAIR" = "0" ] && [ "$(sha256sum "${INSTALL_DIR}/speech-to-text/ggml-small.bin" | awk '{print $1}')" != "$STT_SMALL_MODEL_SHA" ]; then STT_REPAIR=1; fi
if [ "$STT_REPAIR" = "0" ]; then
  STT_BINARY_SHA="$(sed -n 's/.*"binary_sha256":"\([a-f0-9]\{64\}\)".*/\1/p' "${INSTALL_DIR}/speech-to-text/MANIFEST.json" | sed -n '1p')"
  [ -n "$STT_BINARY_SHA" ] && [ "$(sha256sum "${INSTALL_DIR}/speech-to-text/whisper-cli" | awk '{print $1}')" = "$STT_BINARY_SHA" ] || STT_REPAIR=1
fi
if [ -d "${EXTRACTED}/speech-to-text" ] && { [ "$STT_REPAIR" = "1" ] || [ "$REFRESH_EXTERNAL_DEPS" = "1" ]; }; then
  install -d -o root -g voxywatch -m 750 "${INSTALL_DIR}/speech-to-text"
  install -o root -g voxywatch -m 750 "${EXTRACTED}/speech-to-text/whisper-cli" "${INSTALL_DIR}/speech-to-text/whisper-cli"
  install -o root -g voxywatch -m 640 "${EXTRACTED}/speech-to-text/ggml-base.bin" "${INSTALL_DIR}/speech-to-text/ggml-base.bin"
  install -o root -g voxywatch -m 640 "${EXTRACTED}/speech-to-text/ggml-small.bin" "${INSTALL_DIR}/speech-to-text/ggml-small.bin"
  install -o root -g voxywatch -m 640 "${EXTRACTED}/speech-to-text/MANIFEST.json" "${INSTALL_DIR}/speech-to-text/MANIFEST.json"
fi
install -o root -g voxywatch -m 640 "${EXTRACTED}/voxywatch_srs.py"   "${INSTALL_DIR}/voxywatch_srs.py" 2>/dev/null || true   # SIPREC SRS (proceso aparte, OFF por default)
install -o root -g voxywatch -m 750 "${EXTRACTED}/voxywatch-probe" "${INSTALL_DIR}/voxywatch-probe.new"
mv -f "${INSTALL_DIR}/voxywatch-probe.new" "${INSTALL_DIR}/voxywatch-probe"
install -o root -g voxywatch -m 750 "${EXTRACTED}/voxywatch-probe-launch.py" "${INSTALL_DIR}/voxywatch-probe-launch.py"
install -o root -g voxywatch -m 750 "${EXTRACTED}/voxywatch-capture-agent" "${INSTALL_DIR}/voxywatch-capture-agent.new"
mv -f "${INSTALL_DIR}/voxywatch-capture-agent.new" "${INSTALL_DIR}/voxywatch-capture-agent"
install -o root -g voxywatch -m 750 "${EXTRACTED}/voxywatch-capture-agent-launch.py" "${INSTALL_DIR}/voxywatch-capture-agent-launch.py"
install -o root -g voxywatch -m 750 "${EXTRACTED}/voxywatch-go-core" "${INSTALL_DIR}/voxywatch-go-core.new"
mv -f "${INSTALL_DIR}/voxywatch-go-core.new" "${INSTALL_DIR}/voxywatch-go-core"
install -o root -g voxywatch -m 640 "${EXTRACTED}/schema.sql"         "${INSTALL_DIR}/schema.sql" 2>/dev/null || true
install -o root -g voxywatch -m 640 "${EXTRACTED}/repair-ownership.sql" "${INSTALL_DIR}/repair-ownership.sql" 2>/dev/null || true
install -o root -g voxywatch -m 750 "${EXTRACTED}/migrate.sh"         "${INSTALL_DIR}/migrate.sh" 2>/dev/null || true
install -o root -g root -m 755 "${EXTRACTED}/storage-headroom-observer.py" "${INSTALL_DIR}/storage-headroom-observer.py"
install -o root -g root -m 755 "${EXTRACTED}/storage-headroom-install.py" "${INSTALL_DIR}/storage-headroom-install.py"
install -d -o root -g voxywatch -m 750 "${INSTALL_DIR}/migrations"
for migration in "${EXTRACTED}"/migrations/*.sql; do
  [ -e "$migration" ] || continue
  install -o root -g voxywatch -m 640 "$migration" "${INSTALL_DIR}/migrations/$(basename "$migration")"
done
# Legacy WIKI and internal design documents are intentionally not distributed.
rm -f "${INSTALL_DIR}/WIKI_INTEGRATION.md" \
      "${INSTALL_DIR}/docs/ai/CHANGELOG_AI_CONTEXT.md" \
      "${INSTALL_DIR}/docs/ai/ARCHITECTURE_MAP.md" \
      "${INSTALL_DIR}/docs/ai/EXTENDING_VOXYWATCH.md" \
      "${INSTALL_DIR}/docs/ai/CONTEXT_ENGINE.md"
install -o root -g voxywatch -m 640 "${EXTRACTED}/AI_TROUBLESHOOTING.md" "${INSTALL_DIR}/AI_TROUBLESHOOTING.md" 2>/dev/null || true
if [ -d "${EXTRACTED}/agentic" ]; then
  install -d -o root -g voxywatch -m 750 "${INSTALL_DIR}/agentic"
  install -o root -g voxywatch -m 640 "${EXTRACTED}/agentic/manifest.json" "${INSTALL_DIR}/agentic/manifest.json" 2>/dev/null || true
  install -o root -g voxywatch -m 640 "${EXTRACTED}/agentic/requirements.txt" "${INSTALL_DIR}/agentic/requirements.txt" 2>/dev/null || true
  install -o root -g voxywatch -m 640 "${EXTRACTED}/agentic/requirements.lock.txt" "${INSTALL_DIR}/agentic/requirements.lock.txt" 2>/dev/null || true
  install -o root -g voxywatch -m 750 "${EXTRACTED}/agentic/voxywatch_agentic.py" "${INSTALL_DIR}/agentic/voxywatch_agentic.py" 2>/dev/null || true
  install -o root -g voxywatch -m 640 "${EXTRACTED}/agentic/agentic_workflow.py" "${INSTALL_DIR}/agentic/agentic_workflow.py" 2>/dev/null || true
  # Remove the retired workflow module during the one-time v4 replacement.
  rm -f "${INSTALL_DIR}/agentic/adk_workflow.py"
  install -o root -g voxywatch -m 750 "${EXTRACTED}/agentic/install-agentic-deps.sh" "${INSTALL_DIR}/agentic/install-agentic-deps.sh" 2>/dev/null || true
  install -o root -g voxywatch -m 750 "${EXTRACTED}/agentic/run-agentic.sh" "${INSTALL_DIR}/agentic/run-agentic.sh" 2>/dev/null || true
  install -o root -g voxywatch -m 640 "${EXTRACTED}/agentic/voxywatch-agentic.service" "${INSTALL_DIR}/agentic/voxywatch-agentic.service" 2>/dev/null || true
fi
install -o root -g voxywatch -m 640 "${EXTRACTED}/external-dependencies.json" "${INSTALL_DIR}/external-dependencies.json"
if [ -d "${EXTRACTED}/docs/ai" ]; then
  install -d -o root -g voxywatch -m 750 "${INSTALL_DIR}/docs" "${INSTALL_DIR}/docs/ai"
  find "${EXTRACTED}/docs/ai" -type d | while read -r d; do
    rel="${d#${EXTRACTED}/docs/ai}"
    install -d -o root -g voxywatch -m 750 "${INSTALL_DIR}/docs/ai${rel}"
  done
  find "${EXTRACTED}/docs/ai" -type f -name '*.md' | while read -r f; do
    rel="${f#${EXTRACTED}/docs/ai/}"
    install -o root -g voxywatch -m 640 "$f" "${INSTALL_DIR}/docs/ai/${rel}"
  done
fi
for operational_doc in FLASH_CALL_DETECTION.md MCP_SERVER.md INITIAL_SETUP_CHANNELS.md IMPLEMENTED_FEATURES.md LICENSE_CLI.md CLI_REFERENCE.md AI_CREDENTIALS.md API_REFERENCE.md HTTPS_CONFIGURATION.md SPEECH_TO_TEXT_BETA.md PASSIVE_MIRROR_CAPTURE.md; do
  _operational_source="${EXTRACTED}/docs/ai/operations/${operational_doc}"
  [ -f "$_operational_source" ] || _operational_source="${EXTRACTED}/docs/${operational_doc}"
  [ -f "$_operational_source" ] || continue
  install -d -o root -g voxywatch -m 750 "${INSTALL_DIR}/docs"
  install -o root -g voxywatch -m 640 "$_operational_source" \
    "${INSTALL_DIR}/docs/${operational_doc}"
done

# Frontend assets — van junto al binario en INSTALL_DIR.
# El binario los sirve desde path.dirname(process.execPath) = /opt/voxywatch/
install -o root -g voxywatch -m 640 "${EXTRACTED}/styles.css" "${INSTALL_DIR}/styles.css" 2>/dev/null || true
install -o root -g voxywatch -m 640 "${EXTRACTED}/app.js"     "${INSTALL_DIR}/app.js"     2>/dev/null || true
# TICKET-021: Chart.js self-hosted + update-checker externalizado (la CSP bloquea CDN/inline)
install -o root -g voxywatch -m 640 "${EXTRACTED}/chart.umd.min.js"  "${INSTALL_DIR}/chart.umd.min.js"  2>/dev/null || true
install -o root -g voxywatch -m 640 "${EXTRACTED}/frontend-runtime.js" "${INSTALL_DIR}/frontend-runtime.js" 2>/dev/null || true
install -o root -g voxywatch -m 640 "${EXTRACTED}/frontend-shell.js" "${INSTALL_DIR}/frontend-shell.js"
install -o root -g voxywatch -m 640 "${EXTRACTED}/matrix-call-detail.js" "${INSTALL_DIR}/matrix-call-detail.js"
install -o root -g voxywatch -m 640 "${EXTRACTED}/product-ux.js" "${INSTALL_DIR}/product-ux.js"
install -o root -g voxywatch -m 640 "${EXTRACTED}/update-checker.js" "${INSTALL_DIR}/update-checker.js" 2>/dev/null || true
if [ -d "${EXTRACTED}/assets/brand" ]; then
  install -d -o root -g voxywatch -m 750 "${INSTALL_DIR}/assets" "${INSTALL_DIR}/assets/brand"
  find "${EXTRACTED}/assets/brand" -maxdepth 1 -type f | while read -r brand_asset; do
    install -o root -g voxywatch -m 640 "$brand_asset" "${INSTALL_DIR}/assets/brand/$(basename "$brand_asset")"
  done
fi
# Root-owned updater entrypoint delivered by the verified, signed tarball.
install -o root -g root -m 750 "${EXTRACTED}/install.sh" "${INSTALL_DIR}/install.sh"
# Unified entrypoint; do not replace an unrelated command or dangling link.
cat > "${INSTALL_DIR}/voxywatch" << 'UNIFIED_CLI_EOF'
#!/bin/sh
INSTALL_DIR=/opt/voxywatch
if [ ! -x "${INSTALL_DIR}/voxywatch-portal" ]; then
  echo "VoxyWatch administrative CLI requires access to the installed binary. Run sudo voxywatch --help." >&2
  exit 3
fi
exec "${INSTALL_DIR}/voxywatch-portal" cli "$@"
UNIFIED_CLI_EOF
chown root:root "${INSTALL_DIR}/voxywatch"
chmod 755 "${INSTALL_DIR}/voxywatch"
mkdir -p /usr/local/bin
if [ -e /usr/local/bin/voxywatch ] || [ -L /usr/local/bin/voxywatch ]; then
  if [ ! -L /usr/local/bin/voxywatch ] || [ "$(readlink /usr/local/bin/voxywatch)" != "${INSTALL_DIR}/voxywatch" ]; then
    warn "Existing /usr/local/bin/voxywatch is unrelated; preserved. Use the full portal cli entrypoint."
  fi
else
  ln -s "${INSTALL_DIR}/voxywatch" /usr/local/bin/voxywatch
fi
cat > "${INSTALL_DIR}/voxywatch-license" << 'LICENSE_CLI_EOF'
#!/bin/sh
exec /opt/voxywatch/voxywatch-portal license "$@"
LICENSE_CLI_EOF
chown root:root "${INSTALL_DIR}/voxywatch-license"
chmod 755 "${INSTALL_DIR}/voxywatch-license"
install -d -o root -g root -m 755 /usr/local/sbin
ln -sfn "${INSTALL_DIR}/voxywatch-license" /usr/local/sbin/voxywatch-license
cat > "${INSTALL_DIR}/voxywatch-ai-key" << 'AI_KEY_CLI_EOF'
#!/bin/sh
exec /opt/voxywatch/voxywatch-portal ai-key "$@"
AI_KEY_CLI_EOF
chown root:root "${INSTALL_DIR}/voxywatch-ai-key"
chmod 755 "${INSTALL_DIR}/voxywatch-ai-key"
ln -sfn "${INSTALL_DIR}/voxywatch-ai-key" /usr/local/sbin/voxywatch-ai-key
cat > "${INSTALL_DIR}/voxywatch-setup" << 'SETUP_CLI_EOF'
#!/bin/sh
exec /opt/voxywatch/voxywatch-portal setup "$@"
SETUP_CLI_EOF
chown root:root "${INSTALL_DIR}/voxywatch-setup"
chmod 755 "${INSTALL_DIR}/voxywatch-setup"
ln -sfn "${INSTALL_DIR}/voxywatch-setup" /usr/local/sbin/voxywatch-setup
install -d -o root -g voxywatch -m 750 "${CONF_DIR}/credentials"
ok "Files installed"

# ── Write config file ─────────────────────────────────────────────────────────
_write_installer_config() {
  if ! python3 - "$CONF_FILE" "$PORT" "$HTTPS_MODE" "$HTTPS_HOST" "$VERSION" <<'CONFIG_PY'
import os, stat, sys, tempfile
from pathlib import Path
target, port, mode, host, version = sys.argv[1:]
target = Path(target).absolute()
directory = os.open('/', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
stage = None
stage_name = None
stage_info = None
try:
    for index, component in enumerate(target.parent.parts[1:]):
        next_fd = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
        info = os.fstat(next_fd)
        leaf = index == len(target.parent.parts) - 2
        sticky_root = info.st_uid == 0 and info.st_mode & stat.S_ISVTX
        if (leaf and (info.st_uid != os.geteuid() or info.st_mode & 0o002)) or (not leaf and (info.st_uid not in (0, os.geteuid()) or (info.st_mode & 0o022 and not sticky_root))):
            os.close(next_fd)
            raise ValueError('unsafe_config_parent')
        os.close(directory)
        directory = next_fd
    owner = os.fstat(directory)
    previous = '# VoxyWatch configuration\n'
    try:
        fd = os.open(target.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
    except FileNotFoundError:
        fd = None
    if fd is not None:
        with os.fdopen(fd, 'rb') as handle:
            before = os.fstat(handle.fileno())
            if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_uid != os.geteuid() or before.st_mode & 0o022 or before.st_size > 1048576:
                raise ValueError('unsafe_config_file')
            raw = handle.read(1048577)
            after = os.fstat(handle.fileno())
            if len(raw) > 1048576 or (before.st_size, before.st_mtime_ns, before.st_ctime_ns) != (after.st_size, after.st_mtime_ns, after.st_ctime_ns):
                raise ValueError('config_changed')
            previous = raw.decode('utf-8')
    lines = [line for line in previous.splitlines() if not line.startswith(('PORT=', 'HTTPS_MODE=', 'HTTPS_HOST=', 'VERSION='))]
    values = {'PORT': port, 'HTTPS_MODE': mode, 'HTTPS_HOST': host, 'VERSION': version}
    if any('\n' in value or '\r' in value for value in values.values()):
        raise ValueError('invalid_config_value')
    content = '\n'.join(lines + [key + '=' + value for key, value in values.items()]) + '\n'
    stage_name = Path(tempfile.mkdtemp(prefix='.installer-write-', dir=f'/proc/self/fd/{directory}')).name
    stage = os.open(stage_name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
    stage_info = os.fstat(stage)
    if stage_info.st_uid != os.geteuid() or stage_info.st_mode & 0o077:
        raise ValueError('unsafe_config_staging')
    fd = os.open('value', os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=stage)
    with os.fdopen(fd, 'w') as handle:
        handle.write(content)
        handle.flush()
        os.fchown(handle.fileno(), owner.st_uid, owner.st_gid)
        os.fchmod(handle.fileno(), 0o640)
        os.fsync(handle.fileno())
    os.replace('value', target.name, src_dir_fd=stage, dst_dir_fd=directory)
    os.fsync(directory)
finally:
    if stage is not None:
        try: os.unlink('value', dir_fd=stage)
        except FileNotFoundError: pass
        os.close(stage)
    if stage_name and stage_info:
        try:
            visible = os.stat(stage_name, dir_fd=directory, follow_symlinks=False)
            if (visible.st_dev, visible.st_ino) == (stage_info.st_dev, stage_info.st_ino):
                os.rmdir(stage_name, dir_fd=directory)
        except FileNotFoundError: pass
    os.close(directory)
CONFIG_PY
  then
    err "Could not atomically install configuration"
  fi
}
_write_installer_config
# Configuration remains root-owned and group-readable for the portal.
# Service Control below deliberately sets its own key for this invocation.
ok "Config written: ${CONF_FILE}"

# ── Provision local data service ──────────────────────────────────────────────
# Dedicated local socket service; it never opens a customer-facing listener.
info "Provisioning local data service..."
if [ "$OS_FAMILY" = "rpm" ]; then
  # shellcheck source=packaging/scripts/provision-rpm-platform.sh
  source "${EXTRACTED}/provision-rpm-platform.sh"
else

# 1) External software policy. A normal product update must not turn into an OS,
# A normal product update never refreshes external platform dependencies. Fresh installs provision them;
# an operator may refresh them only with the explicit maintenance flag.
PG_VER=""
if [ "$UPDATE_MODE" = "1" ]; then
  PG_VER="$(pg_lsclusters -h 2>/dev/null | awk -v c="$PG_CLUSTER" '!seen && $2 == c { print $1; seen=1 }')"
  [ -n "$PG_VER" ] || PG_VER="$(ls "/usr/lib/${DB_ENGINE}/" 2>/dev/null | sort -n | tail -1)"
fi

if [ "$UPDATE_MODE" = "0" ] || [ "$REFRESH_EXTERNAL_DEPS" = "1" ]; then
  if [ ! -f "/etc/apt/sources.list.d/${DB_EXTENSION}.list" ]; then
    apt-get install -y --no-install-recommends gnupg lsb-release wget ca-certificates >/dev/null 2>&1 || true
    echo "deb https://packagecloud.io/timescale/${DB_EXTENSION}/${OS_ID}/ $(lsb_release -cs) main" \
      > "/etc/apt/sources.list.d/${DB_EXTENSION}.list"
    wget -qO- "https://packagecloud.io/timescale/${DB_EXTENSION}/gpgkey" \
      | gpg --dearmor -o "/etc/apt/trusted.gpg.d/${DB_EXTENSION}.gpg" 2>/dev/null || true
  fi
  apt-get update >/dev/null 2>&1 || err "Could not refresh package metadata for the controlled dependency operation"
  # Caddy is provisioned on a fresh managed-HTTPS install. A database refresh
  # must not silently replace the web entrypoint with an unrelated package.
  if [ "$HTTPS_MODE" != "legacy" ] && { [ "$UPDATE_MODE" = "0" ] || { [ "$REFRESH_EXTERNAL_DEPS" = "1" ] && ! command -v caddy >/dev/null 2>&1; }; }; then
    CADDY_VERSION="2.11.4"
    if [ ! -f /usr/share/keyrings/caddy-stable-archive-keyring.gpg ]; then
      curl -1fsSL 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' \
        | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg \
        || err "Could not install the official Caddy repository key"
      curl -1fsSL 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' \
        -o /etc/apt/sources.list.d/caddy-stable.list \
        || err "Could not install the official Caddy repository definition"
      chmod 644 /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
      apt-get update >/dev/null 2>&1 || err "Could not refresh metadata after adding the official Caddy repository"
    fi
    # Keep the first match but drain every row: early exit can SIGPIPE apt-cache under pipefail.
    CADDY_PACKAGE_VERSION="$(apt-cache madison caddy 2>/dev/null | awk -v v="$CADDY_VERSION" '!seen && $3 ~ ("^" v "([+~-]|$)") {print $3; seen=1}')"
    [ -n "$CADDY_PACKAGE_VERSION" ] || err "Validated Caddy ${CADDY_VERSION} is unavailable from the configured repository"
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "caddy=${CADDY_PACKAGE_VERSION}" >/dev/null 2>&1 \
      || err "Could not install validated Caddy ${CADDY_VERSION}"
    ok "Caddy ${CADDY_VERSION} installed for managed HTTPS"
  fi
  if [ "$UPDATE_MODE" = "1" ]; then
    [ -n "$PG_VER" ] || err "Could not identify the installed data-service major version"
    # Never install the generic meta-package during a refresh: that could add
    # a new major and create an empty cluster. Refresh only the installed major.
    # Keep this maintenance operation scoped to the managed data service.
    # Media and web-access components have independent compatibility matrices
    # and are never upgraded as a side effect of this qualification.
    apt-get install -y --no-install-recommends "${DB_ENGINE}-${PG_VER}" "${DB_ENGINE}-common" python3-psycopg2 \
      "${DB_EXTENSION}-2-${DB_ENGINE}-${PG_VER}" "${DB_EXTENSION}-tools" >/dev/null 2>&1 \
      || err "Controlled external dependency refresh failed"
  else
    apt-get install -y --no-install-recommends "$DB_ENGINE" "${DB_ENGINE}-common" python3-psycopg2 >/dev/null 2>&1 \
      || err "Could not install required local data components"
  fi
else
  info "Preserving installed external dependency versions (normal VoxyWatch update)"
  command -v pg_lsclusters >/dev/null 2>&1 || err "local data-service support is missing; run a controlled external dependency refresh"
  python3 -c 'import psycopg2' >/dev/null 2>&1 || err "python3-psycopg2 is missing; run a controlled external dependency refresh"
fi

# ffmpeg: REQUERIDO para reconstruir/reproducir audio (reconstruct_audio.py lo usa para
# convertir el RTP crudo a WAV). Sin él, la reconstrucción escribe el .g722 pero NO genera
# el WAV → el player da 404. Es una dependencia dura del audio, no opcional.
if [ "$UPDATE_MODE" = "0" ]; then
  command -v ffmpeg &>/dev/null || apt-get install -y --no-install-recommends ffmpeg >/dev/null 2>&1 || true
fi
command -v ffmpeg &>/dev/null || warn "ffmpeg NOT available — audio playback will not work until you install it (apt-get install ffmpeg)."

# Detect the installed major version and required local extension package.
PG_VER="${PG_VER:-$(ls "/usr/lib/${DB_ENGINE}/" 2>/dev/null | sort -n | tail -1)}"
[ -n "$PG_VER" ] || err "No local data-service installation detected"
if [ "$UPDATE_MODE" = "0" ]; then
  apt-get install -y --no-install-recommends "${DB_EXTENSION}-2-${DB_ENGINE}-${PG_VER}" "${DB_EXTENSION}-tools" >/dev/null 2>&1 \
    || err "Could not install required local extension"
fi

# 2) Crear el cluster dedicado si no existe. Debian deja el HBA de initdb
# intacto si se pasa una opción --auth: fijar ambos métodos evita el default
# trust en TCP. Nunca reescribir el HBA de instalaciones existentes.
CREATED_PG_CLUSTER=0
PG_CLUSTER_ROWS="$(pg_lsclusters -h 2>/dev/null)"
if ! printf '%s\n' "$PG_CLUSTER_ROWS" | awk '{print $1" "$2}' | grep -x "${PG_VER} ${PG_CLUSTER}" >/dev/null; then
  pg_createcluster "${PG_VER}" "${PG_CLUSTER}" -p "${PG_PORT}" -- --auth-local=peer --auth-host=scram-sha-256 >/dev/null \
    || err "pg_createcluster failed"
  CREATED_PG_CLUSTER=1
fi
PG_CONF_DIR="/etc/${DB_ENGINE}/${PG_VER}/${PG_CLUSTER}"
if [ "$CREATED_PG_CLUSTER" = 1 ]; then
  grep -Eq '^[[:blank:]]*[^#[:space:]]' "${PG_CONF_DIR}/pg_hba.conf" \
    || err "The new local data service has no authentication rules in pg_hba.conf. Refusing to start it."
fi

# 3) Bind only to localhost and tune conservatively for this host.
sed -i "s/^#\?listen_addresses.*/listen_addresses = 'localhost'/" "${PG_CONF_DIR}/${DB_ENGINE}.conf"
grep -q "shared_preload_libraries.*${DB_EXTENSION}" "${PG_CONF_DIR}/${DB_ENGINE}.conf" \
  || echo "shared_preload_libraries = '${DB_EXTENSION}'" >> "${PG_CONF_DIR}/${DB_ENGINE}.conf"
if [ "$UPDATE_MODE" = "0" ] || [ "$REFRESH_EXTERNAL_DEPS" = "1" ]; then
  command -v "$DB_TUNER" &>/dev/null \
    && "$DB_TUNER" --quiet --yes --conf-path "${PG_CONF_DIR}/${DB_ENGINE}.conf" >/dev/null 2>&1 || true
fi

systemctl enable --now "${DB_ENGINE}@${PG_VER}-${PG_CLUSTER}" >/dev/null 2>&1 \
  || pg_ctlcluster "${PG_VER}" "${PG_CLUSTER}" start >/dev/null 2>&1 \
  || warn "Local data service start did not confirm success; checking the dedicated local socket before SQL"
PG_SERVICE="${DB_ENGINE}@${PG_VER}-${PG_CLUSTER}.service"
fi

# 4) No ejecutar SQL de inicialización sobre un socket que nunca estuvo listo.
_wait_installer_pg_ready

# 5) Local role, data store, extension and schema.
PSQL_SU="sudo -u postgres ${PG_PSQL} -h ${PG_SOCKET_DIR} -p ${PG_PORT} -v ON_ERROR_STOP=1"
${PSQL_SU} -tAc "SELECT 1 FROM pg_roles WHERE rolname='${DB_USER}'" 2>/dev/null | grep -q 1 \
  || ${PSQL_SU} -c "CREATE ROLE ${DB_USER} LOGIN;" >/dev/null
${PSQL_SU} -tAc "SELECT 1 FROM pg_database WHERE datname='${DB_NAME}'" 2>/dev/null | grep -q 1 \
  || ${PSQL_SU} -c "CREATE DATABASE ${DB_NAME} OWNER ${DB_USER};" >/dev/null
# The extension is created by the local administrator; application objects stay
# owned by the service account.
${PSQL_SU} -d "${DB_NAME}" -c "CREATE EXTENSION IF NOT EXISTS ${DB_EXTENSION};" >/dev/null

# Extension software/catalog upgrades are only allowed on fresh provisioning or
# an explicit controlled refresh.
INSTALLED_TS=$(${PSQL_SU} -tAc "SELECT extversion FROM pg_extension WHERE extname='${DB_EXTENSION}'" -d "${DB_NAME}" 2>/dev/null)
AVAILABLE_TS=$(${PSQL_SU} -tAc "SELECT default_version FROM pg_available_extensions WHERE name='${DB_EXTENSION}'" -d "${DB_NAME}" 2>/dev/null)
if { [ "$UPDATE_MODE" = "0" ] || [ "$REFRESH_EXTERNAL_DEPS" = "1" ]; } \
   && [ -n "$INSTALLED_TS" ] && [ -n "$AVAILABLE_TS" ] && [ "$INSTALLED_TS" != "$AVAILABLE_TS" ]; then
  info "Refreshing local extension..."
  systemctl restart "$PG_SERVICE" 2>/dev/null \
    || { [ "$OS_FAMILY" = "deb" ] && pg_ctlcluster "${PG_VER}" "${PG_CLUSTER}" restart 2>/dev/null; } || true
  for i in $(seq 1 30); do "$PG_ISREADY" -h "${PG_SOCKET_DIR}" -p "${PG_PORT}" >/dev/null 2>&1 && break; sleep 1; done
  ${PSQL_SU} -d "${DB_NAME}" -c "ALTER EXTENSION ${DB_EXTENSION} UPDATE;" >/dev/null 2>&1 \
    && ok "Local extension refreshed" \
    || warn "Local extension refresh failed — check manually"
fi
# Reparar drift de propiedad ANTES del baseline. CREATE TABLE IF NOT EXISTS no
# cambia el dueño de objetos heredados; sin esto fallan CDR, rollups y los
# índices CONCURRENTLY del portal aunque el rol/base actuales sean correctos.
${PSQL_SU} -d "${DB_NAME}" -v vw_owner="${DB_USER}" \
  < "${EXTRACTED}/repair-ownership.sql" >/dev/null \
  || err "Could not repair local data ownership and privileges"
# El SQL se pasa por STDIN (lo lee el shell de root); así voxywatch NO necesita
# permiso de lectura sobre el archivo en el TMPDIR de root (mktemp es 700).
sudo -u "${SERVICE_USER}" env PGOPTIONS='-c lock_timeout=5s -c statement_timeout=120s' "$PG_PSQL" -h "${PG_SOCKET_DIR}" -p "${PG_PORT}" -d "${DB_NAME}" \
     -v ON_ERROR_STOP=1 -f - < "${EXTRACTED}/schema.sql" >/dev/null \
  || err "Could not apply the schema (schema.sql)"
sudo -u "${SERVICE_USER}" env VW_MIGRATIONS_DIR="${INSTALL_DIR}/migrations" VW_PSQL_BIN="$PG_PSQL" \
    "${INSTALL_DIR}/migrate.sh" \
    -h "${PG_SOCKET_DIR}" -p "${PG_PORT}" -d "${DB_NAME}" \
  || err "Could not apply versioned database migrations"
python3 "${INSTALL_DIR}/storage-headroom-install.py" install --psql "$PG_PSQL" --socket "$PG_SOCKET_DIR" --port "$PG_PORT" --database "$DB_NAME" \
  --media "$DATA_DIR" --install-dir "$INSTALL_DIR" --service "$PG_SERVICE" --group "$(id -gn "$SERVICE_USER")" \
  || err "Storage observer installation failed; guarded compression remains deferred"
ok "Local data service ready"

# ── Kernel network tuning (v2.0.5) ────────────────────────────────────────────
# El sniffer pide SO_RCVBUF de 8 MB, pero el kernel lo recorta a net.core.rmem_max
# (default de fábrica 212992 ≈ 416 KB). Subimos los límites para absorber ráfagas de
# RTP. NOTA: esto ayuda con picos, NO sustituye el desacople recv/insert del sniffer.
info "Applying kernel network tuning..."
cat > /etc/sysctl.d/99-voxywatch.conf << 'EOF'
# VoxyWatch — buffers de recepción UDP para captura HEP/RTP de alto volumen
net.core.rmem_max = 33554432
net.core.rmem_default = 16777216
net.core.netdev_max_backlog = 10000
EOF
sysctl -p /etc/sysctl.d/99-voxywatch.conf >/dev/null 2>&1 \
  && ok "Kernel buffers applied (rmem_max=32M)" \
  || warn "Could not apply sysctl now (they will apply on reboot)"

# ── Install systemd unit files ────────────────────────────────────────────────
info "Installing systemd units..."
AGENTIC_WAS_ACTIVE=0
AGENTIC_WAS_ENABLED=0
MIRROR_WAS_ENABLED=0
MIRROR_WAS_ACTIVE=0
MIRROR_RESTORE_ACTIVE=0
systemctl is-active --quiet voxywatch-agentic.service 2>/dev/null && AGENTIC_WAS_ACTIVE=1 || true
systemctl is-enabled --quiet voxywatch-agentic.service 2>/dev/null && AGENTIC_WAS_ENABLED=1 || true
systemctl is-enabled --quiet voxywatch-probe.service 2>/dev/null && MIRROR_WAS_ENABLED=1 || true
systemctl is-enabled --quiet voxywatch-capture-agent.service 2>/dev/null && MIRROR_WAS_ENABLED=1 || true
systemctl is-active --quiet voxywatch-probe.service 2>/dev/null && MIRROR_WAS_ACTIVE=1 || true
systemctl is-active --quiet voxywatch-capture-agent.service 2>/dev/null && MIRROR_WAS_ACTIVE=1 || true

# The managed portal sizes memory safeguards from detected host capacity. No
# fixed Node heap override is installed because it can be unsafe on small hosts.
# Supported operator Environment/EnvironmentFile/LoadCredential overrides belong
# in voxywatch.service.d/*.conf, which are never replaced here. The base unit is
# installer-owned; only its generated replica directive is carried forward.
if [ "$UPDATE_MODE" = "1" ]; then
  info "Preserving systemd drop-ins; custom base-unit edits are unsupported (use voxywatch.service.d/*.conf)"
fi

cat > /etc/systemd/system/voxywatch.service << EOF
[Unit]
Description=VoxyWatch SIP Capture Portal
Documentation=https://voxywatch.com/docs
After=network.target ${PG_SERVICE} voxywatch-sniffer.service
Wants=${PG_SERVICE}

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${DATA_DIR}
# Readiness: systemd After= no garantiza que PG acepte queries.
ExecStartPre=${PG_ISREADY} -h ${PG_SOCKET_DIR} -p ${PG_PORT} -t 30
ExecStart=${INSTALL_DIR}/voxywatch-portal
Environment=PORT=${PORT}
# Legacy updates preserve their historical listener for compatibility. Platform readiness marks
# a non-loopback backend as critical until the operator performs a controlled managed-HTTPS migration.
Environment=VOXYWATCH_BIND_HOST=$([ "$HTTPS_MODE" = "legacy" ] && printf '' || printf '127.0.0.1')
Environment=VOXYWATCH_HTTPS_MODE=$([ "$HTTPS_MODE" = "legacy" ] && printf '' || printf '%s' "$HTTPS_MODE")
Environment=VOXYWATCH_HTTPS_HOST=$([ "$HTTPS_MODE" = "legacy" ] && printf '' || printf '%s' "$HTTPS_HOST")
Environment=VOXYWATCH_DATA_DIR=${DATA_DIR}
Environment=PGHOST=${PG_SOCKET_DIR}
Environment=PGPORT=${PG_PORT}
Environment=PGDATABASE=${DB_NAME}
Environment=PGUSER=${DB_USER}
${REPLICA_ENV}
Restart=always
RestartSec=5
LimitNOFILE=65536
NoNewPrivileges=true
# SNMP: permitir bindear puertos privilegiados (161 estándar) corriendo como usuario no-root.
# Compatible con NoNewPrivileges=true (la capability la otorga systemd al exec, no por setuid).
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
ProtectSystem=strict
ReadWritePaths=${DATA_DIR} ${CONF_DIR} /tmp ${PG_SOCKET_DIR}
PrivateTmp=yes
StandardOutput=journal
StandardError=journal
SyslogIdentifier=voxywatch

[Install]
WantedBy=multi-user.target
EOF

# A few pre-managed installations used exact historical shapes. Recognition,
# rendering and versioned migration share the root helper already distributed
# by old installers. A marker alone never authorizes replacing operator config.
# Refreshing dependencies does not broaden HTTPS authorization. Internal-CA
# updates may only migrate the exact managed shape to routing version 2.
if [ "$HTTPS_MODE" != "legacy" ] && { [ "$HTTPS_MODE" = "internal" ] || [ "$UPDATE_MODE" = "0" ] \
   || { [ "$REFRESH_EXTERNAL_DEPS" = "1" ] && { [ -n "$HTTPS_MODE_ARG" ] || [ -n "$PORT_ARG" ]; }; }; }; then
  _https_args=(install-config --mode "$HTTPS_MODE" --host "$HTTPS_HOST" --port "$PORT")
  if [ "$UPDATE_MODE" = "0" ]; then
    _https_args+=(--fresh)
    [ "$CADDY_WAS_INSTALLED" = "1" ] || _https_args+=(--package-default)
    [ -n "$HTTPS_HOST_ARG" ] || _https_args+=(--auto-private)
  elif [ -n "$HTTPS_MODE_ARG" ] || [ -n "$PORT_ARG" ]; then
    _https_args+=(--explicit)
    if [ "$HTTPS_PREVIOUS_MODE" = "public" ] || [ "$HTTPS_PREVIOUS_MODE" = "internal" ]; then
      _https_args+=(--previous-mode "$HTTPS_PREVIOUS_MODE" --previous-host "$HTTPS_PREVIOUS_HOST" --previous-port "$HTTPS_PREVIOUS_PORT")
    fi
  fi
  _https_result="$(VW_CONF_FILE="$CONF_FILE" VW_CADDYFILE=/etc/caddy/Caddyfile \
    VW_WEB_ACCESS_DROPIN=/etc/systemd/system/voxywatch.service.d/web-access.conf \
    VW_TLS_CERT="${DATA_DIR}/voxywatch.crt" VW_TLS_KEY="${DATA_DIR}/voxywatch.key" \
    python3 "${INSTALL_DIR}/apply-web-access.py" "${_https_args[@]}")" \
    || err "Managed HTTPS migration failed; restore the installer snapshot if recovery is required"
  case "$_https_result" in
    changed) CADDY_CONFIG_CHANGED=1 ;;
    unchanged|metadata_changed) : ;;
    preserved_review_required) warn "HTTPS configuration preserved; review Settings > Web Access before authorizing additional private IPs" ;;
    *) err "Unexpected HTTPS migration result" ;;
  esac
fi

cat > /etc/systemd/system/voxywatch-sniffer.service << EOF
[Unit]
Description=VoxyWatch HEP Sniffer (HEPv1/v2/v3)
Documentation=https://voxywatch.com/docs
After=network.target ${PG_SERVICE}
Wants=${PG_SERVICE}
Before=voxywatch.service

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${DATA_DIR}
ExecStartPre=${PG_ISREADY} -h ${PG_SOCKET_DIR} -p ${PG_PORT} -t 30
ExecStart=/usr/bin/python3 -u ${INSTALL_DIR}/hep_sniffer.py --quiet
Environment=VOXYWATCH_DATA_DIR=${DATA_DIR}
Environment=PGHOST=${PG_SOCKET_DIR}
Environment=PGPORT=${PG_PORT}
Environment=PGDATABASE=${DB_NAME}
Environment=PGUSER=${DB_USER}
Restart=always
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=${DATA_DIR} ${PG_SOCKET_DIR}
StandardOutput=journal
StandardError=journal
SyslogIdentifier=voxywatch-sniffer

[Install]
WantedBy=multi-user.target
EOF

# Passive Mirror Capture (Beta): separate process and OFF by default. It does
# not listen on a network port; it reads one explicitly selected mirror NIC and
# sends HEP only to loopback. The launcher repeats the settings gate so a stale
# enabled unit cannot capture when mirror_enabled is absent/false.
cat > "${EXTRACTED}/capture-agent.service" << EOF
[Unit]
Description=VoxyWatch Capture Agent
Documentation=https://github.com/VoxyWatch/publish/blob/main/PASSIVE_MIRROR_CAPTURE.md
After=network-online.target voxywatch-sniffer.service
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${DATA_DIR}
ExecStart=${INSTALL_DIR}/voxywatch-capture-agent-launch.py
Environment=VOXYWATCH_DATA_DIR=${DATA_DIR}
RuntimeDirectory=voxywatch-capture-agent
RuntimeDirectoryMode=0750
AmbientCapabilities=CAP_NET_RAW CAP_NET_ADMIN
CapabilityBoundingSet=CAP_NET_RAW CAP_NET_ADMIN
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadOnlyPaths=/sys/class/net
ReadWritePaths=/run/voxywatch-capture-agent
Restart=on-failure
RestartSec=5
StandardOutput=journal
StandardError=journal
SyslogIdentifier=voxywatch-capture-agent

[Install]
WantedBy=multi-user.target
Alias=voxywatch-probe.service
EOF

python3 "${EXTRACTED}/capture-agent-migrate-service.py" install \
  "${EXTRACTED}/capture-agent.service" "${EXTRACTED}/capture-agent-service-receipt.json" \
  || err "Capture Agent service migration failed; previous configuration preserved"

if python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); raise SystemExit(0 if d.get("mirror_enabled") is True else 1)' \
        "${DATA_DIR}/voxywatch_settings.json" 2>/dev/null; then
  MIRROR_RESTORE_ACTIVE="$MIRROR_WAS_ACTIVE"
  if [ "$MIRROR_WAS_ENABLED" = "1" ]; then
    systemctl enable voxywatch-capture-agent.service >/dev/null 2>&1 || err "Capture Agent enablement could not be restored"
  else
    systemctl disable voxywatch-capture-agent.service >/dev/null 2>&1 || err "Capture Agent disabled state could not be restored"
  fi
else
  systemctl disable --now voxywatch-capture-agent.service >/dev/null 2>&1 || err "Capture Agent could not be disabled"
fi

# ── Update applier (oneshot, root) — lo dispara el portal por D-Bus+polkit (one-click update) ──
install -d -o root -g root -m 700 /var/lib/voxywatch-cli
# El portal corre con NoNewPrivileges=true → NO puede sudo. En su lugar le pide a systemd (vía
# polkit) que arranque ESTE unit, que corre como root el helper root-owned apply-update.sh.
# Nunca se habilita: se arranca on-demand. systemd es su dueño → sobrevive al reinicio del portal.
cat > /etc/systemd/system/voxywatch-apply-update.service << EOF
[Unit]
Description=VoxyWatch — apply signed update (one-shot, triggered from the portal)
[Service]
Type=oneshot
ExecStart=${INSTALL_DIR}/apply-update.sh
# Root a propósito: instala el binario en /opt, units y reinicia servicios (lo que el update exige).
StandardOutput=journal
StandardError=journal
SyslogIdentifier=voxywatch-apply-update
EOF

# ── Web access applier (oneshot, root) ───────────────────────────────────────
# The portal only writes a bounded JSON request. This fixed root-owned helper
# validates the mode/host, refuses unmanaged Caddyfiles and rolls back Caddy,
# config and the systemd override if reload or portal restart fails.
cat > /etc/systemd/system/voxywatch-apply-web-access.service << EOF
[Unit]
Description=VoxyWatch — apply managed HTTPS web access (one-shot)
After=caddy.service
[Service]
Type=oneshot
ExecStart=${INSTALL_DIR}/apply-web-access.py
UMask=0027
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
StandardOutput=journal
StandardError=journal
SyslogIdentifier=voxywatch-apply-web-access
EOF

cat > /etc/systemd/system/voxywatch-apply-transcript-storage.service << EOF
[Unit]
Description=VoxyWatch — migrate transcript storage (one-shot)
After=local-fs.target
[Service]
Type=oneshot
ExecStart=${INSTALL_DIR}/apply-transcript-storage.py
UMask=0027
PrivateTmp=true
ProtectHome=true
StandardOutput=journal
StandardError=journal
SyslogIdentifier=voxywatch-apply-transcript-storage
EOF

# ── SIPREC SRS (grabación directa desde SBC) — proceso APARTE, OFF por default ──
# v2.81: el SRS recibe SIPREC del SBC y escribe al MISMO almacén .seg/.idx que el sniffer.
# Se instala DORMANTE y NI SIQUIERA se habilita/arranca: el unit queda en disco, detenido y
# disabled. El admin lo activa explícitamente al prender SIPREC (siprec_enabled=true en
# Settings → SIPREC  +  systemctl enable --now voxywatch-srs). Doble candado: aunque alguien
# lo arranque, el flag siprec_enabled=false (default) hace que salga sin abrir puertos.
# Así una instalación previa (cuyo settings.json no trae la clave) JAMÁS expone el 5060.
# Si el SRS cae, la captura HEP NO se ve afectada (proceso separado). SRTP: pylibsrtp (best-effort).
if [ -f "${INSTALL_DIR}/voxywatch_srs.py" ]; then
  info "Provisioning SIPREC SRS (OFF by default)..."
  # Una instalación nueva queda dormida. En una actualización, preservar el opt-in solo si
  # coinciden las dos fuentes de verdad: unit previamente enabled + flag persistido true.
  # Esto evita apagar grabación SIPREC en cada release sin revivir el bug histórico default-ON.
  SRS_RESTORE_ENABLED=0
  if systemctl is-enabled --quiet voxywatch-srs.service 2>/dev/null \
     && python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); raise SystemExit(0 if d.get("siprec_enabled") is True else 1)' \
          "${DATA_DIR}/voxywatch_settings.json" 2>/dev/null; then
    SRS_RESTORE_ENABLED=1
  fi
  systemctl stop voxywatch-srs.service >/dev/null 2>&1 || true
  # The isolated SRTP environment is preserved on normal product updates.
  # It is created on first install and refreshed only in an explicit external
  # dependency maintenance run. The approved pylibsrtp version is exact.
  SRS_PY="/usr/bin/python3"
  # Legacy environments may be service-writable. Neither their interpreter nor
  # their configuration is ever executed or rewritten with root authority.
  if [ -x "${INSTALL_DIR}/srs-venv/bin/python" ] \
     && [ "$REFRESH_EXTERNAL_DEPS" = "0" ]; then
    SRS_PY="${INSTALL_DIR}/srs-venv/bin/python"
    if [ -f "${INSTALL_DIR}/srs-venv/pyvenv.cfg" ] \
       && ! grep -Eq '^include-system-site-packages[[:space:]]*=[[:space:]]*true' "${INSTALL_DIR}/srs-venv/pyvenv.cfg"; then
      runuser -u "$SERVICE_USER" -- /usr/bin/env -i PATH=/usr/bin:/bin \
        /usr/bin/sed -i -E 's/^include-system-site-packages[[:space:]]*=.*/include-system-site-packages = true/' \
        "${INSTALL_DIR}/srs-venv/pyvenv.cfg" \
        || err "Legacy SRS environment requires a controlled dependency refresh"
    fi
    runuser -u "$SERVICE_USER" -- /usr/bin/env -i PATH=/usr/bin:/bin "$SRS_PY" -I -c 'import psycopg2' >/dev/null 2>&1 \
      || err "SRS environment cannot load the required distro psycopg2 package"
    ok "SRS: preserving installed secure-media environment"
  elif [ "$UPDATE_MODE" = "0" ] || [ "$REFRESH_EXTERNAL_DEPS" = "1" ]; then
    if command -v apt-get >/dev/null 2>&1 && ! python3 -m ensurepip --version >/dev/null 2>&1; then
      apt-get install -y --no-install-recommends python3-venv >/dev/null 2>&1 || true
    fi
    SRS_STAGE="$(mktemp -d "${INSTALL_DIR}/.srs-venv-new.XXXXXXXX")" || err "Could not stage a trusted SRS environment"
    if (umask 022; /usr/bin/python3 -I -m venv --system-site-packages "$SRS_STAGE") >/dev/null 2>&1; then
    SRS_VPY="${SRS_STAGE}/bin/python"
    [ -x "${SRS_STAGE}/bin/pip" ] || "$SRS_VPY" -I -m ensurepip >/dev/null 2>&1 || true
    if (umask 022; "$SRS_VPY" -I -m pip install --quiet --disable-pip-version-check 'pylibsrtp==1.0.0') > /var/log/voxywatch-srs-pip.log 2>&1; then
      "$SRS_VPY" -I -c 'import psycopg2' >/dev/null 2>&1 \
        || err "SRS environment cannot load the required distro psycopg2 package"
      # Keep legacy bytes for recovery; changing ownership cannot make them trusted.
      if [ -e "${INSTALL_DIR}/srs-venv" ] || [ -L "${INSTALL_DIR}/srs-venv" ]; then
        mv -T "${INSTALL_DIR}/srs-venv" "${SRS_STAGE}.previous"
      fi
      chmod 755 "$SRS_STAGE"
      mv -T "$SRS_STAGE" "${INSTALL_DIR}/srs-venv"
      SRS_PY="${INSTALL_DIR}/srs-venv/bin/python"
      ok "SRS: approved pylibsrtp 1.0.0 installed (SRTP available)"
    else
      if [ -x "${INSTALL_DIR}/srs-venv/bin/python" ]; then
        SRS_PY="${INSTALL_DIR}/srs-venv/bin/python"
        runuser -u "$SERVICE_USER" -- /usr/bin/env -i PATH=/usr/bin:/bin "$SRS_PY" -I -c 'import psycopg2' >/dev/null 2>&1 \
          || err "Preserved SRS environment cannot load the required distro psycopg2 package"
      fi
      warn "SRS: dependency refresh unavailable; preserving the previous environment when present, otherwise cleartext RTP only. Details: /var/log/voxywatch-srs-pip.log"
    fi
    else
      warn "SRS: could not create venv (install python3-venv) → SRS will run with the system python, without SRTP."
    fi
  else
    warn "SRS dependency environment is missing; normal updates do not install external software. Run a controlled refresh to enable SRTP."
  fi
  cat > /etc/systemd/system/voxywatch-srs.service << EOF
[Unit]
Description=VoxyWatch SRS (SIPREC Session Recording Server)
Documentation=https://voxywatch.com/docs
After=network-online.target ${PG_SERVICE} voxywatch.service
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${DATA_DIR}
ExecStart=${SRS_PY} ${INSTALL_DIR}/voxywatch_srs.py
Environment=VOXYWATCH_DATA_DIR=${DATA_DIR}
Environment=VW_SRS_ACTIVE_STATUS_FILE=/run/voxywatch-srs/active.json
Environment=PGHOST=${PG_SOCKET_DIR}
Environment=PGPORT=${PG_PORT}
Environment=PGDATABASE=${DB_NAME}
Environment=PGUSER=${DB_USER}
Restart=on-failure
RestartSec=5
UMask=0027
RuntimeDirectory=voxywatch-srs
RuntimeDirectoryMode=0750
NoNewPrivileges=true
ProtectSystem=full
PrivateTmp=true
ReadWritePaths=${DATA_DIR} ${PG_SOCKET_DIR}
StandardOutput=journal
StandardError=journal
SyslogIdentifier=voxywatch-srs

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload 2>/dev/null || true
  if [ "$SRS_RESTORE_ENABLED" = "1" ]; then
    systemctl enable --now voxywatch-srs.service >/dev/null 2>&1 \
      || warn "SRS was opted in but could not be restarted; check systemctl status voxywatch-srs"
    ok "SIPREC SRS updated and prior explicit opt-in restored"
  else
    systemctl disable --now voxywatch-srs.service >/dev/null 2>&1 || true
    ok "SIPREC SRS installed (DORMANT and disabled; enable it with siprec_enabled=true + systemctl enable --now voxywatch-srs)"
  fi
fi

# ── Managed AI runtime — isolated process, loopback-only ────────────────────
if [ -f "${INSTALL_DIR}/agentic/voxywatch_agentic.py" ]; then
  info "Provisioning VoxyWatch managed AI runtime..."
  if [ -f "${INSTALL_DIR}/agentic/voxywatch-agentic.service" ]; then
    install -o root -g root -m 644 "${INSTALL_DIR}/agentic/voxywatch-agentic.service" /etc/systemd/system/voxywatch-agentic.service
  else
    cat > /etc/systemd/system/voxywatch-agentic.service << EOF
[Unit]
Description=VoxyWatch Managed AI Runtime
After=network-online.target voxywatch.service
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${INSTALL_DIR}/agentic
EnvironmentFile=-${CONF_FILE}
Environment=VOXYWATCH_AGENTIC_HOST=127.0.0.1
Environment=VOXYWATCH_AGENTIC_PORT=3081
ExecStart=${INSTALL_DIR}/agentic/run-agentic.sh
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=${DATA_DIR}
CapabilityBoundingSet=
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
SyslogIdentifier=voxywatch-agentic

[Install]
WantedBy=multi-user.target
EOF
  fi
  systemctl daemon-reload 2>/dev/null || true
  NEEDS_REPAIR=0
  timeout 45s "${INSTALL_DIR}/agentic/install-agentic-deps.sh" --check >/dev/null 2>&1 || NEEDS_REPAIR=1
  if [ "$UPDATE_MODE" = "0" ] || [ "$REFRESH_EXTERNAL_DEPS" = "1" ] \
     || [ "$NEEDS_REPAIR" = "1" ]; then
    if [ -x "${INSTALL_DIR}/agentic/install-agentic-deps.sh" ]; then
      info "Validating managed AI runtime..."
      # repair/self-check is mandatory: the helper verifies the lock hash,
      # resolved version and pip check before the service can start.
      if "${INSTALL_DIR}/agentic/install-agentic-deps.sh" >/var/log/voxywatch-agentic-deps.log 2>&1 \
         && timeout 45s "${INSTALL_DIR}/agentic/install-agentic-deps.sh" --check >/dev/null 2>&1; then
        install -o root -g voxywatch -m 640 /dev/null "${INSTALL_DIR}/agentic/.managed-runtime-v1"
        ok "Managed AI runtime verified"
      else
        err "Managed AI runtime dependencies could not be installed or verified. The previous valid runtime was preserved. Contact support@voxywatch.com"
      fi
    else
      err "Managed AI runtime repair tool is missing. Contact support@voxywatch.com"
    fi
  elif [ "$AGENTIC_WAS_ENABLED" = "1" ] || [ "$AGENTIC_WAS_ACTIVE" = "1" ]; then
    info "Preserving installed Agentic Python dependencies (normal VoxyWatch update)"
  fi
  timeout 45s "${INSTALL_DIR}/agentic/install-agentic-deps.sh" --check >/dev/null 2>&1 \
    || err "Managed AI runtime is not healthy; installation cannot be marked ready. Contact support@voxywatch.com"
  if [ "$COLD_PREPARATION_ONLY" = 1 ]; then
    ok "Managed AI runtime verified; service remains disabled during cold preparation"
  else
    systemctl enable voxywatch-agentic.service >/dev/null 2>&1 || true
    systemctl restart voxywatch-agentic.service >/dev/null 2>&1 || err "Managed AI runtime could not start. Contact support@voxywatch.com"
    ok "Managed AI runtime ready"
  fi
fi

# ── Service-control scripts (opt-in privilege grant) ──────────────────────────
# Generated ALWAYS so the admin can enable/disable later without reinstalling.
# Executed now only if the admin opted in above. The grant is scoped via a polkit
# rule (works with NoNewPrivileges=true — busctl/systemctl only send a D-Bus
# message; systemd performs the action after polkit authorizes it).
cat > "${INSTALL_DIR}/enable-service-control.sh" << 'ENABLE_EOF'
#!/bin/bash
# VoxyWatch — grant the portal permission to manage ONLY its own services.
# Usage (as root):  sudo /opt/voxywatch/enable-service-control.sh
set -euo pipefail
[ "$EUID" -ne 0 ] && { echo "Must run as root:  sudo $0"; exit 1; }
SERVICE_USER="voxywatch"
CONF_FILE="/etc/voxywatch/voxywatch.conf"

# Never claim success by writing a rule that no authorization daemon can load.
command -v pkaction >/dev/null 2>&1 || {
  echo "polkit is required for service control. Install package 'polkitd' and retry." >&2
  exit 1
}

# 1) polkit rule — scoped to VoxyWatch's own units only
mkdir -p /etc/polkit-1/rules.d
cat > /etc/polkit-1/rules.d/49-voxywatch.rules << RULE
// VoxyWatch: allow ${SERVICE_USER} to manage ONLY its own services.
polkit.addRule(function(action, subject) {
    if (subject.user != "${SERVICE_USER}") return;
    if (action.id == "org.freedesktop.systemd1.manage-units") {
        var u = action.lookup("unit");
        var verb = action.lookup("verb");
        if (u == "voxywatch-sniffer.service" || u == "voxywatch-srs.service" ||
            u == "voxywatch-probe.service" ||
            u == "voxywatch-capture-agent.service" ||
            u == "voxywatch-agentic.service") {
            if (verb == "start" || verb == "stop" || verb == "restart") return polkit.Result.YES;
        }
        if ((u == "voxywatch-apply-update.service" ||
            u == "voxywatch-apply-web-access.service" ||
            u == "voxywatch-apply-transcript-storage.service") && verb == "start")
            return polkit.Result.YES;
    }
    // enable/disable persistente SOLO del SRS (la pestaña Settings → SIPREC lo activa en boot).
    if (action.id == "org.freedesktop.systemd1.manage-unit-files") {
        var uf = action.lookup("unit");
        if (uf == "voxywatch-srs.service" || uf == "voxywatch-probe.service" || uf == "voxywatch-capture-agent.service" || uf == "voxywatch-agentic.service")
            return polkit.Result.YES;
    }
});
RULE
chmod 644 /etc/polkit-1/rules.d/49-voxywatch.rules

# Remove the historical OS-settings write grant. Timezone, NTP and DNS are
# diagnostic/read-only in current VoxyWatch releases.
rm -f /etc/systemd/system/voxywatch.service.d/service-control.conf

# 2b) limpiar el sudoers de update de v2.83.0 (inútil bajo NoNewPrivileges=true: sudo no puede
# escalar desde el portal). El one-click update ahora va por D-Bus+polkit (manage-units del
# unit voxywatch-apply-update.service, ya cubierto por la regla de arriba) — no por sudo.
rm -f /etc/sudoers.d/voxywatch-update

# 3) persist state + reload
# Preserve confidential configuration through the complete helper, including
# its final state write. The config directory is group-writable: stage outside
# it, reject linked inputs, and never use a predictable sibling temporary file.
python3 - "$CONF_FILE" enabled <<'SERVICE_CONTROL_CONFIG_PY'
import os
import shutil
import stat
import sys
import tempfile

config, state = sys.argv[1:]
fd = os.open(config, os.O_RDONLY | os.O_NOFOLLOW)
with os.fdopen(fd, 'rb') as source:
    metadata = os.fstat(source.fileno())
    if not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.geteuid():
        raise SystemExit('Service-control configuration must be a regular file owned by the caller')
    content = b''.join(line for line in source.read().splitlines(keepends=True)
                       if not line.startswith(b'SERVICE_CONTROL='))
if content and not content.endswith(b'\n'):
    content += b'\n'
content += ('SERVICE_CONTROL=' + state + '\n').encode('ascii')
parent = os.path.dirname(os.path.dirname(config))
parent_metadata = os.stat(parent, follow_symlinks=False)
if (not stat.S_ISDIR(parent_metadata.st_mode) or parent_metadata.st_uid != os.geteuid()
        or parent_metadata.st_mode & 0o022):
    raise SystemExit('Service-control staging parent must be protected from other users')
staging = tempfile.mkdtemp(prefix='.voxywatch-config-', dir=parent)
try:
    temporary = os.path.join(staging, 'config')
    with open(temporary, 'xb') as target:
        target.write(content)
        target.flush()
        os.fchown(target.fileno(), metadata.st_uid, metadata.st_gid)
        os.fchmod(target.fileno(), 0o640)
        os.fsync(target.fileno())
    os.replace(temporary, config)
finally:
    shutil.rmtree(staging)
SERVICE_CONTROL_CONFIG_PY
systemctl reload polkit 2>/dev/null || systemctl restart polkit 2>/dev/null || true
systemctl daemon-reload
systemctl restart voxywatch 2>/dev/null || true
echo "✓ Service control ENABLED — the portal can restart VoxyWatch services and apply signed updates with one click."
ENABLE_EOF
chmod 750 "${INSTALL_DIR}/enable-service-control.sh"
chown root:voxywatch "${INSTALL_DIR}/enable-service-control.sh" 2>/dev/null || true

cat > "${INSTALL_DIR}/disable-service-control.sh" << 'DISABLE_EOF'
#!/bin/bash
# VoxyWatch — revoke the portal's permission to manage services.
# Usage (as root):  sudo /opt/voxywatch/disable-service-control.sh
set -euo pipefail
[ "$EUID" -ne 0 ] && { echo "Must run as root:  sudo $0"; exit 1; }
CONF_FILE="/etc/voxywatch/voxywatch.conf"
rm -f /etc/polkit-1/rules.d/49-voxywatch.rules
rm -f /etc/polkit-1/rules.d/49-voxywatch-sniffer.rules
rm -f /etc/systemd/system/voxywatch.service.d/service-control.conf
rm -f /etc/sudoers.d/voxywatch-update
# Preserve confidential configuration through the complete helper, including
# its final state write. The config directory is group-writable: stage outside
# it, reject linked inputs, and never use a predictable sibling temporary file.
python3 - "$CONF_FILE" disabled <<'SERVICE_CONTROL_CONFIG_PY'
import os
import shutil
import stat
import sys
import tempfile

config, state = sys.argv[1:]
fd = os.open(config, os.O_RDONLY | os.O_NOFOLLOW)
with os.fdopen(fd, 'rb') as source:
    metadata = os.fstat(source.fileno())
    if not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.geteuid():
        raise SystemExit('Service-control configuration must be a regular file owned by the caller')
    content = b''.join(line for line in source.read().splitlines(keepends=True)
                       if not line.startswith(b'SERVICE_CONTROL='))
if content and not content.endswith(b'\n'):
    content += b'\n'
content += ('SERVICE_CONTROL=' + state + '\n').encode('ascii')
parent = os.path.dirname(os.path.dirname(config))
parent_metadata = os.stat(parent, follow_symlinks=False)
if (not stat.S_ISDIR(parent_metadata.st_mode) or parent_metadata.st_uid != os.geteuid()
        or parent_metadata.st_mode & 0o022):
    raise SystemExit('Service-control staging parent must be protected from other users')
staging = tempfile.mkdtemp(prefix='.voxywatch-config-', dir=parent)
try:
    temporary = os.path.join(staging, 'config')
    with open(temporary, 'xb') as target:
        target.write(content)
        target.flush()
        os.fchown(target.fileno(), metadata.st_uid, metadata.st_gid)
        os.fchmod(target.fileno(), 0o640)
        os.fsync(target.fileno())
    os.replace(temporary, config)
finally:
    shutil.rmtree(staging)
SERVICE_CONTROL_CONFIG_PY
systemctl reload polkit 2>/dev/null || systemctl restart polkit 2>/dev/null || true
systemctl daemon-reload
systemctl restart voxywatch 2>/dev/null || true
echo "✓ Service control DISABLED — the portal will now show manual commands instead."
DISABLE_EOF
chmod 750 "${INSTALL_DIR}/disable-service-control.sh"
chown root:voxywatch "${INSTALL_DIR}/disable-service-control.sh" 2>/dev/null || true

# ── Privileged update helper (root-owned) ─────────────────────────────────────
# Installed ALWAYS. Root-owned, group-executable by voxywatch but NOT writable by it
# (0750 root:voxywatch). Lets the portal apply a one-click update through the scoped
# systemd/polkit unit WITHOUT granting general root. It only ever
# runs the OFFICIAL signed installer in --update mode — the unprivileged caller cannot
# inject a target (no arguments are honored), and install.sh re-verifies GPG + SHA-256
# before touching anything. This is the single privileged operation the portal can run.
cat > "${INSTALL_DIR}/apply-update.sh" << UPDHELPER
#!/bin/bash
# VoxyWatch — privileged update helper. DO NOT add arguments here: the polkit grant is
# scoped to the fixed systemd unit, so the caller can only ask for the official latest.
set -euo pipefail
LOG=/var/log/voxywatch-update.log
exec >> "\$LOG" 2>&1
echo "[\$(date -Is)] apply-update invoked (euid=\$EUID)"
if [ "\$EUID" -ne 0 ]; then echo "ERROR: must run as root"; exit 1; fi
TRUSTED_INSTALLER="${INSTALL_DIR}/install.sh"
if [ ! -f "\$TRUSTED_INSTALLER" ] || [ ! -O "\$TRUSTED_INSTALLER" ]; then
  echo "ERROR: trusted root-owned installer is missing"; exit 1
fi
if find "\$TRUSTED_INSTALLER" -maxdepth 0 -perm /022 -print -quit | grep -q .; then
  echo "ERROR: trusted installer is writable by group or others"; exit 1
fi
echo "[\$(date -Is)] running trusted local install.sh --update"
# Reemplaza el proceso del helper. El instalador sobrescribe apply-update.sh durante
# el upgrade; si Bash siguiera leyendo este archivo después, podría mezclar bytes de
# ambas versiones y terminar con un falso error de sintaxis aunque el update concluyera.
exec bash "\$TRUSTED_INSTALLER" --update
UPDHELPER
chmod 750 "${INSTALL_DIR}/apply-update.sh"
# Ownership is SECURITY-CRITICAL (must be root-owned so voxywatch can't rewrite what it sudo-runs).
# No `|| true` here: with set -e a failed chown aborts the install — fail closed.
chown root:voxywatch "${INSTALL_DIR}/apply-update.sh"
ok "Service-control scripts installed"

# Clean up any legacy unconditional rule from earlier installs
rm -f /etc/polkit-1/rules.d/49-voxywatch-sniffer.rules 2>/dev/null || true

if [ "$SERVICE_CONTROL" = "yes" ]; then
  info "Enabling service control (opted in)..."
  bash "${INSTALL_DIR}/enable-service-control.sh" || warn "Could not enable service control automatically"
else
  # Make sure no stale grant remains when the admin opted out
  rm -f /etc/polkit-1/rules.d/49-voxywatch.rules /etc/systemd/system/voxywatch.service.d/service-control.conf /etc/sudoers.d/voxywatch-update 2>/dev/null || true
  systemctl reload polkit 2>/dev/null || true
fi

systemctl daemon-reload
if [ "$COLD_PREPARATION_ONLY" = 1 ]; then
  ok "Systemd units installed; portal and capture remain disabled during cold preparation"
else
  systemctl enable voxywatch voxywatch-sniffer
  ok "Systemd units installed and enabled"
fi

# ── Cluster node unit (opt-in, F3.4) ─────────────────────────────────────────
# La unidad voxywatch-node.service se instala DESHABILITADA y nunca se inicia aquí.
# Preflight fail-closed: si arch/systemd/unidad no son válidos, no se toca nada y
# la instalación principal continúa (el nodo es opcional). Recibo en /var/log.
if [ -x "${EXTRACTED}/install-node-unit.sh" ] && [ -f "${EXTRACTED}/voxywatch-node.service" ]; then
  if bash "${EXTRACTED}/install-node-unit.sh" --source "${EXTRACTED}/voxywatch-node.service" \
       --receipt /var/log/voxywatch-node-unit.json 2>/dev/null; then
    ok "Cluster node unit installed (opt-in, DISABLED — activate manually with 'systemctl enable --now voxywatch-node' after 'cluster config apply')"
  else
    info "Cluster node unit not installed (preflight failed); install is unaffected — node role stays opt-in manual"
  fi
else
  info "Cluster node unit artifacts not present in this bundle; skipping opt-in node unit"
fi

# ── Updates: aviso en el portal, NO auto-aplicar (v2.80) ────────────────────────
# A partir de v2.80 VoxyWatch NO se auto-actualiza. El portal verifica cada hora si
# hay una versión nueva y la avisa en la campana; el admin aplica con un clic desde
# el encabezado de Settings (POST /api/update, firmado + SHA256). Esto le da control
# total al operador (nada cambia solo a media operación).
#
# MIGRACIÓN: si esta instalación venía con el auto-updater viejo (timer/servicio
# diario que aplicaba solo), lo retiramos aquí. Idempotente: si no existe, no hace nada.
# ⚠ OJO (lección v2.80.1): cuando el updater VIEJO dispara este install.sh, lo corre DENTRO
# de `voxywatch-update.service`. Por eso NUNCA hacemos `systemctl stop voxywatch-update.service`
# aquí — nos mataríamos a nosotros mismos (SIGTERM) a media instalación. Basta con deshabilitar
# el TIMER (corta disparos futuros) y BORRAR los archivos de unidad: el oneshot en curso termina
# solo y `daemon-reload` no mata procesos vivos.
info "Removing legacy auto-updater (updates are now opt-in from the portal)..."
systemctl disable --now voxywatch-update.timer >/dev/null 2>&1 || true
rm -f /etc/systemd/system/voxywatch-update.timer \
      /etc/systemd/system/voxywatch-update.service \
      "${INSTALL_DIR}/voxywatch-update.sh" 2>/dev/null || true
systemctl daemon-reload
ok "Updates: opt-in — the portal notifies you, the admin applies with one click"

# ── Start services ────────────────────────────────────────────────────────────
if [ "$COLD_PREPARATION_ONLY" = 1 ]; then
  for _cold_required in voxywatch voxywatch-sniffer voxywatch-node; do
    _cold_load="$(systemctl show -p LoadState --value "$_cold_required")" || err "Could not verify required cold service unit"
    [ "$_cold_load" = loaded ] || err "Cold preparation stopped: a mandatory product unit is missing or invalid"
  done
  for _cold_svc in voxywatch voxywatch-sniffer voxywatch-node voxywatch-srs voxywatch-agentic voxywatch-capture-agent; do
    _cold_state="$(systemctl show -p ActiveState --value "$_cold_svc")" || err "Could not verify cold preparation service state"
    [ "$_cold_state" = inactive ] || err "Cold preparation stopped: a product service became active"
  done
  # Cold admission requires explicit, readable settings. Materialize the
  # existing defaults for a fresh install, as the service account and never
  # overwriting any settings the operator already supplied. An interrupted
  # seed must not be mistaken for an activated install.
  _cold_settings="${DATA_DIR}/voxywatch_settings.json"
  if [ ! -e "$_cold_settings" ] && [ ! -L "$_cold_settings" ]; then
    runuser -u "$SERVICE_USER" -- /bin/bash -c 'umask 077; set -o noclobber; printf "%s\n" "{}" > "$1"' -- "$_cold_settings" \
      || err "Could not prepare default cold settings; capture remains stopped"
  fi
  [ -f "$_cold_settings" ] && [ ! -L "$_cold_settings" ] || err "Cold settings file is unavailable or unsafe"
  install -o root -g root -m 0600 /etc/voxywatch-cold/provisioning.json /etc/voxywatch-cold/staging-complete.json
  ok "Signed files and database schema staged for cold provisioning; no capture service has started"
  exit 0
fi
info "Starting services..."
systemctl start voxywatch-sniffer
systemctl start voxywatch
if [ "$MIRROR_RESTORE_ACTIVE" = "1" ]; then
  systemctl restart voxywatch-capture-agent.service >/dev/null 2>&1 \
    || err "Capture Agent was active but could not be restarted"
fi
_activate_managed_https() {
  [ "$HTTPS_MODE" != "legacy" ] || return 0
  local remaining=0 state
  systemctl enable caddy >/dev/null 2>&1 || err "Caddy could not be enabled"
  # A normal signed application update deliberately preserves the already
  # validated Caddyfile. Reloading it anyway creates a needless failure point:
  # a transient systemd/Caddy control-plane error can roll back an otherwise
  # healthy application update even though HTTPS is serving normally. Reload
  # only when this run changed the managed proxy configuration, or when Caddy
  # is not already active and must be started.
  if [ "$CADDY_CONFIG_CHANGED" = "1" ] || ! systemctl is-active --quiet caddy 2>/dev/null; then
    systemctl reload-or-restart caddy >/dev/null 2>&1 || err "Caddy could not load managed HTTPS"
    remaining=5
  else
    ok "caddy already active; managed HTTPS configuration preserved"
  fi
  # Only a successful reload can justify waiting. Probe again after each
  # one-second interval, including the last, without repeating the mutation.
  until systemctl is-active --quiet caddy 2>/dev/null; do
    [ "$remaining" -gt 0 ] || err "Caddy HTTPS service is not active"
    state=$(systemctl show caddy --property=ActiveState --value 2>/dev/null) || err "Caddy HTTPS service is not active"
    case "$state" in
      activating|reloading) sleep 1 ;;
      *) err "Caddy HTTPS service is not active" ;;
    esac
    remaining=$((remaining - 1))
  done
  ok "caddy active (${HTTPS_MODE} HTTPS)"
}

_activate_managed_https

# v2.0.4: verificar que ambos quedaron activos (un update no debe dejar el sistema
# abajo). Si alguno no levantó, reintentar una vez y avisar dónde mirar.
sleep 1
SERVICE_START_FAILED=0
for _svc in voxywatch-sniffer voxywatch; do
  if systemctl is-active --quiet "$_svc"; then
    ok "${_svc} active"
  else
    warn "${_svc} did not come up — retrying..."
    systemctl restart "$_svc" 2>/dev/null || true
    sleep 1
    if systemctl is-active --quiet "$_svc"; then
      ok "${_svc} active (after retry)"
    else
      warn "${_svc} is NOT active — check: journalctl -u ${_svc} -n 50 --no-pager"
      SERVICE_START_FAILED=1
    fi
  fi
done
[ "$SERVICE_START_FAILED" = "0" ] \
  || err "Installation files were applied, but one or more core services failed health verification"

if [ "$V5_INITIALIZATION_REQUIRED" = 1 ]; then
  # An armed request may have committed even if its response was lost. Do not
  # restore older executables or retry POST after this point; retain the receipt.
  ROLLBACK_READY=0
  "${INSTALL_DIR}/voxywatch-portal" --installed-initialization-run \
    || err "Local initialization is unconfirmed; retain the root receipt and reconcile without another dispatch"
else
  printf '%s\n' "$INIT_TARGET" | "${INSTALL_DIR}/voxywatch-portal" --installed-initialization-verify-existing \
    || err "Existing local authority or installed portal identity is unconfirmed"
fi

# The new release is healthy. Keep the root-only snapshot for an explicit
# operator rollback, but disarm automatic restoration before final reporting.
ROLLBACK_READY=0
trap '_unexpected_installer_error "$?" "$LINENO"' ERR

# ── Get HWID ──────────────────────────────────────────────────────────────────
SERVER_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || echo "YOUR-IP")
HWID=""
if command -v node &>/dev/null && [ -f "${INSTALL_DIR}/get-hwid.js" ]; then
  HWID=$(node "${INSTALL_DIR}/get-hwid.js" 2>/dev/null | grep -oP '[0-9a-f]{32}' | head -1 || true)
fi

# ── Final summary ─────────────────────────────────────────────────────────────
if declare -F _progress_draw >/dev/null 2>&1; then
  VW_PROGRESS=100
  _progress_draw "$VW_PROGRESS"
  printf '\n' >&3
  exec 1>&3 2>&4
fi
echo ""
echo "══════════════════════════════════════════════"
if [ "$UPDATE_MODE" = "1" ] && [ "$EXISTING_INSTALL" = "1" ]; then
  echo -e "  ${GREEN}✓ VoxyWatch updated successfully${NC}"
  if [ -n "$PREVIOUS_VERSION" ] && [ "$PREVIOUS_VERSION" != "$VERSION" ]; then
    echo "    Version: v${PREVIOUS_VERSION} → v${VERSION}"
  else
    echo "    Version: v${VERSION}"
  fi
  echo "    Existing configuration and user credentials were preserved."
else
  echo -e "  ${GREEN}✓ VoxyWatch v${VERSION} installed successfully${NC}"
  if [ "$EXISTING_INSTALL" = "1" ]; then
    echo "    Existing configuration and user credentials were preserved."
  fi
fi
echo "══════════════════════════════════════════════"
echo ""
echo -e "  ${BOLD}Web portal:${NC}"
if [ "$HTTPS_MODE" = "legacy" ]; then
  echo -e "  ${CYAN}Use the existing HTTPS endpoint${NC}"
else
  echo -e "  ${CYAN}https://${HTTPS_AUTHORITY}${NC}"
  [ "$HTTPS_MODE" = "internal" ] && echo "  Private CA: clients must trust Caddy's root certificate once."
fi
if [ "$UPDATE_MODE" = "0" ] || [ "$EXISTING_INSTALL" = "0" ]; then
  echo ""
  if [ "$EXISTING_INSTALL" = "0" ]; then
    echo -e "  ${BOLD}Initial credentials / Credenciales iniciales:${NC}"
    echo "    Username: admin"
    echo "    Password: voxywatch"
    echo "    Usuario: admin · Contraseña: voxywatch"
    echo -e "  ${YELLOW}  ⚠  Change it at first login / Cámbiela al iniciar sesión.${NC}"
  else
    echo "    Sign in with your existing account / Inicie sesión con su cuenta existente."
  fi
  echo ""
  if [ -n "$HWID" ]; then
    echo -e "  ${BOLD}Hardware ID (HWID)${NC} — required when purchasing a license:"
    echo -e "  ${CYAN}${HWID}${NC}"
    echo "    Find it later in Settings → License, or run:"
    echo "      node ${INSTALL_DIR}/get-hwid.js"
    echo ""
  fi
  echo -e "  ${BOLD}License${NC} (optional — free tier works without one):"
  echo -e "  Purchase: ${CYAN}https://voxywatch.com/pricing/${NC}"
  echo "    Once received, upload from the portal: Settings → License"
  echo "    Or securely from the command line:"
  echo "      sudo ${INSTALL_DIR}/voxywatch-portal license install /path/to/license.key"
  echo "      sudo ${INSTALL_DIR}/voxywatch-portal license install --stdin < license.key"
  echo "    Unified administration: sudo voxywatch --help (legacy alias: voxywatch-license)"
  echo ""
  echo -e "  ${BOLD}LLM credential${NC} (optional, never pass the value as an argument):"
  echo "      sudo voxywatch-ai-key set --provider openai --stdin"
  echo "    Or select a customer-managed system credential/environment in Settings → LLM"
  echo ""
  echo -e "  ${BOLD}Initial setup CLI${NC} (LLM selection, trunks and IP directory; no secrets):"
  echo "      sudo voxywatch-setup status"
  echo "      sudo voxywatch-setup validate --stdin < setup.json"
  echo "    AI-assisted setup is also available through MCP:"
  echo "      Settings → MCP connections"
fi
echo ""
echo -e "  ${BOLD}Updates:${NC} opt-in — the portal checks hourly and notifies you in the bell 🔔"
echo "    First upgrade to V5: planned administrator update with exact target/prior pins."
echo "    Primer salto a V5: actualización administrativa planificada con pins exactos."
echo ""
[ -z "${INSTALL_LOG:-}" ] || rm -f "$INSTALL_LOG"

} # end of main()

main "$@"
