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

AGENT_VERSION="1.2.0"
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
#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
TrafficBureau monitoring agent.

Only SENDS data to the dashboard (outbound HTTPS). It listens on no port,
accepts no commands and changes nothing on the server.

Collected:
  * every INTERVAL seconds: CPU, load average, RAM, swap, disks, service status
  * inventory (on start, after dpkg/apt changes, every few hours or when the
    dashboard asks): versions of nginx / Apache / PHP / MySQL / MariaDB /
    Node.js / FastPanel, pending apt updates, reboot-required flag.

Config: /etc/mon-agent/agent.conf   (URL=..., TOKEN=...)
"""

import glob
import json
import os
import re
import socket
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request

AGENT_VERSION = "1.2.0"
CONFIG_PATH = os.environ.get("MON_AGENT_CONFIG", "/etc/mon-agent/agent.conf")
USER_AGENT = "TrafficBureau-MonAgent/%s (+https://github.com/TrafficBureau/monitoring-agent)" % AGENT_VERSION

REAL_FS = {"ext2", "ext3", "ext4", "xfs", "btrfs", "zfs", "f2fs", "jfs", "reiserfs"}
SKIP_MOUNT_PREFIXES = ("/snap/", "/var/lib/docker/", "/var/snap/", "/run/", "/proc/", "/sys/", "/dev/")

SERVICE_RE = re.compile(
    r"^(nginx|apache2|httpd|mysql|mysqld|mariadb|percona-server"
    r"|php[\w.\-]*fpm[\w.\-]*|fastpanel[\w.\-]*)\.service$"
)

INVENTORY_PERIOD = 6 * 3600        # full inventory at least this often
INVENTORY_MIN_GAP = 120            # but never more often than this
PORT_CHECK_PERIOD = 120


def log(msg):
    sys.stderr.write("[mon-agent] %s\n" % msg)
    sys.stderr.flush()


# --------------------------------------------------------------------------- config

def load_config(path=CONFIG_PATH):
    cfg = {"URL": "", "TOKEN": "", "INTERVAL": "30", "FORCE_IPV4": "1", "ALLOW_HTTP": "0"}
    with open(path, "r", encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            cfg[k.strip().upper()] = v.strip().strip('"').strip("'")
    cfg["URL"] = cfg["URL"].rstrip("/")
    if not cfg["URL"] or not cfg["TOKEN"]:
        raise SystemExit("URL and TOKEN must be set in %s" % path)
    if not cfg["URL"].startswith("https://") and cfg.get("ALLOW_HTTP") != "1":
        raise SystemExit("URL must start with https://")
    try:
        cfg["INTERVAL"] = max(10, int(cfg["INTERVAL"]))
    except ValueError:
        cfg["INTERVAL"] = 30
    return cfg


def force_ipv4():
    """Cloudflare passes the client's real IP to the dashboard, and the dashboard
    accepts a token only from the server's registered IP. Using IPv4 keeps
    that IP predictable on dual-stack servers."""
    orig = socket.getaddrinfo

    def only_v4(host, port, family=0, type=0, proto=0, flags=0):
        res = orig(host, port, socket.AF_INET, type, proto, flags)
        return res or orig(host, port, family, type, proto, flags)

    socket.getaddrinfo = only_v4


# --------------------------------------------------------------------------- helpers

def run(cmd, timeout=15):
    """Run a command, return (rc, stdout, stderr). Never raises."""
    try:
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           timeout=timeout, env={"LC_ALL": "C", "PATH": "/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/bin"})
        return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")
    except Exception as exc:  # noqa: BLE001
        return 127, "", str(exc)


def read_file(path, default=""):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return default


# --------------------------------------------------------------------------- metrics

class CpuSampler:
    def __init__(self):
        self.prev = self._read()

    @staticmethod
    def _read():
        line = read_file("/proc/stat").splitlines()[0].split()
        vals = [int(x) for x in line[1:]]
        while len(vals) < 8:
            vals.append(0)
        return vals

    def sample(self):
        cur = self._read()
        prev, self.prev = self.prev, cur
        d = [c - p for c, p in zip(cur, prev)]
        # user nice system idle iowait irq softirq steal (guest is already in user)
        total = sum(d[:8])
        if total <= 0:
            return 0.0, 0.0, 0.0
        idle = d[3] + d[4]
        busy = 100.0 * (total - idle) / total
        return round(busy, 1), round(100.0 * d[4] / total, 1), round(100.0 * d[7] / total, 1)


def meminfo():
    out = {}
    for line in read_file("/proc/meminfo").splitlines():
        parts = line.split()
        if len(parts) >= 2:
            try:
                out[parts[0].rstrip(":")] = int(parts[1]) * 1024
            except ValueError:
                pass
    total = out.get("MemTotal", 0)
    avail = out.get("MemAvailable", out.get("MemFree", 0))
    swap_total = out.get("SwapTotal", 0)
    swap_used = swap_total - out.get("SwapFree", 0)
    return {"mem_total": total, "mem_avail": avail, "swap_total": swap_total, "swap_used": max(0, swap_used)}


def disks():
    seen_dev = {}
    for line in read_file("/proc/mounts").splitlines():
        parts = line.split()
        if len(parts) < 3:
            continue
        dev, mnt, fstype = parts[0], parts[1].replace("\\040", " "), parts[2]
        if fstype not in REAL_FS:
            continue
        if any(mnt.startswith(p) for p in SKIP_MOUNT_PREFIXES):
            continue
        if dev in seen_dev and len(seen_dev[dev]) <= len(mnt):
            continue  # bind mount of an already counted device
        seen_dev[dev] = mnt
    result = []
    for dev, mnt in seen_dev.items():
        try:
            st = os.statvfs(mnt)
        except OSError:
            continue
        total = st.f_blocks * st.f_frsize
        if total <= 0:
            continue
        free = st.f_bavail * st.f_frsize           # available to normal users, like df
        used = (st.f_blocks - st.f_bfree) * st.f_frsize
        inode_pct = None
        if st.f_files:
            inode_pct = round(100.0 * (st.f_files - st.f_ffree) / st.f_files, 1)
        result.append({"mount": mnt, "total": total, "free": free, "used": used, "inode_pct": inode_pct})
    result.sort(key=lambda d: d["mount"])
    return result[:20]


def collect_metrics(cpu):
    busy, iowait, steal = cpu.sample()
    la = read_file("/proc/loadavg").split()
    up = read_file("/proc/uptime").split()
    m = {
        "cpu": busy, "iowait": iowait, "steal": steal,
        "load1": float(la[0]) if la else 0.0,
        "load5": float(la[1]) if len(la) > 1 else 0.0,
        "load15": float(la[2]) if len(la) > 2 else 0.0,
        "ncpu": os.cpu_count() or 1,
        "uptime": int(float(up[0])) if up else 0,
        "disks": disks(),
    }
    m.update(meminfo())
    return m


# --------------------------------------------------------------------------- services

def list_tracked_units():
    rc, out, _ = run(["systemctl", "list-unit-files", "--type=service", "--no-legend", "--no-pager"], timeout=20)
    units = []
    if rc != 0:
        return units
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 2:
            continue
        name, state = parts[0], parts[1]
        if "@" in name or not SERVICE_RE.match(name):
            continue
        if state in ("enabled", "enabled-runtime", "static", "generated", "alias"):
            units.append(name)
    # drop aliases that point to the same unit (mysql.service -> mysqld.service etc.)
    return sorted(set(units))


def _hex_to_ip(hexaddr):
    """Address from /proc/net/tcp{,6} (little-endian 32-bit words) -> text."""
    raw = bytes.fromhex(hexaddr)
    if len(raw) == 4:
        return socket.inet_ntop(socket.AF_INET, raw[::-1])
    words = b"".join(raw[i:i + 4][::-1] for i in range(0, 16, 4))
    return socket.inet_ntop(socket.AF_INET6, words)


def listening_sockets():
    """{port: [local addresses]} for TCP sockets in LISTEN state (from /proc, no root needed)."""
    found = {}
    for path in ("/proc/net/tcp", "/proc/net/tcp6"):
        for line in read_file(path).splitlines()[1:]:
            parts = line.split()
            if len(parts) > 3 and parts[3] == "0A":
                try:
                    addr_hex, port_hex = parts[1].rsplit(":", 1)
                    found.setdefault(int(port_hex, 16), []).append(_hex_to_ip(addr_hex))
                except (ValueError, OSError):
                    pass
    return found


def listening_ports():
    return set(listening_sockets())


def unix_listening(paths):
    listening = set()
    for line in read_file("/proc/net/unix").splitlines()[1:]:
        parts = line.split()
        # Flags 00010000 = __SO_ACCEPTCON (listening)
        if len(parts) >= 8 and parts[3] == "00010000" and parts[-1] in paths:
            listening.add(parts[-1])
    return listening


def tcp_accepts(port, host="127.0.0.1", timeout=3):
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def port_accepts(port, addresses):
    """Try the addresses the port actually listens on. FastPanel's nginx, for example,
    listens on the server's public IP only, not on 127.0.0.1."""
    targets = []
    for a in addresses:
        if a in ("0.0.0.0", "::", "::ffff:0.0.0.0"):
            a = "127.0.0.1" if a != "::" else "::1"
        elif a.startswith("::ffff:"):
            a = a[7:]
        if a not in targets:
            targets.append(a)
    targets.sort(key=lambda a: (a not in ("127.0.0.1", "::1"), ":" in a))
    for a in targets[:4]:
        if tcp_accepts(port, a):
            return True
    return False


