# TrafficBureau · агент моніторингу

Маленький агент, який **надсилає** стан сервера на дашборд моніторингу TrafficBureau.

- **Тільки надсилає** дані (вихідний HTTPS). Не відкриває портів, не приймає команд, нічого не змінює на сервері.
- Працює під окремим користувачем `mon-agent` **без root**, з обмеженнями systemd (тільки читання системи, CPU ≤ 25 %, ОЗП ≤ 300 МБ).
- Один файл на Python 3 (стандартна бібліотека + системний `python3-apt`). Перевірено на Ubuntu 22.04 і 24.04.

У цій репі немає жодних секретів: токен сервера передається в команді встановлення й зберігається лише на самому сервері
(`/etc/mon-agent/agent.conf`, доступ тільки root і `mon-agent`).

## Встановлення

Команду з токеном видає дашборд: **Сервери → Додати сервер**. Вона виглядає так:

```bash
curl -fsSL https://raw.githubusercontent.com/TrafficBureau/monitoring-agent/v1.0.0/install.sh \
  | sudo bash -s -- --url https://mon.panel-bureau.tech --token <ТОКЕН>
```

Версія (`v1.0.0`) у посиланні фіксує, який саме код буде встановлено.

## Оновлення

Без параметрів — адреса й токен залишаються з попереднього встановлення:

```bash
curl -fsSL https://raw.githubusercontent.com/TrafficBureau/monitoring-agent/vX.Y.Z/install.sh | sudo bash
```

Дашборд сам показує, на яких серверах агент застарів, і дає цю команду. Агент **ніколи не оновлюється автоматично**.

## Видалення

```bash
curl -fsSL https://raw.githubusercontent.com/TrafficBureau/monitoring-agent/v1.0.0/install.sh | sudo bash -s -- --uninstall
```

## Що збирається

| Як часто | Що |
|---|---|
| кожні 30 с | CPU (%, iowait, steal), load average 1/5/15, кількість ядер, ОЗП і swap, усі реальні розділи диска (зайнято/вільно, inodes), uptime, стан служб nginx / Apache / MySQL / MariaDB / PHP-FPM / FastPanel (systemd), чи слухають веб-порти 80/443 і MySQL |
| при старті, після встановлення/оновлення пакетів, раз на 6 год або на запит дашборда | версії nginx, Apache, PHP (`/usr/bin/phpX.Y`, FastPanel `/opt/phpXX`), MySQL/MariaDB/Percona, Node.js (системний, NodeSource, nvm), пакети FastPanel; звідки встановлено (репозиторій Ubuntu, PPA, FastPanel, вручну); доступні оновлення apt і які з них — безпеки; чи потрібне перезавантаження |

Не збирається: вміст файлів, логи, паролі, бази даних, змінні оточення, список користувачів.

## Файли на сервері

| | |
|---|---|
| `/opt/mon-agent/mon_agent.py` | агент |
| `/etc/mon-agent/agent.conf` | адреса дашборда й токен (0640 root:mon-agent) |
| `/etc/systemd/system/mon-agent.service` | служба |
| `/etc/systemd/system/mon-agent-apt-update.{service,timer}` | раз на 6 год `apt-get update`, щоб бачити свіжі оновлення (вимкнути: `--no-apt-timer`) |

## Діагностика

```bash
sudo systemctl status mon-agent
sudo journalctl -u mon-agent -n 50 --no-pager
sudo -u mon-agent /usr/bin/python3 /opt/mon-agent/mon_agent.py --test | head -60   # що бачить агент
```

| У журналі | Що робити |
|---|---|
| `HTTP 401 token rejected` | токен неправильний або перевипущений — візьміть нову команду на дашборді |
| `HTTP 403 forbidden (IP not allowed ...)` | на дашборді вказано інший IP сервера (дашборд покаже, з якого IP прийшли дані) або Cloudflare блокує запит |
| `send failed: ...` | немає вихідного доступу до дашборда (порт 443, DNS) |

## Для розробників

`install.sh` збирається з `src/mon_agent.py` і `src/install.template.sh` скриптом `build.sh`. Після змін у `src/`:
підняти `AGENT_VERSION` у `src/mon_agent.py` → `bash build.sh` → закомітити → створити GitHub Release з тегом `vX.Y.Z`.
