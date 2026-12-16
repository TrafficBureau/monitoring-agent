#!/usr/bin/env bash
# =============================================================================
#  TrafficBureau — агент моніторингу серверів
#  https://github.com/TrafficBureau/monitoring-agent
#
#  Встановлення (команду з токеном видає дашборд, кнопка «Додати сервер»):
#    curl -fsSL https://raw.githubusercontent.com/TrafficBureau/monitoring-agent/vX.Y.Z/install.sh \
#      | sudo bash -s -- --url https://mon.example.com --token XXXX
#
#  Оновлення (токен і адреса залишаються з попереднього встановлення):
#    curl -fsSL https://raw.githubusercontent.com/TrafficBureau/monitoring-agent/vX.Y.Z/install.sh | sudo bash
#
#  Видалення:
#    curl -fsSL https://raw.githubusercontent.com/TrafficBureau/monitoring-agent/vX.Y.Z/install.sh | sudo bash -s -- --uninstall
#
#  Агент лише НАДСИЛАЄ дані на дашборд. Він не відкриває портів, не приймає
#  команд і нічого не змінює на сервері. Працює під окремим користувачем
#  без прав root.
#
#  Цей файл згенеровано з src/ скриптом build.sh — не редагуйте його вручну.
# =============================================================================
set -euo pipefail

AGENT_VERSION="__AGENT_VERSION__"
PREFIX="/opt/mon-agent"
CONF_DIR="/etc/mon-agent"
CONF="${CONF_DIR}/agent.conf"
AGENT_USER="mon-agent"
UNIT="/etc/systemd/system/mon-agent.service"
APT_SERVICE="/etc/systemd/system/mon-agent-apt-update.service"
APT_TIMER="/etc/systemd/system/mon-agent-apt-update.timer"

URL=""
TOKEN=""
DO_UNINSTALL=0
WITH_APT_TIMER=1

say()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Використання: install.sh [--url URL --token TOKEN] [--no-apt-timer] [--uninstall]
  --url URL        адреса дашборда, напр. https://mon.panel-bureau.tech
  --token TOKEN    токен сервера (видає дашборд)
  --no-apt-timer   не додавати таймер, що раз на 6 год оновлює списки пакетів (apt-get update)
  --uninstall      повністю видалити агента
Без параметрів — оновлення агента зі збереженням поточних налаштувань.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --url)        URL="${2:-}"; shift 2 ;;
    --url=*)      URL="${1#*=}"; shift ;;
    --token)      TOKEN="${2:-}"; shift 2 ;;
    --token=*)    TOKEN="${1#*=}"; shift ;;
    --no-apt-timer) WITH_APT_TIMER=0; shift ;;
    --uninstall)  DO_UNINSTALL=1; shift ;;
    -h|--help)    usage; exit 0 ;;
    *) usage; die "Невідомий параметр: $1" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "Запустіть через sudo (потрібні права root для встановлення)."
command -v systemctl >/dev/null 2>&1 || die "Потрібен systemd."

# ----------------------------------------------------------------- uninstall
if [ "$DO_UNINSTALL" -eq 1 ]; then
  say "Видаляю агента моніторингу..."
  systemctl disable --now mon-agent.service >/dev/null 2>&1 || true
  systemctl disable --now mon-agent-apt-update.timer >/dev/null 2>&1 || true
  rm -f "$UNIT" "$APT_SERVICE" "$APT_TIMER"
  systemctl daemon-reload
  rm -rf "$PREFIX" "$CONF_DIR"
  if id -u "$AGENT_USER" >/dev/null 2>&1; then userdel "$AGENT_USER" >/dev/null 2>&1 || true; fi
  say "Готово. Не забудьте видалити сервер і на дашборді (Сервери → Видалити)."
  exit 0
fi

# ----------------------------------------------------------------- checks
PY="/usr/bin/python3"
[ -x "$PY" ] || die "Не знайдено python3. Встановіть: sudo apt-get install -y python3"
"$PY" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' || die "Потрібен Python 3.8 або новіший."

if [ -r /etc/os-release ]; then
  . /etc/os-release
  case "${ID:-}" in
    ubuntu|debian) ;;
    *) warn "Агент перевірено на Ubuntu 22.04/24.04. Система ${PRETTY_NAME:-невідома} — може працювати частково." ;;
  esac
fi

if ! "$PY" -c 'import apt' >/dev/null 2>&1; then
  say "Встановлюю python3-apt (потрібен, щоб бачити доступні оновлення)..."
  if ! DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3-apt >/dev/null 2>&1; then
    warn "Не вдалося встановити python3-apt — агент працюватиме, але інформація про оновлення буде менш точною."
  fi
fi

# ----------------------------------------------------------------- config
if [ -f "$CONF" ]; then
  [ -n "$URL" ]   || URL="$(sed -n 's/^URL=//p' "$CONF" | head -n1)"
  [ -n "$TOKEN" ] || TOKEN="$(sed -n 's/^TOKEN=//p' "$CONF" | head -n1)"