class ServiceWatcher:
    def __init__(self):
        self.units = []
        self.units_at = 0
        self.port_state = {}
        self.port_at = 0

    def refresh_units(self, force=False):
        if force or time.time() - self.units_at > 600:
            self.units = list_tracked_units()
            self.units_at = time.time()

    def collect(self):
        self.refresh_units()
        result = []
        if self.units:
            args = ["systemctl", "show", "--no-pager", "-p", "Id", "-p", "ActiveState", "-p", "SubState",
                    "-p", "NRestarts", "-p", "UnitFileState", "-p", "Type", "-p", "Result"] + self.units
            rc, out, _ = run(args, timeout=15)
            if rc == 0:
                block = {}
                for line in out.splitlines() + [""]:
                    if not line.strip():
                        if block.get("Id"):
                            try:
                                restarts = int(block.get("NRestarts", "0") or 0)
                            except ValueError:
                                restarts = 0
                            result.append({
                                "unit": block.get("Id"),
                                "active": block.get("ActiveState", ""),
                                "sub": block.get("SubState", ""),
                                "restarts": restarts,
                                "ufs": block.get("UnitFileState", ""),
                                "type": block.get("Type", ""),
                                "result": block.get("Result", ""),
                            })
                        block = {}
                        continue
                    if "=" in line:
                        k, v = line.split("=", 1)
                        block[k] = v
        # de-duplicate aliases (systemctl show returns the real Id)
        uniq = {}
        for s in result:
            uniq[s["unit"]] = s
        result = sorted(uniq.values(), key=lambda s: s["unit"])
        return result, self.port_checks(result)

    def port_checks(self, services):
        now = time.time()
        if now - self.port_at < PORT_CHECK_PERIOD and self.port_state:
            return self.port_state
        self.port_at = now
        active = {s["unit"].split(".")[0] for s in services if s["active"] == "active"}
        checks = {}
        if active & {"nginx", "apache2", "httpd"}:
            socks = listening_sockets()
            web = {}
            for p in (80, 443):
                web[str(p)] = port_accepts(p, socks[p]) if p in socks else None  # None: not used here
            checks["web"] = web
        if active & {"mysql", "mysqld", "mariadb", "percona-server"}:
            socks = ["/run/mysqld/mysqld.sock", "/var/run/mysqld/mysqld.sock", "/var/lib/mysql/mysql.sock"]
            ok = bool(unix_listening(socks)) or 3306 in listening_ports()
            checks["mysql"] = ok
        self.port_state = checks
        return checks


# --------------------------------------------------------------------------- inventory

def upstream_version(v):
    """'1:8.2.27-1+ubuntu22.04.1+deb.sury.org+1' -> '8.2.27'"""
    if not v:
        return v
    v = v.split(":", 1)[-1]
    v = re.split(r"[-+~]", v, 1)[0]
    m = re.match(r"^v?(\d+(?:\.\d+)*)", v)
    return m.group(1) if m else v


def looks_ubuntu(pkg_version):
    pv = (pkg_version or "").lower()
    return "ubuntu" in pv and not any(x in pv for x in ("sury", "nodesource", "fastpanel", "~"))


def dpkg_owner(path):
    rc, out, _ = run(["dpkg-query", "-S", path], timeout=10)
    if rc != 0:
        real = os.path.realpath(path)
        if real != path:
            rc, out, _ = run(["dpkg-query", "-S", real], timeout=10)
    if rc == 0 and out:
        pkg = out.split(":", 1)[0].split(",")[0].strip()
        return pkg or None
    return None


def binary_version(cmd, regex, use_stderr=False, timeout=10):
    rc, out, err = run(cmd, timeout=timeout)
    text = err if use_stderr else out
    if rc != 0 and not text:
        text = out + err
    m = re.search(regex, text)
    return m.group(1) if m else None