fi
[ -n "$URL" ]   || { usage; die "Для першого встановлення потрібен --url (скопіюйте команду з дашборда)."; }
[ -n "$TOKEN" ] || { usage; die "Для першого встановлення потрібен --token (скопіюйте команду з дашборда)."; }
URL="${URL%/}"
case "$URL" in
  https://*) ;;
  *) die "--url має починатися з https://" ;;
esac
[[ "$URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || die "Некоректна адреса дашборда: $URL"
[[ "$TOKEN" =~ ^[A-Za-z0-9_-]{20,200}$ ]] || die "Токен має неправильний формат. Скопіюйте команду з дашборда ще раз."

# ----------------------------------------------------------------- user
if ! id -u "$AGENT_USER" >/dev/null 2>&1; then
  useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "$AGENT_USER"
fi

# ----------------------------------------------------------------- files
say "Встановлюю агента v${AGENT_VERSION}..."
install -d -m 0755 -o root -g root "$PREFIX"
TMP_AGENT="$(mktemp "${PREFIX}/.mon_agent.XXXXXX")"
cat > "$TMP_AGENT" <<'MON_AGENT_PY_EOF'
__AGENT_PY__
MON_AGENT_PY_EOF
chmod 0755 "$TMP_AGENT"
mv -f "$TMP_AGENT" "${PREFIX}/mon_agent.py"

install -d -m 0750 -o root -g "$AGENT_USER" "$CONF_DIR"
TMP_CONF="$(mktemp "${CONF_DIR}/.agent.conf.XXXXXX")"
{
  echo "# Налаштування агента моніторингу. Файл містить секретний токен — не показуйте його нікому."
  echo "URL=${URL}"
  echo "TOKEN=${TOKEN}"
  echo "INTERVAL=30"
  echo "# 1 = надсилати дані через IPv4 (IP сервера на дашборді має збігатися)"
  echo "FORCE_IPV4=1"
} > "$TMP_CONF"
chown root:"$AGENT_USER" "$TMP_CONF"
chmod 0640 "$TMP_CONF"
mv -f "$TMP_CONF" "$CONF"

cat > "$UNIT" <<EOF
[Unit]
Description=TrafficBureau monitoring agent (sends metrics to the dashboard)
Documentation=https://github.com/TrafficBureau/monitoring-agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${AGENT_USER}
Group=${AGENT_USER}
ExecStart=${PY} ${PREFIX}/mon_agent.py
Restart=always
RestartSec=15
# Агент має бути легким навіть під навантаженням
Nice=10
CPUQuota=25%
MemoryMax=300M
IOSchedulingClass=idle
# Ізоляція: агент лише читає, нічого не змінює
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=read-only
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictSUIDSGID=yes
RestrictRealtime=yes
RestrictNamespaces=yes
LockPersonality=yes
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
SystemCallArchitectures=native
CapabilityBoundingSet=
AmbientCapabilities=

[Install]
WantedBy=multi-user.target
EOF

if [ "$WITH_APT_TIMER" -eq 1 ]; then
  cat > "$APT_SERVICE" <<'EOF'
[Unit]
Description=Refresh apt package lists (for monitoring of available updates)

[Service]
Type=oneshot
ExecStart=/usr/bin/apt-get update -qq -o DPkg::Lock::Timeout=300
Nice=15
IOSchedulingClass=idle
EOF
  cat > "$APT_TIMER" <<'EOF'
[Unit]
Description=Refresh apt package lists every 6 hours (monitoring)

[Timer]
OnBootSec=20min
OnUnitActiveSec=6h
RandomizedDelaySec=30min
Persistent=true

[Install]
WantedBy=timers.target
EOF
else
  systemctl disable --now mon-agent-apt-update.timer >/dev/null 2>&1 || true
  rm -f "$APT_SERVICE" "$APT_TIMER"
fi

systemctl daemon-reload
systemctl enable mon-agent.service >/dev/null 2>&1
systemctl restart mon-agent.service
if [ "$WITH_APT_TIMER" -eq 1 ]; then
  systemctl enable --now mon-agent-apt-update.timer >/dev/null 2>&1 || warn "Не вдалося увімкнути таймер apt-get update."
fi

# ----------------------------------------------------------------- verify
sleep 4
if systemctl is-active --quiet mon-agent.service; then
  say "Агент v${AGENT_VERSION} працює і надсилає дані на ${URL}"
  echo "    Протягом хвилини сервер з'явиться на дашборді."
  echo "    Журнал агента:  sudo journalctl -u mon-agent -n 30 --no-pager"
else
  journalctl -u mon-agent.service -n 20 --no-pager || true
  die "Агент не запустився. Подивіться журнал вище або: sudo journalctl -u mon-agent -n 50"
fi