def discover_software():
    items = []

    def add(kind, path, version, label=None, source=None):
        if not version:
            return
        items.append({"kind": kind, "path": path, "version": upstream_version(version), "raw_version": version,
                      "label": label, "source": source})

    # nginx
    for path in ("/usr/sbin/nginx", "/usr/local/sbin/nginx", "/usr/local/nginx/sbin/nginx"):
        if os.path.isfile(path) and os.access(path, os.X_OK):
            add("nginx", path, binary_version([path, "-v"], r"nginx/([\w.\-]+)", use_stderr=True))
            break

    # Apache
    for path in ("/usr/sbin/apache2", "/usr/sbin/httpd"):
        if os.path.isfile(path):
            v = binary_version([path, "-v"], r"Apache/([\d.]+)")
            add("apache", path, v)
            break

    # PHP (system, ondrej/sury, FastPanel /opt/phpXX, custom)
    php_paths = []
    for pattern in ("/usr/bin/php[0-9]*", "/opt/php*/bin/php", "/usr/local/bin/php", "/opt/alt/php*/usr/bin/php"):
        php_paths.extend(sorted(glob.glob(pattern)))
    seen = set()
    for path in php_paths:
        real = os.path.realpath(path)
        if real in seen or not os.path.isfile(real) or not os.access(real, os.X_OK):
            continue
        if re.search(r"php[\d.]*-(config|cgi|dbg)$|phpize|php-fpm", os.path.basename(real)):
            continue
        seen.add(real)
        v = binary_version([real, "-n", "-r", "echo PHP_VERSION;"], r"^(\d+\.\d+\.\d+)")
        add("php", path, v)

    # MySQL / MariaDB / Percona
    for path in ("/usr/sbin/mariadbd", "/usr/sbin/mysqld", "/usr/local/mysql/bin/mysqld"):
        if os.path.isfile(path):
            rc, out, err = run([path, "--version"], timeout=10)
            text = out + err
            m = re.search(r"Ver\s+([\w.\-~+:]+)", text)
            if m:
                kind = "mariadb" if "mariadb" in text.lower() else "mysql"
                add(kind, path, m.group(1), label="Percona" if "percona" in text.lower() else None)
            break

    # Node.js (system, NodeSource, nvm, custom)
    node_paths = ["/usr/bin/node", "/usr/bin/nodejs", "/usr/local/bin/node"]
    node_paths += sorted(glob.glob("/root/.nvm/versions/node/*/bin/node"))
    node_paths += sorted(glob.glob("/home/*/.nvm/versions/node/*/bin/node"))
    seen = set()
    for path in node_paths:
        try:
            real = os.path.realpath(path)
        except OSError:
            continue
        if real in seen or not os.path.isfile(real) or not os.access(real, os.X_OK):
            continue
        seen.add(real)
        v = binary_version([real, "-v"], r"v?(\d+\.\d+\.\d+)")
        src = "nvm" if "/.nvm/" in path else None
        add("node", path, v, source=src)

    # FastPanel (package based)
    rc, out, _ = run(["dpkg-query", "-W", "-f", "${Package}\t${Version}\t${db:Status-Abbrev}\n", "fastpanel*"], timeout=10)
    if rc == 0:
        for line in out.splitlines():
            parts = line.split("\t")
            if len(parts) == 3 and parts[2].startswith("ii"):
                items.append({"kind": "fastpanel", "path": None, "version": upstream_version(parts[1]),
                              "raw_version": parts[1], "label": parts[0], "source": None, "pkg": parts[0]})
    return items


def apt_info(items):
    """Fill package/origin/candidate info. Uses python3-apt when available."""
    result = {"backend": None, "upgradable": [], "security_count": 0, "upgradable_count": 0, "error": None}
    for it in items:
        if it.get("source") is None and it.get("path"):
            it["pkg"] = dpkg_owner(it["path"])
            it["source"] = "apt" if it["pkg"] else "manual"
        elif it.get("pkg"):
            it["source"] = "apt"
    try:
        import apt  # type: ignore
        cache = apt.Cache()
        result["backend"] = "python-apt"
        by_name = {}
        for pkg in cache:
            if not pkg.is_installed:
                continue
            if pkg.is_upgradable and pkg.candidate is not None:
                origins = pkg.candidate.origins or []
                sec = any((o.archive or "").endswith("-security") for o in origins)
                result["upgradable"].append({
                    "name": pkg.name,
                    "installed": pkg.installed.version,
                    "candidate": pkg.candidate.version,
                    "security": sec,
                    "origin": origins[0].origin if origins else "",
                    "source": pkg.candidate.source_name,
                })
            by_name[pkg.name] = pkg
        for it in items:
            pkg = by_name.get(it.get("pkg") or "")
            if not pkg:
                continue
            inst = pkg.installed
            origins = [o.origin for o in (inst.origins or []) if o.origin and o.origin != "now"] if inst else []
            it["pkg_version"] = inst.version if inst else None
            it["origin"] = origins[0] if origins else ""
            if origins:
                it["distro"] = all(o.startswith("Ubuntu") for o in origins)
            else:  # apt lists missing/stale: guess from the version string
                it["distro"] = looks_ubuntu(it["pkg_version"])
            it["src_pkg"] = inst.source_name if inst else None
            if pkg.is_upgradable and pkg.candidate is not None:
                it["candidate"] = pkg.candidate.version
                it["candidate_upstream"] = upstream_version(pkg.candidate.version)
                it["security_update"] = any((o.archive or "").endswith("-security") for o in pkg.candidate.origins or [])
    except Exception as exc:  # noqa: BLE001 - fall back to CLI parsing
        result["backend"] = "cli"
        result["error"] = "python3-apt: %s" % exc
        rc, out, _ = run(["apt", "list", "--upgradable"], timeout=60)
        up = {}
        if rc == 0:
            for line in out.splitlines():
                m = re.match(r"^([^/\s]+)/(\S+)\s+(\S+)\s+\S+\s+\[upgradable from:\s+([^\]]+)\]", line)
                if m:
                    name, suites, cand, inst = m.groups()
                    sec = "-security" in suites
                    up[name] = {"name": name, "installed": inst, "candidate": cand, "security": sec,
                                "origin": "", "source": None}
        result["upgradable"] = list(up.values())
        for it in items:
            pkg = it.get("pkg")
            if not pkg:
                continue
            rc, out, _ = run(["dpkg-query", "-W", "-f", "${Version}", pkg], timeout=10)
            it["pkg_version"] = out.strip() if rc == 0 else None
            it["distro"] = looks_ubuntu(it["pkg_version"])
            it["origin"] = "Ubuntu?" if it["distro"] else ""
            if pkg in up:
                it["candidate"] = up[pkg]["candidate"]
                it["candidate_upstream"] = upstream_version(up[pkg]["candidate"])
                it["security_update"] = up[pkg]["security"]
    result["upgradable"].sort(key=lambda u: (not u["security"], u["name"]))
    result["upgradable_count"] = len(result["upgradable"])
    result["security_count"] = sum(1 for u in result["upgradable"] if u["security"])
    result["upgradable"] = result["upgradable"][:400]
    return result


# --------------------------------------------------------------------------- PHP usage

WEB_CONF_DIRS = ("/etc/nginx", "/etc/apache2", "/etc/httpd")
# disabled configs live here (enabled ones are symlinked into *-enabled)
SKIP_WEB_DIRS = ("sites-available", "conf-available", "mods-available", "modules-available")
SKIP_WEB_FILES = ("mime.types", "magic", "koi-", "win-", "fastcgi_params", "scgi_params", "uwsgi_params")


_PHP_CGI = []   # command lines of running php-cgi processes (FastCGI mode), filled by _fpm_masters


def _fpm_masters():
    """Running PHP-FPM masters {pid: config path} and pool workers {master pid: {pool names}}.
    /proc/<pid>/cmdline and stat are readable without root."""
    masters, workers = {}, {}
    del _PHP_CGI[:]
    try:
        pids = [p for p in os.listdir("/proc") if p.isdigit()]
    except OSError:
        return masters, workers
    for pid in pids:
        try:
            with open(f"/proc/{pid}/cmdline", "rb") as fh:
                cmd = fh.read(512).replace(b"\0", b" ").decode("utf-8", "replace").strip()
        except OSError:
            continue
        if cmd.startswith("php-fpm: master process"):
            m = re.search(r"\((.+?)\)", cmd)
            masters[pid] = m.group(1) if m else ""
        elif "php-cgi" in cmd.split(" ", 1)[0]:
            _PHP_CGI.append(cmd.split(" ", 1)[0])
        elif cmd.startswith("php-fpm: pool "):
            pool = cmd[len("php-fpm: pool "):].strip()
            stat = read_file(f"/proc/{pid}/stat")
            try:
                ppid = stat.rsplit(")", 1)[1].split()[1]
            except IndexError:
                continue
            workers.setdefault(ppid, set()).add(pool)
    return masters, workers


def _read_text(path, limit=512 * 1024):
    """(text, ok). ok=False if the file exists but could not be read (permissions)."""
    try:
        if os.path.getsize(path) > limit:
            return "", True
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            return fh.read(), True
    except PermissionError:
        return "", False
    except OSError:
        return "", True


def _fpm_pools(conf_path):
    """Pools defined in a php-fpm.conf and the files it includes.
    Returns (pools {name: listen}, complete) — complete=False if something was unreadable."""
    pools, complete = {}, True
    text, ok = _read_text(conf_path)
    if not ok:
        return pools, False
    files = [(conf_path, text)]
    base = os.path.dirname(conf_path)
    for line in text.splitlines():
        line = line.strip()
        if line.startswith(";") or not line.lower().startswith("include"):
            continue
        pattern = line.split("=", 1)[-1].strip().strip('"').strip("'")
        if not pattern.startswith("/"):
            pattern = os.path.join(os.path.dirname(base) if "${prefix}" in pattern else base,
                                   pattern.replace("${prefix}/", ""))
        d = os.path.dirname(pattern)
        if os.path.isdir(d) and not os.access(d, os.R_OK | os.X_OK):
            complete = False
            continue
        for f in sorted(glob.glob(pattern))[:2000]:
            t, ok = _read_text(f)
            if not ok:
                complete = False
            files.append((f, t))
    for _, t in files:
        section = None
        for line in t.splitlines():
            line = line.strip()
            m = re.match(r"^\[([^\]]+)\]$", line)
            if m:
                section = m.group(1).strip()
                if section.lower() != "global":
                    pools.setdefault(section, "")
                continue
            if section and section.lower() != "global":
                m = re.match(r"^listen\s*=\s*(\S+)", line)
                if m:
                    pools[section] = m.group(1).strip('"').strip("'")
    return pools, complete


def _web_configs():
    """Text of nginx/Apache configs. Returns (list of lowercase texts, any_read, complete)."""
    texts, any_read, complete, total = [], False, True, 0
    for root in WEB_CONF_DIRS:
        if not os.path.isdir(root):
            continue
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [d for d in dirnames if d not in SKIP_WEB_DIRS]
            if not os.access(dirpath, os.R_OK | os.X_OK):
                complete = False
                dirnames[:] = []
                continue
            for fn in filenames:
                if fn.startswith(SKIP_WEB_FILES) or fn.endswith((".bak", ".old", ".orig", "~", ".dpkg-dist")):
                    continue
                t, ok = _read_text(os.path.join(dirpath, fn), 256 * 1024)
                if not ok:
                    complete = False
                    continue
                any_read = True
                total += len(t)
                # drop comments: stock configs mention e.g. "php7.4-fpm.sock" in commented examples
                t = "\n".join(line.split("#", 1)[0] for line in t.splitlines())
                texts.append(t.lower())
                if len(texts) > 5000 or total > 40 * 1024 * 1024:
                    return texts, any_read, False
    return texts, any_read, complete


def php_usage(items):
    """Mark every PHP item with whether websites use it:
       used    — a site pool exists/runs, or nginx/Apache configs point to this version, or mod_php
       unused  — everything relevant was readable and nothing points to this version
       unknown — could not read enough to say (treated as used by the dashboard)
    CLI usage (cron jobs) is not visible this way."""
    php = [it for it in items if it.get("kind") == "php" and it.get("version")]
    if not php:
        return
    masters, workers = _fpm_masters()
    web_texts, web_any, web_complete = _web_configs()
    mod_php = set()
    for f in glob.glob("/etc/apache2/mods-enabled/php*.load"):
        m = re.search(r"php(\d+\.\d+)", os.path.basename(f))
        if m:
            mod_php.add(m.group(1))
    for it in php:
        mm = ".".join(it["version"].split(".")[:2])
        nodot = mm.replace(".", "")
        confs = [f"/etc/php/{mm}/fpm/php-fpm.conf", f"/opt/php{nodot}/etc/php-fpm.conf"]
        path = it.get("path") or ""
        if path.startswith("/opt/") and "/bin/" in path:
            confs.append(path.split("/bin/")[0] + "/etc/php-fpm.conf")
        version_masters = [pid for pid, c in masters.items()
                           if c and (f"/{mm}/" in c or f"php{nodot}" in c or f"php{mm}" in c)]
        confs += [masters[pid] for pid in version_masters]
        pools, pools_complete, found_conf = {}, True, False
        for c in dict.fromkeys(confs):
            if not os.path.exists(c):
                continue
            found_conf = True
            p, ok = _fpm_pools(c)
            pools.update(p)
            pools_complete = pools_complete and ok
        running = set()
        for pid in version_masters:
            running |= workers.get(pid, set())
        site_pools = sorted((set(pools) | running) - {"www"})
        needles = {f"php{mm}", f"php{nodot}", f"php-{mm}", f"/opt/php{nodot}/"}
        needles |= {v.lower() for k, v in pools.items() if k != "www" and v and v.startswith("/")}
        refs = sum(1 for t in web_texts if any(n in t for n in needles))
        cgi = any(f"/opt/php{nodot}/" in c or f"php-cgi{mm}" in c or f"php{mm}" in c for c in _PHP_CGI)
        used = bool(site_pools) or refs > 0 or mm in mod_php or cgi
        if used:
            usage = "used"
        elif web_any and web_complete and pools_complete:
            usage = "unused"
        else:
            usage = "unknown"
        it["usage"] = usage
        it["sites"] = site_pools[:30]
        it["site_count"] = len(site_pools)
        it["web_refs"] = refs
        it["mod_php"] = mm in mod_php
        it["fpm_conf"] = found_conf


def os_release():
    data = {}
    for line in read_file("/etc/os-release").splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            data[k] = v.strip().strip('"')
    return data


def apt_lists_age():
    newest = 0
    for path in glob.glob("/var/lib/apt/lists/*Release"):
        try:
            newest = max(newest, os.path.getmtime(path))
        except OSError:
            pass
    return int(time.time() - newest) if newest else None


def collect_inventory():
    osr = os_release()
    items = discover_software()
    apt_res = apt_info(items)
    try:
        php_usage(items)
    except Exception as exc:  # noqa: BLE001 - never lose the inventory because of this
        log("php usage check failed: %s" % exc)
    reboot_pkgs = [p.strip() for p in read_file("/var/run/reboot-required.pkgs").splitlines() if p.strip()]
    return {
        "collected_at": int(time.time()),
        "os": osr.get("PRETTY_NAME", ""),
        "os_id": osr.get("ID", ""),
        "os_version": osr.get("VERSION_ID", ""),
        "kernel": os.uname().release,
        "hostname": socket.gethostname(),
        "reboot_required": os.path.exists("/var/run/reboot-required"),
        "reboot_pkgs": sorted(set(reboot_pkgs))[:50],
        "apt_lists_age": apt_lists_age(),
        "software": items,
        "updates": apt_res,
    }


def inventory_subprocess():
    """Run the inventory in a child process so apt's memory is freed afterwards."""
    try:
        p = subprocess.run([sys.executable, os.path.abspath(__file__), "--inventory"],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=240)
        if p.returncode == 0:
            return json.loads(p.stdout.decode("utf-8"))
        log("inventory failed: %s" % p.stderr.decode("utf-8", "replace")[-500:])
    except Exception as exc:  # noqa: BLE001
        log("inventory failed: %s" % exc)
    return None


def change_marker():
    """Changes when packages are (un)installed or apt lists are refreshed."""
    marks = []
    for path in ("/var/lib/dpkg/status", "/var/lib/apt/lists", "/var/run/reboot-required"):
        try:
            marks.append(int(os.path.getmtime(path)))
        except OSError:
            marks.append(0)
    return tuple(marks)


# --------------------------------------------------------------------------- transport

def post(cfg, payload, ctx):
    body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    req = urllib.request.Request(
        cfg["URL"] + "/api/v1/ingest", data=body, method="POST",
        headers={"Content-Type": "application/json", "Authorization": "Bearer " + cfg["TOKEN"],
                 "User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=20, context=ctx) as resp:
        data = resp.read(65536)
        try:
            return json.loads(data.decode("utf-8") or "{}")
        except ValueError:
            return {}


def main_loop():
    cfg = load_config()
    if cfg.get("FORCE_IPV4", "1") == "1":
        force_ipv4()
    ctx = ssl.create_default_context()
    cpu = CpuSampler()
    time.sleep(1)
    services = ServiceWatcher()
    services.refresh_units(force=True)

    pending_inventory = None
    inventory_at = 0
    marker = None
    want_inventory = True
    fail_streak = 0
    last_error_log = 0
    log("started v%s, sending to %s every %ss" % (AGENT_VERSION, cfg["URL"], cfg["INTERVAL"]))

    while True:
        started = time.time()
        try:
            cur_marker = change_marker()
            if cur_marker != marker:
                if marker is not None:
                    want_inventory = True
                marker = cur_marker
            if started - inventory_at > INVENTORY_PERIOD:
                want_inventory = True
            if want_inventory and pending_inventory is None and started - inventory_at > INVENTORY_MIN_GAP:
                services.refresh_units(force=True)
                inv = inventory_subprocess()
                inventory_at = time.time()
                want_inventory = False
                if inv is not None:
                    pending_inventory = inv

            metrics = collect_metrics(cpu)
            svc, checks = services.collect()
            payload = {
                "agent_version": AGENT_VERSION,
                "ts": int(time.time()),
                "hostname": socket.gethostname(),
                "metrics": metrics,
                "services": svc,
                "checks": checks,
            }
            if pending_inventory is not None:
                payload["inventory"] = pending_inventory
            resp = post(cfg, payload, ctx)
            pending_inventory = None
            if fail_streak:
                log("connection restored after %d failed attempts" % fail_streak)
            fail_streak = 0
            if resp.get("inventory_request"):
                want_inventory = True
                inventory_at = min(inventory_at, time.time() - INVENTORY_MIN_GAP - 1)
        except urllib.error.HTTPError as exc:
            fail_streak += 1
            if time.time() - last_error_log > 300 or fail_streak == 1:
                hint = {401: "token rejected", 403: "forbidden (IP not allowed or blocked by Cloudflare)",
                        429: "rate limited"}.get(exc.code, "")
                log("dashboard answered HTTP %s %s" % (exc.code, hint))
                last_error_log = time.time()
        except Exception as exc:  # noqa: BLE001
            fail_streak += 1
            if time.time() - last_error_log > 300 or fail_streak == 1:
                log("send failed: %s" % exc)
                last_error_log = time.time()
        # back off a little when the dashboard is unreachable
        delay = cfg["INTERVAL"] if fail_streak < 5 else min(300, cfg["INTERVAL"] * 2)
        # never closer than half an interval to the previous report (a slow inventory must not
        # make the next report come too soon — the dashboard drops reports < 8 s apart)
        time.sleep(max(cfg["INTERVAL"] / 2.0, delay - (time.time() - started)))


def main():
    if len(sys.argv) > 1:
        arg = sys.argv[1]
        if arg == "--inventory":
            print(json.dumps(collect_inventory()))
            return
        if arg == "--version":
            print(AGENT_VERSION)
            return
        if arg == "--test":
            cpu = CpuSampler()
            time.sleep(1)
            sw = ServiceWatcher()
            svc, checks = sw.collect()
            print(json.dumps({"metrics": collect_metrics(cpu), "services": svc, "checks": checks,
                              "inventory": collect_inventory()}, indent=2))
            return
        print("usage: mon_agent.py [--inventory|--version|--test]")
        return
    main_loop()


if __name__ == "__main__":
    main()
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
