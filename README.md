# Multi-protocol Remnawave Node

Нода Remnawave с четырьмя протоколами на одном порту `443/tcp` + отдельный `443/udp`:

- **VLESS Reality/Vision** с локальным self-steal (маскируется под свой же сайт);
- **VLESS XHTTP + Reality** (современный транспорт);
- **Hysteria2** (QUIC на `443/udp`);
- **VLESS за CDN** (опционально, прячет TCP-маршрут VLESS за Cloudflare).

Caddy L4 на `443/tcp` раскладывает соединения по SNI, на `80/tcp` отдаёт 301 на HTTPS, Hysteria2 идёт напрямую. Сканер, открывший ваш домен в браузере, видит обычный сайт-фасад, а не заглушку.

> **CDN скрывает только TCP-маршрут VLESS/CDN.** Hysteria2 работает поверх QUIC/UDP: обычный HTTP-CDN не проксирует UDP, поэтому при включённой Hysteria2 IP ноды остаётся виден через DNS и `443/udp`. Если IP должен быть скрыт полностью — отключите Hysteria2 или вынесите её на отдельный адрес/сервер. Port hopping помогает от UDP-блокировок, но IP не скрывает.

> Форма входа на фасадном сайте декоративная — данные никуда не отправляются.

---

## Выберите способ установки

| Способ | Кому подходит | Что делает установщик |
|---|---|---|
| **[Автоустановка](#-автоустановка-рекомендуется)** | Есть домен в Cloudflare и доступ к панели Remnawave | Сам создаёт поддомены, выпускает сертификаты, создаёт Config Profile, ноду, хосты, squad и шаблон подписки через API — без ручных шагов 1–8 |
| **[Ручная установка](#-ручная-установка-пошагово)** | Нет Cloudflare или хотите всё контролировать вручную | Вы создаёте DNS и записи в панели по инструкции, установщик ставит только ноду |

Оба способа ставят одну и ту же схему — разница только в том, сколько шагов вы делаете руками.

> **Совместимость:** Panel `3.x`, Node `3.x`. По умолчанию закреплён `remnawave/node:3.4.4@sha256:19ca38195f699f59c0e5978489a18173234aca4b1bd29bab495b16e9d6423f70` (на 2026-11-03); исторически проверялось на Panel 3.0–3.2 / Node 3.0.0–3.1.1. Для другой версии задайте `NODE_IMAGE` (тег или `@sha256:`) и проверьте её. `smux`/`brutal` не нужны.
>
> **Матрица (обновляйте при смене `NODE_IMAGE`):** Panel 3.x ↔ Node 3.4.4 ↔ Xray-core, поставляемый образом. Отдельно установщик не пинит версию Xray: она приходит внутри `remnawave/node`. Проверено на Xray `v26.7.28`; актуальный upstream на 2026-10-31 — `v26.10.31`. Перед обновлением образа прогоните smoke-тест: Config Profile → нода → хосты → подписка. При `CUSTOM_CORE_URL` версия Xray определяется сторонним бинарником — совместимость с профилем проверяйте отдельно.

---

## ⚡ Автоустановка (рекомендуется)

### Что это и зачем

Обычная установка требует 8 ручных шагов в панели. Автоустановка убирает самые скучные:

- **Авто-домены:** вместо ручного создания `usa1.example.com`/`usa3.example.com` установщик сам заводит в Cloudflare две случайные записи вида `quiet-otter.example.com` / `brisk-lantern.example.com` (DNS only, без прокси). **Куда:** Cloudflare → DNS вашей зоны. **Зачем:** имена не пересекаются, не нужно лезть в DNS, сертификаты сразу совпадают с записями.
- **Авто-панель:** если дадите URL панели и API-токен, установщик через Remnawave API создаст всё нужное: Config Profile (`POST /api/config-profiles`), ноду (`POST /api/nodes` с `activeConfigProfileUuid` и всеми inbound'ами), хосты (`POST /api/hosts` по одному на каждый inbound — Vision, XHTTP, Hysteria2 + CDN), включит inbound'ы в Internal Squad и загрузит шаблон подписки (`POST /api/subscription-templates`). **Куда:** Remnawave → Config Profiles / Nodes / Hosts / Squads / Templates. **Зачем:** не делать 8 ручных шагов, нода сразу `Online` с готовыми хостами. Повторный запуск идемпотентен (находит по имени/remark и делает `PATCH` вместо дубля).
- **Авто-шаблоны:** выбор темы фасада и шаблона подписки (`standard` — весь трафик через VPN, `split` — только RU/частные через VPN) прямо в мастере. **Куда:** `$NODE_DIR/Multiselect.json` и `$NODE_DIR/Xray_template.json` + загрузка в панель. **Зачем:** не искать файлы в репозитории — шаблон сразу в Templates.

### Что нужно заранее

1. **Домен в Cloudflare** (например `example.com`), NS зоны — на Cloudflare.
2. **Cloudflare API Token** с правами `Zone:Read` + `Zone:DNS:Edit` на вашу зону. Создаётся: Cloudflare → My Profile → API Tokens → Create Token (привяжите к конкретной зоне, не глобальный ключ). **Куда:** понадобится установщику для A-записей, DNS-01 сертификата CDN и (в `ACME_METHOD=auto`) DNS-01 для self-steal/Hysteria2 без остановки Caddy. **Зачем:** без токена нельзя автоматически завести DNS; сертификаты тогда выпускаются через HTTP-01 с кратким простоем `443/tcp`.
3. **Remnawave Panel 3.x** и её **API токен**: Panel → Settings → API Tokens → Create. Проще всего выдать **полный доступ `*`**, либо права на **чтение и запись**: `config-profiles:*`, `nodes:*`, `hosts:*`, `internal-squads:*`, **`subscription-template:*`**, `keygen:*`. Обратите внимание: без `subscription-template:*` не создастся `XRAY_JSON` шаблон балансировки скрытых хостов, а только `:write` недостаточно — проверка соединения и поиск существующих объектов читают эти разделы (`GET`), иначе панель ответит `403`. **Куда:** панель. **Зачем:** чтобы установщик полностью создал профиль, ноду, шаблон XRAY и хосты без ручных действий. Можно пропустить — тогда сделаете руками по [ручной инструкции](#-ручная-установка-пошагово).
4. **Сервер ноды:** Debian 11/12 или Ubuntu 20.04+, `amd64`/`arm64`, root, 1 ГБ RAM, 3 ГБ диска, публичный IPv4.

### Запуск

```bash
apt-get update && apt-get install -y curl
curl -fsSL https://raw.githubusercontent.com/bami7up/multi-protocol/main/remnanode-setup.sh -o remnanode-setup.sh
less remnanode-setup.sh   # просмотрите, если хотите
bash remnanode-setup.sh
```

Короткий вариант:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/bami7up/multi-protocol/main/remnanode-setup.sh)
```

### Что спросит мастер

Первым делом мастер спросит **режим установки** (пропускается флагами `--quick`/`--advanced` или env `QUICK_SETUP=y/n`; выбор сохраняется в `/root/remnanode.env`):

- **Быстрая автоустановка (рекомендуется)** — всего **9 вводов**, остальное установщик выбирает сам — меньше действий, меньше ошибок:
  1. `Базовый домен` — просто домен без `https://`, `www` и слэшей (например `example.com`); вставленный «как из браузера» вид (`https://Example.COM/`) установщик сам приведёт к чистому.
  2. `Cloudflare API Token` (скрытый ввод) — после этого поддомены VLESS/Hysteria2 создадутся сами со случайными именами, а для CDN создастся уникальный поддомен `cdn-<hex>.<ваш домен>` с проксируемой записью (несколько нод на одном домене не перезаписывают друг друга и работают на бесплатном Cloudflare Universal SSL `*.example.com`).
  3. `Домен панели` — **полным URL с `https://`**: правильно `https://panel.example.com` и `https://panel.example.com/` — хвостовой слэш срезается автоматически. Можно ввести просто `panel.example.com` — `https://` добавится сам. Неправильно — с путём: `panel.example.com/login`.
  4. `API токен панели` (скрытый ввод) — соединение сразу проверяется (включая доступ к `subscription-templates`). Длина токена (например, 228 символов у JWT) роли не играет; важен только выданный набор прав.
  5. `IP сервера панели` для firewall — обычно уже подставлен автоматически (определяется по домену панели), остаётся нажать Enter. Если панель за Cloudflare-прокси, мастер предупредит: нужен реальный IP сервера, а не IP Cloudflare.
  6. `Шаблон подписки XRAY` — выбор одной клавишей: `1` (`standard`, по умолчанию по Enter — весь трафик через VPN) или `2` (`split` — раздельное туннелирование).
  7. `Транспорт VLESS за CDN` — `ws`, `xhttp`, `grpc`, `both` (ws+xhttp) или `all` (все три); по умолчанию — сохранённый или `ws`.
  8. `XHTTP target для REALITY` — `external` (`www.gstatic.com:443`, проверенный вариант) или `local` (локальный self-steal `127.0.0.1:9443`, экспериментальный режим).
  9. `Поднять WARP (Cloudflare) для AI-сервисов?` — `y` (по умолчанию). Отдельный WireGuard-туннель только для AI-сервисов: остальной трафик идёт напрямую. `n` — не ставить (см. [WARP: исходящий туннель Cloudflare](#warp-исходящий-туннель-cloudflare)).

  Автоматически и без вопросов: XHTTP включён (SNI `www.gstatic.com`), пути транспортов XHTTP/CDN — случайные, CDN включён (`cdn-<hex>.<домен>`, запись создаёт сам установщик), тема фасада на свежей установке — случайная из пяти, **уникальный тег балансировки ноды (`NODE_TAG`)** (например `QUIET_OTTER_631F` / `AMBER_FALCON_C34B` вместо общего `USA`; суффикс — короткий хэш адреса ноды, поэтому несколько нод в одной панели не смешивают скрытые хосты), **порт ноды — случайный** из диапазона 11000–59999 (показывается в сводке и сохраняется; повторный запуск порт, CDN-домен, тег, пути и тему не меняет). На шаге 9 установщик сначала создаёт в панели Config Profile (с автоматически сгенерированными X25519 ключами REALITY), саму ноду, персональный шаблон подписки ноды (`XRAY standard <node>` / `XRAY split <node>`), скрытые рабочие и видимый виртуальный хосты и Internal Squad, затем получает `SECRET_KEY` через `GET /keygen`, запускает `remnawave/node:3.4.4` (переопределяется `NODE_IMAGE`) и сразу синхронизирует Xray.
- **Расширенная настройка** — прежние 4 блока с полным ручным контролем (ниже). Нужна, если нет Cloudflare, поддомены создаёте вручную или хотите свои пути/транспорт CDN/ручной CDN-домен.

**Расширенный режим — 4 блока:**

Мастер специально разбит на блоки простым языком — отвечаете `y`/`n` или выбираете номер:

**Блок 1/4 — Домены и DNS:**
- `Базовый домен` — например `example.com` (ваш домен в Cloudflare).
- `Создавать поддомены автоматически через Cloudflare?` — `y` (рекомендуется) или `n` (ручной режим). **Зачем:** в авто-режиме не нужно создавать `usa1`/`usa3` руками.
- При `y` — `Cloudflare API Token` (ввод скрыт). При `n` — `Префикс поддомена` (например `usa`) → получите `usa1.example.com` / `usa3.example.com`.
- `Домен self-steal для Vision/Reality` — обычно совпадает с VLESS-доменом (маскирует REALITY под свой сайт).

**Блок 2/4 — Шаблоны:**
- `Выберите тему маскировочного сайта` — меню 1–6: `vaultdrop` (файлообменник, по умолчанию), `mail` (почта), `cloud` (облако), `admin` (консоль), `docs` (документация), `none` (не устанавливать шаблон — свой сайт; положите `index.html` в `/var/www/remnanode-self-steal`, иначе self-steal домен будет отдавать 404). **Куда:** ставится в `/var/www/remnanode-self-steal/index.html`. **Зачем:** сканер видит правдоподобный сайт.
- `Выберите шаблон подписки` — `standard` (весь трафик через VPN, для обхода блокировок) или `split` (только RU/частные через VPN, экономия трафика). **Куда:** `$NODE_DIR/Xray_template.json`. **Зачем:** определяет, что уйдёт в VPN у клиента.

**Блок 3/4 — Протоколы:**
- `Включить XHTTP?` — `y` (рекомендуется, современный транспорт) → спросит маскировочный `SNI` (`www.gstatic.com`), `путь` (`/api/v3/sync/r1`) и `target REALITY`: `external` (`www.gstatic.com:443`) или `local` (`127.0.0.1:9443`, локальный self-steal; экспериментально).
- `Добавить VLESS за CDN?` — `y`/`n`. При `y` — `CDN_HOST` (например `cdn.example.com` под оранжевым облаком), `транспорт` (`ws`/`xhttp`/`grpc`/`both`/`all`) и пути. **Куда:** отдельный SNI-маршрут Caddy `127.0.0.1:9444` → `10446–10448`. **Зачем:** прячет TCP-маршрут VLESS/CDN; Hysteria2 остаётся прямой.
- `Поднять исходящий туннель WARP?` — `y`/`n` (по умолчанию `y`), затем `Что заворачивать в WARP`: `ai` (только AI/заблокированные сервисы, рекомендуется) или `all` (весь исходящий трафик ноды). **Куда:** `wg-quick@warp`, `/etc/wireguard/warp.conf`, `remnawave-warp` CLI. **Зачем:** OpenAI/Anthropic/Gemini не пускают IP хостингов — туннель подменяет адрес выхода только для них.

**Блок 4/4 — Панель Remnawave:**
- `IP панели` и `Порт ноды` (обычно `2222`) — нужны для UFW (открыть `NODE_PORT` только с IP панели). **Куда:** firewall ноды.
- `Настроить панель автоматически через Remnawave API?` — `y`/`n`. При `y` — `URL панели` (`https://panel.example.com`, слэш в конце допустим) и `API токен` (скрытый ввод). Нужны права на **чтение и запись**: `config-profiles`, `nodes`, `hosts`, `internal-squads`, **`subscription-template`**, `keygen` (проще всего полный доступ `*` или `config-profiles:*`, `nodes:*`, `hosts:*`, `internal-squads:*`, `subscription-template:*`, `keygen:*`). Мастер проверит соединение (включая `subscription-templates`) и на шаге 9 полностью настроит панель: создаст/обновит Config Profile, ноду, шаблон подписки XRAY, скрытые рабочие и видимый хосты и Internal Squad, получит `SECRET_KEY` и запустит ноду.

После блоков мастер покажет сводку (`SERVER_IP`, `VLESS`, `HYSTERIA2`, `SELF_STEAL`, `Фасад`, `XHTTP`, `CDN`, `DNS`, `Авто-панель`) и спросит `Всё верно, продолжаем?`.

Дальше идут автоматические шаги 2–10 (DNS-проверка, Docker, Caddy, сертификаты, firewall, нода, проверки) — без вопросов.

### Что получите

- A-записи в Cloudflare (DNS only, кроме CDN — proxied).
- Сертификаты в `/etc/remna-certs/<домен>/` (автопродление через `acme.sh` cron).
- **ACME-метод:** `ACME_METHOD=auto` (по умолчанию) использует DNS-01, если задан Cloudflare-токен: продление не останавливает Caddy и не рвёт `443/tcp`. Без токена — HTTP-01: на время challenge Caddy кратко останавливается, активные соединения могут прерваться. CDN-сертификат всегда выпускается через DNS-01 (HTTP-01 за прокси невозможен). Принудительно: `--acme-method dns|http|auto`.
- **Логи Xray:** stdout ограничен Docker `max-size=50m/max-file=5`; если образ пишет файлы в `/var/log/xray`, каталог смонтирован на хост (`XRAY_LOG_DIR`, по умолчанию `/var/log/remnanode/xray`) и ротируется `/etc/logrotate.d/remnanode-xray` (`50M × 5`, compress).
- **Чистка за собой:** после сборки Caddy удаляются Go-тулчейн, кэши сборки и модулей Go, `xcaddy`, `build-essential` (если его поставил установщик), а в конце — архивы `.deb` и индексы apt и неиспользуемые (dangling) образы Docker. Работающие сервисы не затрагиваются, а `build-essential` удаляется только если установщик поставил его сам. Если Caddy понадобится пересобрать, инструменты установщик скачает заново; чтобы оставить их, запустите с `--keep-build-tools` или `KEEP_BUILD_TOOLS=y`.
- `Caddyfile` с L4-маршрутами и локальными сайтами `127.0.0.1:9443` (self-steal) и `127.0.0.1:9444` (CDN).
- `docker-compose.yml` в `/opt/remnanode` и ноду `remnanode` (host network).
- `Multiselect.json` и `Xray_template.json` в `/opt/remnanode`.
- **В панели (при авто-режиме):** Config Profile (`multi-<нода>-<домен>` с X25519 ключами REALITY), нода (`node-<хост>` → `SERVER_IP:<порт ноды>`; в быстром режиме порт случайный и показывается в сводке мастера, в расширенном по умолчанию `2222`), скрытые рабочие хосты по каждому inbound (`Hide ON`, `Tag = NODE_TAG`, `Port 443`) + видимый виртуальный хост подписки с привязанным `XRAY_JSON` шаблоном, Internal Squad с включёнными inbound'ами. Нода сразу `Online` — без ручных шагов 1–8. Повторный запуск обновляет существующие объекты и сохраняет ключи REALITY, не дублируя профили и хосты.

Ручной режим: проверьте `Online` в **Nodes → Management** и продолжите с [шага 5 ручной инструкции](#шаг-5-создайте-рабочие-хосты) (хосты, virtual host, squad, клиент). В авто-режиме эти шаги уже выполнены — проверьте хосты и выдайте подписку пользователю.

### Кастомный Xray-core (UwURay)

По умолчанию нода использует Xray из образа `remnawave/node`. Можно подменить его через `CUSTOM_CORE_URL` (это штатная переменная Remnawave Node):

```bash
# предустановленный UwURay под архитектуру сервера
bash remnanode-setup.sh --custom-core-url uwuray

# свой бинарник
CUSTOM_CORE_URL=https://example.com/Xray-linux-64 bash remnanode-setup.sh --non-interactive --yes
```

Мастер (расширенный режим) спрашивает `Xray-core для ноды`: `official`, `uwuray` или `custom URL`. В `.env` ноды и `docker-compose.yml` попадает `CUSTOM_CORE_URL`; при старте Remnawave Node скачивает бинарник сам.

`uwuray` — форк [MakostaDev/UwURay](https://github.com/MakostaDev/UwURay): расширенный BitTorrent/HTTP sniffing, правила из `MetaCubeX/meta-rules-dat`, опция `requireMlkem768`. URL по умолчанию — `releases/latest/download/Xray-linux-64` (amd64) или `Xray-linux-arm64-v8a` (arm64).

> **Риск:** это сторонний mutable-бинарник, который скачивается при каждом старте контейнера. Для продакшена закрепите конкретный release URL и проверьте его самостоятельно; установщик не может проверить SHA256 для произвольного URL. Если кастомный core несовместим с профилем, нода не поднимется — верните `CUSTOM_CORE_URL=` (пусто) и перезапустите контейнер.

### Неинтерактивный вариант (CI)

Все ответы можно задать env:

```bash
BASE_DOMAIN=example.com \
CLOUDFLARE_API_TOKEN=xxxx \
CLOUDFLARE_ZONE=example.com \
SELF_STEAL_TEMPLATE=mail \
XRAY_TEMPLATE_CHOICE=split \
ENABLE_XHTTP=y XHTTP_SNI=www.gstatic.com XHTTP_PATH=/api/v3/sync/r1 \
ENABLE_CDN=y CDN_HOST=cdn.example.com CDN_TRANSPORT=ws \
REMNAWAVE_PANEL_URL=https://panel.example.com REMNAWAVE_API_TOKEN=xxxx REMNAWAVE_AUTO_SETUP=y \
PANEL_IP=203.0.113.10 NODE_API_PORT=2222 SECRET_KEY='eyJ...' \
bash remnanode-setup.sh --non-interactive --yes --cloudflare
```

Тот же быстрый режим без вопросов (`--quick`): нужны только домен, токены и панель — поддомены, CDN-домен, пути, порт ноды, сама нода в панели и её `SECRET_KEY` создаются/получаются автоматически (`PANEL_IP` можно не задавать, если домен панели резолвится в её реальный IP):

```bash
BASE_DOMAIN=example.com \
CLOUDFLARE_API_TOKEN=xxxx \
REMNAWAVE_PANEL_URL=https://panel.example.com REMNAWAVE_API_TOKEN=xxxx \
bash remnanode-setup.sh --quick --non-interactive --yes
```

Образ по умолчанию закреплён тегом и дайджестом (`remnawave/node:3.4.4@sha256:...`): тег в реестре можно перезаписать, дайджест — нет. Свой образ: `NODE_IMAGE=repo/node:tag@sha256:...`; если указать только тег, установщик предупредит о плавающей ссылке. Для `CUSTOM_CORE_URL` ссылка `releases/latest` тоже плавающая — для продакшена закрепляйте конкретный release URL.

> **Безопасность токенов:** `CLOUDFLARE_API_TOKEN` и `REMNAWAVE_API_TOKEN` сохраняются в `/root/remnanode.env` (0600) для идемпотентного повторного запуска — ограничьте доступ к файлу и ротируйте токены при утечке. В логе `/var/log/remnanode-setup-*.log` токены не пишутся (ввод скрыт). Флаг `--api-token` удалён: токен в argv виден в `ps` и истории; используйте переменную окружения.

---

## 🔧 Ручная установка (пошагово)

Если нет Cloudflare или не хотите давать токены — делайте всё руками. Каждый шаг имеет **Куда** (где настраивать) и **Зачем** (что это даёт).

### Шаг 0. Требования и подготовка

**Куда:** ваш компьютер / панель управления доменом.
**Зачем:** без выполненных требований установщик упрётся в DNS или firewall.

- **Сервер ноды:** Debian 11/12 / Ubuntu 20.04+, `amd64`/`arm64`, root, 1 ГБ RAM, 3 ГБ диска.
- **Панель:** Remnawave 3.x, публичный IPv4 ноды + IP панели.
- **Домены:** минимум две A-записи на IP ноды, без AAAA (Hysteria2 — только IPv4):

| A-запись | Назначение | Куда создать |
|---|---|---|
| `usa1.example.com` | Reality/Vision self-steal | DNS-провайдер → A на IP ноды |
| `usa3.example.com` | Hysteria2 TLS | туда же |

> [!IMPORTANT]
> Протокольные записи — всегда **DNS only** (серое облако, если DNS в Cloudflare). Оранжевое облако ломает REALITY и Hysteria2 (только UDP). Исключение — CDN-домен (см. [VLESS за CDN](#vless-за-cdn-cloudflare)).

- **Порты:** `80/tcp`, `443/tcp`, `443/udp` открыты из интернета; `2222/tcp` (Node Port) — только с IP панели.
- **Токен Cloudflare** (опционально): для [авто-DNS](#cloudflare-создание-поддоменов-автоматически) (`usa1`/`usa3`), CDN (DNS-01 сертификат) и DNS-01 для self-steal/Hysteria2 без простоя. Права `Zone:Read` + `Zone:DNS:Edit` на зону.
- **Выбор конфигурации:** XHTTP (`ENABLE_XHTTP=y`), CDN (`ENABLE_CDN=n`), тема фасада (`vaultdrop`), шаблон (`Xray_template.json`).

Логические env `ENABLE_XHTTP`/`ENABLE_CDN`/`REMNAWAVE_AUTO_SETUP` понимают `y/yes/1/true/on` и `n/no/0/false/off`.

### Шаг 1. Создайте серверный Config Profile

**Куда:** Remnawave → **Config Profiles → Create Config Profile**.
**Зачем:** панель отдаёт этот JSON ноде как конфиг Xray — без него нода не знает, какие inbound'ы слушать.

Установщик сохраняет готовый профиль в `$NODE_DIR/Multiselect.json` (уже с вашими хостами, SNI, путём XHTTP и путями сертификатов). Если делаете до установки — возьмите `Multiselect.json` из репозитория и замените плейсхолдеры:

| Плейсхолдер | Пример |
|---|---|
| `<prefix>1.<domain>` | `usa1.example.com` |
| `<prefix>3.<domain>` | `usa3.example.com` |

В авто-режиме Cloudflare хосты уже сгенерированы (`quiet-otter.example.com`) — они подставлены и печатаются в конце установки.

Проверьте inbound'ы:

| Tag | Listen | Port | Критичное |
|---|---|---:|---|
| `REALITY_VISION` | `127.0.0.1` | `10443` | `target: 127.0.0.1:9443`, `minClientVer: "0.0.0"`, self-steal в `serverNames` |
| `REALITY_XHTTP` | `127.0.0.1` | `10444` | SNI и `target` из мастера: внешний `www.gstatic.com:443` или локальный `127.0.0.1:9443`, `minClientVer` |
| `HYSTERIA2` | `0.0.0.0` | `443/udp` | сертификат Hysteria2 |

С CDN (`ENABLE_CDN=y`) добавится `VLESS_CDN_WS`/`XHTTP`/`GRPC` на `10446–10448` без TLS (`security: none`), пути совпадают с Caddy.

`privateKey` и `shortIds` установщик генерирует сам (X25519); `clients` добавляет панель. Если профиль создаётся вручную до установки, пустые ключи нужно заменить (или дождаться установщика).

### Шаг 2. Создайте ноду

**Куда:** **Nodes → Management → +**.
**Зачем:** связывает панель и сервер ноды; панель даёт `SECRET_KEY` для аутентификации ноды.

1. IP ноды, Node Port (например `2222`).
2. Скопируйте `SECRET_KEY`.
3. Выберите Config Profile из шага 1.
4. Включите все inbound'ы профиля и сохраните (2 без XHTTP, 3 с XHTTP, + CDN при `ENABLE_CDN=y`).

Compose от панели запускать не нужно — установщик создаст свой.

### Шаг 3. Запустите установщик на ноде

**Куда:** SSH на сервер ноды от `root`.
**Зачем:** ставит Docker, Caddy L4, сертификаты, UFW, ноду — всё, что нужно для приёма трафика.

Рекомендуется просмотреть скрипт:

```bash
apt-get update && apt-get install -y curl
curl -fsSL https://raw.githubusercontent.com/bami7up/multi-protocol/main/remnanode-setup.sh -o remnanode-setup.sh
less remnanode-setup.sh
bash remnanode-setup.sh
```

Коротко:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/bami7up/multi-protocol/main/remnanode-setup.sh)
```

В начале мастера выберите **расширенный режим** (или запустите с `--advanced`) — он задаст 4 блока вопросов (см. автоустановку выше); быстрый режим рассчитан на Cloudflare и авто-панель. Ответы сохранятся в `/root/remnanode.env` (0600) и подхватятся в `.bashrc`.

Неинтерактивно — см. [Неинтерактивный запуск](#неинтерактивный-запуск).

### Шаг 4. Проверьте статус ноды

**Куда:** **Nodes → Management** в панели.
**Зачем:** если нода не `Online`, проблема в `SECRET_KEY`/порту/UFW, а не в хостах/шаблонах.

### Шаг 5. Создайте рабочие хосты

**Куда:** **Hosts** → +.
**Зачем:** хост = адрес, который видит клиент; он наследует порт/протокол inbound'а, но его `Address`/`Port` можно переопределить на публичные.

Создайте по хосту на каждый inbound, тег `NODE_TAG` (для одной ноды можно `USA`; для нескольких — уникальный на каждую), **Hide host ON**:

| Inbound | Address | Port (публичный) | Tag | Hide |
|---|---|---:|---|---|
| `REALITY_VISION` | `usa1.example.com` | `443` | `NODE_TAG` | ON |
| `REALITY_XHTTP` | `usa1.example.com` | `443` | `NODE_TAG` | ON |
| `HYSTERIA2` | `usa3.example.com` | `443` | `NODE_TAG` | ON |

- Порт `443` вручную — `10443–10444` локальные.
- В Cloudflare-режиме Address — сгенерированные хосты.
- XHTTP-хост — тот же `path` и SNI, что в профиле.
- Без XHTTP (`ENABLE_XHTTP=n`) — только 2 хоста.
- С CDN — по хосту на каждый `VLESS_CDN_*`: Address=`CDN_HOST` (`cdn.example.com`), Port=`443`, SNI=`cdn.example.com`, Security layer `TLS`, Tag `NODE_TAG`, Hide ON (подробнее [VLESS за CDN](#vless-за-cdn-cloudflare)).

### Шаг 6. Создайте XRAY_JSON-шаблон

**Куда:** **Templates → XRAY_JSON**.
**Зачем:** из шаблона панель собирает подписку для клиента (балансер, routing, DNS).

Вставьте `Xray_template.json` (или `Xray_template_split.json` для [split-routing](#опциональный-split-routing)). Если тег не `USA` (например, авто-тег `USA1_631F` или свой `NODE_TAG`), замените в `routing.balancers[].tag` и `remnawave.injectHosts[].selector.pattern`. `tagPrefix: "proxy"` и `selector: ["proxy"]` должны совпадать.

### Шаг 7. Создайте виртуальный хост

**Куда:** **Hosts** → + (видимый).
**Зачем:** это оболочка для XRAY_JSON-шаблона — без него шаблон не попадёт в подписку.

| Поле | Значение | Зачем |
|---|---|---|
| Inbound | любой inbound профиля | хост должен быть привязан к inbound'у |
| Address | `usa1.example.com` | валидный адрес, виден в подписке |
| Port | `443` | публичный порт |
| Tag | пусто | не участвует в балансировке |
| Видимость | ON | чтобы подписка его видела |
| Hide host | OFF | видимый |
| XRAY_JSON template | шаблон из шага 6 | подключает логику клиента |

Итого: 3 скрытых + 1 видимый (плюс CDN-хосты при `ENABLE_CDN=y`).

### Шаг 8. Добавьте inbound'ы в Internal Squad

**Куда:** **Internal Squads**.
**Зачем:** squad — выключатель: даже если inbound есть в профиле, без включения в squad пользователи не получат его хосты.

Включите все inbound'ы, к которым привязаны хосты из шагов 5 и 7 (включая CDN при `ENABLE_CDN=y`).

### Шаг 9. Подключите клиент

**Куда:** клиент (v2rayNG, Hiddify, Streisand, Mihomo).
**Зачем:** проверить, что всё работает end-to-end.

1. Возьмите подписку пользователя в панели и импортируйте.
2. Появятся скрытые хосты — выбирайте любой (Reality напрямую, CDN через CDN). Балансер `NODE_TAG` (в шаблоне по умолчанию `USA`) раскидывает по `proxy`, `proxy-2`...

Если хостов нет/один — проверьте Hide host, тег, Internal Squad (шаги 5,7,8).

### Проверка после установки

**Куда:** SSH ноды.
**Зачем:** убедиться, что все слушатели и сертификаты на месте.

```bash
docker ps --filter name=remnanode
docker logs remnanode --tail 120
# если образ пишет файлы: они на хосте в $XRAY_LOG_DIR (по умолчанию /var/log/remnanode/xray)
ls -lh "${XRAY_LOG_DIR:-/var/log/remnanode/xray}" 2>/dev/null || true
systemctl status caddy --no-pager
ss -lntup | grep -E ':80|:443|:9443|:9444|:10443|:10444|:10446|:10447|:10448'
ufw status numbered
```

Редирект и HSTS:

```bash
curl -sI "http://usa1.example.com/probe/path?x=1" | head -3
curl -s -D - -o /dev/null "https://usa1.example.com/" | grep -i strict-transport-security
```

Должно: `301` → `Location: https://usa1.example.com/probe/path?x=1`, HSTS `max-age=31536000`.

Self-steal:

```bash
echo | openssl s_client -connect 127.0.0.1:9443 -servername usa1.example.com -verify_return_error -brief
```

В браузере `https://usa1.example.com/` — фасад с валидным сертификатом.

CDN (при `ENABLE_CDN=y`):

```bash
echo | openssl s_client -connect 127.0.0.1:9444 -servername cdn.example.com -brief
curl -sI "https://cdn.example.com/" | head -3
curl -s -o /dev/null -w '%{http_code}\n' "https://cdn.example.com/api/v1/stream"
```

Итог: `Online`, `443/tcp` — Caddy, `443/udp` — Hysteria2, `10443–10448` на `127.0.0.1`, в XRAY_JSON `proxy`, `proxy-2`, `proxy-3` (+ CDN).

### Изменение настроек после установки

Не нужно переустанавливать ноду, чтобы поменять фасад, XHTTP/CDN или `minClientVer`:

```bash
bash remnanode-setup.sh --reconfigure
```

Мастер читает `/root/remnanode.env`, показывает текущую конфигурацию и даёт интерактивное меню:

1. тема self-steal (включая `none` и свой URL);
2. XHTTP / CDN: SNI, путь, `target` (`external`/`local`), CDN-домен, транспорт и пути;
3. `REALITY_MIN_CLIENT_VER`;
4. `ACME_METHOD` для новых сертификатов.

По пункту `0` изменения сохраняются в env-файл, пересобираются `Multiselect.json`, `Xray_template.json` и Caddyfile, Caddy перезапускается с валидацией. При включённой авто-панели профиль/нода/хосты обновляются через API. Домены, `NODE_TAG`, `NODE_IMAGE` и `CUSTOM_CORE_URL` в этом режиме не меняются — для них нужен обычный запуск установщика.

> Выключенные XHTTP/CDN-хосты автоматически из панели не удаляются: если функция больше не нужна, удалите её хосты вручную. Смена `ACME_METHOD` влияет на новые выпуски; уже выпущенные сертификаты продлеваются прежним способом до перевыпуска.

### Периодический selfcheck

`selfcheck.sh` в репозитории проверяет то, что установщик проверяет только при установке: срок сертификатов, локальный TLS self-steal, CDN-ответы `525/526/530`, слушатели, контейнер `remnanode` (статус, число перезапусков через `docker inspect`: `>=3` — предупреждение, `>=10` — ошибка, и совпадение образа контейнера с `NODE_IMAGE`), WARP и диск. Ничего не меняет и не требует токенов.

Установщик сам кладёт копию скрипта в `/usr/local/bin/remnanode-selfcheck` и включает ежедневный таймер `remnanode-selfcheck.timer` (06:15 + случайная задержка до 30 минут, пропущенный запуск догоняется после перезагрузки). Отключить таймер: `SELFCHECK_TIMER=n`; своё расписание: `SELFCHECK_ON_CALENDAR='*-*-* 04:00:00'`. Результат запуска — в `journalctl -u remnanode-selfcheck`; при проблемах selfcheck возвращает ненулевой код, поэтому `systemctl --failed` тоже покажет сбой.

```bash
bash selfcheck.sh                # читает /root/remnanode.env
bash selfcheck.sh --quiet        # только проблемы
bash selfcheck.sh --notify-test  # проверить канал уведомлений
```

Код возврата: `0` — всё в порядке, `1` — предупреждения, `2` — ошибки. Порог: `<14` дней — предупреждение, `<7`/истёк — ошибка.

**Уведомления.** При предупреждениях и ошибках selfcheck (и таймер, и ручной запуск) отправляет сообщение, если в `/root/remnanode.env` (0600) или окружении заданы:

- **Telegram:** `SELFCHECK_TELEGRAM_BOT_TOKEN` и `SELFCHECK_TELEGRAM_CHAT_ID` — сообщение уйдёт через `sendMessage` бота;
- **Webhook:** `SELFCHECK_WEBHOOK_URL` — POST JSON `{"text": "..."}` на указанный URL (Slack/Discord-совместимые приёмники, свои боты).

Токены передаются `curl` через временный config-файл (`-K`, 0600, удаляется после отправки) и не попадают в `ps` и логи. Значения из окружения установщика сохраняются в env-файл при установке; поменять их можно в `/root/remnanode.env` (после правки — `remnanode-selfcheck --notify-test`). Если канал не настроен, selfcheck работает молча, только код возврата и журнал.

`526`/`525` на CDN-домене почти всегда означают, что origin-сертификат не продлился (проверьте `acme.sh --cron`, DNS-01 и Cloudflare SSL/TLS mode `Full (strict)`), а не проблему с клиентом.

---

## Файлы репозитория и куда их загружать

Это два типа шаблонов — не меняйте местами.

| Файл | Куда в Remnawave 3.x | Назначение |
|---|---|---|
| `Multiselect.json` | **Config Profiles → Create Config Profile** (шаг 1) | Серверный конфиг Xray; установщик сохраняет готовую копию в `$NODE_DIR/Multiselect.json` |
| `Xray_template.json` | **Templates → XRAY_JSON** (шаг 6) | Клиентская подписка full-tunnel |
| `Xray_template_split.json` | **Templates → XRAY_JSON** (опция) | Split-routing: часть через VPN |
| `remnanode-setup.sh` | Запуск от `root` на ноде (шаг 3) | Готовый единый установщик (собран из `lib/`) |
| `lib/*.sh` | Не загружается на ноду | Исходники установщика: header, common, wizard, Cloudflare, шаблоны, Panel API, Caddy, сертификаты, uninstall, main |
| `build.sh` | Для разработки/CI | Собирает единый `remnanode-setup.sh` из `lib/*.sh` |
| `selfcheck.sh` | Ставится установщиком в `/usr/local/bin/remnanode-selfcheck` + таймер `remnanode-selfcheck.timer` | Проверка сертификатов, CDN 525/526, слушателей, WARP и диска; уведомления в Telegram/webhook |
| `lib/45-warp.sh` | Не загружается на ноду | WARP: конфиг WireGuard, watchdog, CLI `remnawave-warp`, правила маршрутизации |
| `self-steal-templates/*.html` | В панель не загружается | Темы фасада (`vaultdrop`, `mail`, `cloud`, `admin`, `docs`); `none` — свой сайт |

Служебные: `tests/` (проверки), `.github/workflows/validate.yml` (CI), `build.sh`, `lib/` (исходники), `LICENSE`, `SECURITY.md`, `VERSION`, `CHANGELOG.md`, `.github/ISSUE_TEMPLATE/`, `AUDIT.md`, `AUDIT-2026-11-03.md`.

> `remnanode-setup.sh` — генерируемый файл. Меняйте `lib/*.sh` и выполняйте `bash build.sh`; CI проверяет, что артефакт совпадает с `lib/`. Тесты теперь импортируют `lib/`, а не извлекают функции sed-ом.

## Как это устроено

### Схема портов

| Публичный вход | SNI | Локальный получатель | Зачем |
|---|---|---|---|
| `443/tcp` | self-steal-домен | Vision `127.0.0.1:10443` | Reality крадёт handshake у своего сайта |
| `443/tcp` | внешний XHTTP SNI | XHTTP `127.0.0.1:10444` | современный транспорт |
| `443/tcp` | CDN-домен (`ENABLE_CDN=y`) | origin `127.0.0.1:9444` → `10446–10448` | CDN → Caddy → Xray |
| `443/tcp` | любой другой SNI | сайт `127.0.0.1:9443` | фасад для сканеров |
| `443/udp` | Hysteria2-домен | Hysteria2 в Node | QUIC |
| `80/tcp` | self-steal | 301 на HTTPS | для HTTP-01 |

Vision `target: 127.0.0.1:9443` — REALITY использует свой TLS-сайт. XHTTP — target задаётся `XHTTP_TARGET`/выбором в мастере: `external` (`www.gstatic.com:443`, по умолчанию) или `local` (`127.0.0.1:9443`). В режиме `local` Caddy дополнительно поднимает loopback-сайт для `XHTTP_SNI` с `tls internal`: REALITY форвардит на него неаутентифицированный handshake, а публичный `443/tcp` по-прежнему уходит в Xray `10444`. Режим экспериментальный: проверяйте на стенде (Xray-core [#5923](https://github.com/XTLS/Xray-core/issues/5923)). CDN — отдельный TLS-сайт `127.0.0.1:9444` (только loopback).

### Маскировочный сайт

На `127.0.0.1:9443` (и `:80`) — фасад: сканер видит сайт, а не заглушку. Тема выбирается в блоке 2/4 мастера, список — [ниже](#фасад-self-steal-темы).

---

## VLESS за CDN (Cloudflare)

**Куда:** Cloudflare (оранжевое облако) + Caddy на ноде + Xray inbound'ы.
**Зачем:** прячет TCP-маршрут VLESS/CDN, даёт запасной маршрут при блокировке прямого IP. Hysteria2 (`443/udp`) остаётся прямой. Клиент → `https://cdn.example.com` (TLS) → CDN → `:443` ноды (TLS origin) → Caddy L4 → Xray.

```text
клиент → https://cdn.example.com → CDN → :443 ноды (сертификат CDN-хоста)
                               └→ Caddy L4 (SNI) → 127.0.0.1:9444
                  ├─ /api/v1/stream → Xray 10446 (ws, без TLS)
                  ├─ /api/v3/sync/c1 → Xray 10447 (xhttp, без TLS)
                  ├─ /api/v4/stream → Xray 10448 (grpc h2c)
                  └─ прочее → фасад
```

Адаптировано из `braydos-h/vless-ws-cdn-tunnel-setup`, `wpdevelopment11/xray-tutorial`, обсуждение XTLS [#5423](https://github.com/XTLS/Xray-core/discussions/5423).

| Транспорт | `CDN_TRANSPORT` | Inbound | Путь по умолчанию |
|---|---|---|---|
| WebSocket | `ws` | `VLESS_CDN_WS` `10446` | `/api/v1/stream` |
| XHTTP | `xhttp` | `VLESS_CDN_XHTTP` `10447` | `/api/v3/sync/c1` |
| gRPC | `grpc` | `VLESS_CDN_GRPC` `10448` | `/api/v4/stream` |
| ws+xhttp | `both` | оба | как выше |
| все три | `all` | все три | как выше |

**Что нужно заранее (куда и зачем):**

- Отдельный поддомен `cdn.example.com` с A **под оранжевым облаком** (proxied) — **куда:** Cloudflare DNS. **Зачем:** только proxied гонит трафик через CDN (для протокольных — серое).
- Не совпадает с self-steal/Hysteria2/XHTTP SNI — проверка в установщике.
- Токен `Zone:Read`+`Zone:DNS:Edit` — **куда:** Cloudflare API. **Зачем:** для A-записи CDN (если `--cloudflare`) и DNS-01 сертификата origin (HTTP-01 не дойдёт — на `:80` отвечает CDN).
- Между CDN и origin — **Full (strict)**: Caddy отвечает валидным сертификатом CDN-хоста.
- CDN должен поддерживать транспорт: WS и HTTP/2 (для gRPC) у Cloudflare включены, порты только `443`.

**Запуск:** мастер спросит `Добавить VLESS за CDN?` → домен, транспорт, пути. Неинтерактивно:

```bash
ENABLE_CDN=y CDN_HOST=cdn.example.com CDN_TRANSPORT=ws CLOUDFLARE_API_TOKEN=xxxx \
BASE_DOMAIN=example.com PANEL_IP=... bash remnanode-setup.sh --non-interactive --yes
```

Проксируемая A-запись CDN (`proxied:true`, единственная такая в схеме) создаётся установщиком автоматически при включённом CDN и заданном токене Cloudflare — в быстром режиме и в расширенном, даже если поддомены VLESS/Hysteria2 вы создавали вручную (без `--cloudflare`): зона для CDN-домена находится по его суффиксам, поэтому работает и CDN-домен в другой зоне. Ручной вариант остался только при явном `--no-cloudflare` (или если токен зону не видит) — тогда мастер предупредит и покажет в сводке строку `CDN DNS: ВРУЧНУЮ`, а запись нужно завести самому. При `ENABLE_CDN=n` CDN-инбаунды вырезаются из профиля и Caddyfile.

**Что изменить в панели (куда и зачем):**

1. **Config Profile** — уже содержит `VLESS_CDN_*` (`127.0.0.1:10446–10448`, `security: none` — TLS терминируют CDN и Caddy). **Зачем:** Xray не смотрит наружу.
2. **Nodes → Management** — включите новые inbound'ы и пересохраните ноду. **Зачем:** иначе Xray не слушает их.
3. **Hosts** — по хосту на каждый CDN-транспорт: Inbound=`VLESS_CDN_*`, Address=`cdn.example.com`, Port=`443`, SNI=`cdn.example.com` (или Override SNI), Security layer `TLS`, Path как в установщике, Tag=`NODE_TAG`, Hide ON. **Куда:** Hosts. **Зачем:** клиенты видят CDN-хосты.
4. **XRAY_JSON** менять не нужно — `injectHosts` подхватит outbound'ы `proxy-4`….
5. **Internal Squads** — включите CDN-инбаунды. **Зачем:** без squad хосты не попадут в подписку.

Клиенту достаточно подписки — выбор CDN-хоста гонит через CDN, остальных — напрямую.

**Ограничения:** CDN не проксирует UDP — **Hysteria2 остаётся прямой**, её IP виден через DNS и `443/udp`; port hopping не скрывает IP. CDN видит SNI/объём (но не содержимое), действуют лимиты плана. Origin достижим по IP+SNI — для строгого скрытия TCP включите Authenticated Origin Pulls (mTLS) + `client_auth` в Caddy или ограничьте `443/tcp` диапазонами Cloudflare (это не скрывает Hysteria2). После смены токена перезапустите установщик: он увидит новый хэш токена и перевыпустит CDN-сертификат, чтобы acme.sh сохранил новые креды.

**Строгое скрытие TCP-origin (вручную):**

1. Cloudflare → SSL/TLS → Origin Server → Authenticated Origin Pulls: включить и скачать клиентский сертификат Cloudflare.
2. В Caddyfile для сайта `https://$CDN_HOST:$CDN_TLS_PORT` добавить `tls { client_auth { mode require_and_verify; trust_pool file /etc/caddy/cf-origin-pull-ca.pem } }` и положить CA-файл с правами `root:caddy 640`.
3. Проверить: прямой `openssl s_client -connect IP:443 -servername $CDN_HOST` без клиентского сертификата должен завершаться ошибкой, а CDN-маршрут — работать.
4. Откат: убрать `client_auth` и перезапустить Caddy.

Это защищает только `443/tcp`; Hysteria2 (`443/udp`) по-прежнему доступна напрямую.

## Фасад self-steal: темы

**Куда:** `/var/www/remnanode-self-steal/index.html` (ставит установщик) и Caddyfile `tls ...` + `file_server`.
**Зачем:** чтобы на протокольном домене был правдоподобный сайт, а не ошибка.

| Тема | Что изображает |
|---|---|
| `vaultdrop` | тёмный файлообменник (по умолчанию) |
| `mail` | светлый почтовый клиент |
| `cloud` | облачный диск |
| `admin` | тёмная консоль |
| `docs` | портал документации |
| `none` | ничего не устанавливать — используется ваш сайт (`SELF_STEAL_ROOT`, по умолчанию `/var/www/remnanode-self-steal`) |

Выбор в мастере блок 2/4 или:

```bash
bash remnanode-setup.sh --self-steal-template mail
SELF_STEAL_TEMPLATE=admin bash remnanode-setup.sh --non-interactive --yes
SELF_STEAL_TEMPLATE=none bash remnanode-setup.sh --non-interactive --yes   # свой сайт
```

`SELF_STEAL_TEMPLATE_URL=https://...` важнее темы (свой фасад). При ошибке скачивания — минимальная заглушка. HTML не выдаёт тему.

**Свой сайт (`none`):** установщик не скачивает шаблон и не перезаписывает каталог. Если `index.html` отсутствует, он предупреждает: Caddy будет отдавать 404, что ухудшает маскировку. Путь можно изменить через `SELF_STEAL_ROOT`.

## WARP: исходящий туннель Cloudflare

**Куда:** ядро ноды (`wg-quick@warp`) + `ip rule` + Xray outbound `WARP` в Config Profile.
**Зачем:** AI-сервисы (OpenAI, Anthropic, Gemini) и часть заблокированных сайтов не пускают адреса хостингов и отвечают `403`. Запросы к ним уходят через Cloudflare WARP, адрес выхода меняется — сервис отвечает. Весь остальной трафик ноды и клиентов идёт напрямую с IP сервера: туннель не влияет ни на вход клиентов, ни на связь с панелью.

```text
Xray (нода)
  │  outbound WARP: freedom + sockopt.mark 255
  ▼
ip rule fwmark 255 → table 51820          ← политика маршрутизации, main не меняется
  ▼
warp (wg-quick, MTU 1280, MSS clamp 1240)
  ▼
188.114.96|97.x:{2408,500,4500,1701}      ← watchdog меняет endpoint при блокировке
  ▼
Cloudflare WARP → openai.com / api.anthropic.com / generativelanguage.googleapis.com
```

Реализовано по мотивам [tagashi666/vps-warp](https://github.com/tagashi666/vps-warp), но живёт внутри установщика: отдельный модуль `lib/45-warp.sh`, никаких внешних скриптов.

**Что делает установщик (шаг 9):**

1. ставит `wireguard-tools`, `iptables`, `iputils-ping`;
2. скачивает `wgcf` (закреплён тег **и** SHA256 под amd64/arm64) и регистрирует аккаунт в Cloudflare в `/etc/remnawave-warp/wgcf` (не в `$HOME`: `sudo` сбрасывает `HOME`, аккаунт терялся бы);
3. собирает `/etc/wireguard/warp.conf` (0600) с нуля: только IPv4-адрес туннеля (IPv6 у WARP у части провайдеров — чёрная дыра), `Table = 51820`, `ip rule fwmark 255`, TCP MSS clamping и `PersistentKeepalive = 15`;
4. понижает `rp_filter` со strict на loose и закрепляет в `/etc/sysctl.d/99-remnawave-warp.conf` — иначе обратный трафик туннеля дропается, и это выглядит как «хэндшейк есть, интерфейс активен, а трафика нет»;
5. поднимает `wg-quick@warp`, ставит таймер `remnawave-warp-watchdog.timer` и CLI `remnawave-warp`;
6. добавляет в `Multiselect.json` outbound `WARP` (`freedom` + `sockopt.mark`) и правило маршрутизации.

**Что уходит в WARP** (`WARP_ROUTE_MODE=ai`, по умолчанию): `geosite:openai`, `geosite:anthropic`, `geosite:google-gemini`, `geosite:category-ai-!cn` и конкретные домены (`claude.ai`, `chatgpt.com`, `gemini.google.com`, `perplexity.ai`, `api.x.ai`, …). Добавить свои — `WARP_ROUTE_DOMAINS=example.org,*.foo.net` и/или `WARP_ROUTE_GEOSITE=anthropic,openai`; мусор в списке отбрасывается с предупреждением, а не уезжает в профиль. `WARP_ROUTE_MODE=all` заворачивает весь исходящий трафик ноды (тогда `DIRECT` остаётся только для BLOCK-правил).

Правило `WARP` вставляется **после** BLOCK-правил (bittorrent, приватные сети) и **перед** маршрутом по умолчанию: порядок правил в Xray — это приоритет.

**Управление на ноде:**

| Команда | Что делает |
|---|---|
| `remnawave-warp` | статус: IP туннеля, endpoint, хэндшейк, правило, `rp_filter`, трафик |
| `remnawave-warp start` / `stop` / `restart` | интерфейс (endpoint при `restart` сохраняется) |
| `remnawave-warp rotate` | случайный endpoint Cloudflare и перезапуск |
| `remnawave-warp log` | журнал watchdog (история ротаций) |
| `remnawave-warp uninstall` | снять туннель, watchdog, правило, `sysctl`-файл и CLI |

Строка `Маршрутизация:` в статусе показывает, на месте ли правило `fwmark 255 → table 51820`. Если там `MISSING` — помеченные пакеты Xray уходят с реального IP сервера: со стороны всё «работает», но не так, как задумано; лечится `remnawave-warp restart`.

**Watchdog** срабатывает каждые 3 минуты: проверяет возраст хэндшейка (порог 180 s) и пингует `1.1.1.1`/`8.8.8.8`/`9.9.9.9` **с той же меткой**, которой ходит Xray. При сбое меняет endpoint и перезапускает туннель; пауза между ротациями растёт 3 → 6 → 12 → 24 → 30 минут и сбрасывается, как только связь вернулась. Смысл: при полной блокировке Cloudflare ротация не поможет, а 480 перезапусков WireGuard в сутки — сам по себе заметный признак. Если туннель остановлен вручную (`remnawave-warp stop`), watchdog молчит.

**Требования и ограничения:**

- только `x86_64`/`arm64` и системный `systemd` (иначе установщик откажется ещё до изменений);
- нужен `CAP_NET_ADMIN` (`SO_MARK`) — он уже выдан контейнеру ноды в `docker-compose.yml`; `privileged: true` не требуется;
- регистрация в Cloudflare бывает отклонена (rate-limit или блокировка IP хостинга) — установщик скажет об этом и не оставит ноду в нерабочем состоянии: нода продолжит работать напрямую;
- ключ **WARP+** (`WARP_LICENSE` или вопрос мастера) опционален и на диск не сохраняется;
- метка по умолчанию `255` (`WARP_FWMARK`/`--warp-mark`); менять только если 255 занята чем-то ещё — значение автоматически попадает в конфиг, правило, свежий профиль и вывод статуса;
- **только AI/заблокированные домены**: список — не «гео-обход», а точечное исключение адресов хостинга. Для `all` помните, что через WARP пойдёт и трафик к сайтам клиентов.

Проверить после установки:

```bash
remnawave-warp                     # ACTIVE, свежий хэндшейк, правило ok
curl -s https://api.ipify.org      # прямой IP сервера
ping -m 255 -c1 1.1.1.1            # маршрут помеченных пакетов живой
docker exec remnanode xray version # нода подхватила профиль с outbound WARP
```

---

## Сертификаты и ACME: HTTP-01 vs DNS-01

Установщик выпускает сертификаты через `acme.sh` для self-steal домена, Hysteria2 и (при CDN) origin-домена.

| Метод | Когда | Простой `443/tcp` | Требования |
|---|---|---|---|
| `HTTP-01` | нет Cloudflare-токена, `ACME_METHOD=http` | да: Caddy кратко останавливается на время challenge | A-запись на IP ноды, свободный `:80` |
| `DNS-01` | есть Cloudflare-токен, `ACME_METHOD=auto/dns` | нет: Caddy не останавливается | токен `Zone:Read` + `DNS:Edit` |
| CDN origin | всегда при `ENABLE_CDN=y` | нет | DNS-01: HTTP-01 за прокси невозможен |

`ACME_METHOD=auto` — дефолт: DNS-01 при наличии токена, иначе HTTP-01. Явный `dns` без токена останавливает установку с понятной ошибкой; явный `http` оставляет простой, но работает без токена. Если `auto` выбрал DNS-01, а токен не видит зону домена (например, токен выдан только на зону CDN), установщик откатывается на HTTP-01 и предупреждает — явный `dns` так не делает. Автопродление выполняет cron `acme.sh`; при DNS-01 он также не трогает Caddy. Если сертификат всё же не продлился, `selfcheck.sh` покажет срок и подскажет `526/525` для CDN.

## Cloudflare: создание поддоменов автоматически

**Куда:** Cloudflare DNS вашей зоны.
**Зачем:** не создавать A-записи руками, получить непохожие случайные имена (`quiet-otter.example.com` / `brisk-lantern.example.com` из словарей прилагательное-существительное).

**Токен:** `Zone:Read` + `Zone:DNS:Edit` на зону (не глобальный).

**Запуск:**

```bash
CLOUDFLARE_API_TOKEN=xxxx bash remnanode-setup.sh --cloudflare
```

- `--cloudflare` — требовать режим (без токена — стоп с подсказкой); без флага включится сам, если `CLOUDFLARE_API_TOKEN` в env; `--no-cloudflare` — принудительно выключить.
- `CLOUDFLARE_ZONE` — если `BASE_DOMAIN` — поддомен зоны (по умолчанию `BASE_DOMAIN`).
- Токен в лог/`ps` не попадает: `curl -K` с файлом 0600, удаляется после.

**Поведение:** две A-записи на IPv4 ноды (`proxied:false`, DNS only) — кроме CDN-хоста (`proxied:true`). Проверка занятости имён, повторный запуск переиспользует сохранённые хосты из `remnanode.env`, ждёт резолвер. Выпуск сертификатов идёт по `ACME_METHOD`: DNS-01 при Cloudflare-токене или HTTP-01 без него.

**Неинтерактивно:**

```bash
CLOUDFLARE_API_TOKEN=xxxx BASE_DOMAIN=example.com PANEL_IP=... NODE_API_PORT=2222 SECRET_KEY='eyJ...' \
bash <(curl -fsSL https://raw.githubusercontent.com/bami7up/multi-protocol/main/remnanode-setup.sh) --cloudflare --non-interactive --yes
```

Переопределите `SERVER_IP` за NAT (`SERVER_IP` из env важнее автодетекта), `CLOUDFLARE_ZONE` для поддомена зоны. Хосты печатаются в конце — подставьте в Config Profile/Hosts.

**Что подставить в панели (куда и зачем):** вместо `<prefix>1.<domain>`/`<prefix>3.<domain>` — сгенерированные хосты в `serverNames`/`serverName`/`/etc/remna-certs/<хост>/` (в сохранённом профиле уже подставлены) и в Hosts → Address.

## Опциональный split-routing

**Куда:** **Templates → XRAY_JSON** второй шаблон.
**Зачем:** `Xray_template.json` — full-tunnel (всё через VPN кроме BitTorrent), `Xray_template_split.json` — только RU/частные через VPN (экономия трафика, но не полная приватность).

Split берёт `allow-domains Russia inside` + Telegram/Google AI, подсети Telegram/Meta/Twitter, AdGuard DNS `94.140.14.14`/`15.15`, без `geosite:category-ads-all` (экономия памяти), блокирует `UDP/443` (QUIC → TCP).

Создайте второй XRAY_JSON из `Xray_template_split.json` и назначьте виртуал-хосту/группе.

> Любой новый домен вне списка пойдёт напрямую до обновления списка — для обхода блокировок оставляйте full-tunnel.

## Неинтерактивный запуск

**Куда:** CI/автоматизация.
**Зачем:** без вопросов, из env.

```bash
BASE_DOMAIN=example.com PREFIX=usa SELF_STEAL_HOST=usa1.example.com XHTTP_SNI=www.gstatic.com XHTTP_PATH=/api/v3/sync/r1 \
PANEL_IP=203.0.113.10 NODE_API_PORT=2222 SECRET_KEY='eyJ...' \
bash <(curl -fsSL https://raw.githubusercontent.com/bami7up/multi-protocol/main/remnanode-setup.sh) --non-interactive --yes
```

С CDN/Cloudflare — см. выше. `ENABLE_XHTTP=n` отключает XHTTP в selfsteal (не спрашивает SNI/path, вырезает inbound/маршрут). `ENABLE_CDN=y` включает CDN. `NODE_IMAGE=remnawave/node:3.4.4` — дефолтный закреплённый образ; можно указать другой тег/`@sha256:` (короткий тег без репозитория вроде `3.4.4` дополняется до `remnawave/node:3.4.4`). Версии Caddy `v2.11.7`/`l4 v0.1.2`/`xcaddy v0.4.7`/Go `1.26.10` (проверка SHA256, `caddy-l4` требует Caddy `v2.11.7`). Шаблоны берутся из `Multiselect.json` рядом со скриптом или `MULTISELECT_TEMPLATE_URL`/`SELF_STEAL_RAW_BASE`.

ACME и совместимость клиентов в неинтерактивном режиме:

```bash
# DNS-01 без остановки Caddy (нужен Cloudflare-токен) и строгий minClientVer:
ACME_METHOD=dns CLOUDFLARE_API_TOKEN=xxxx REALITY_MIN_CLIENT_VER=26.3.27 \
BASE_DOMAIN=example.com PREFIX=usa SELF_STEAL_HOST=usa1.example.com \
PANEL_IP=203.0.113.10 NODE_API_PORT=2222 SECRET_KEY='eyJ...' \
bash remnanode-setup.sh --non-interactive --yes
```

> `REALITY_MIN_CLIENT_VER` выше `1.8.2` отсекает Mihomo: он представляется версией `1.8.2` (MetaCubeX/mihomo #3132, #3039). Оставляйте `0.0.0`, если нужна совместимость. `XHTTP_TARGET=local` (или `self`) включает экспериментальный локальный target: установщик добавит loopback-сайт Caddy для `XHTTP_SNI` с `tls internal`, но перед продакшеном прогоните XHTTP на стенде — у local target есть известные ограничения (Xray-core #5923).

## Флаги

```text
--no-compose          не заменять docker-compose.yml; обновить только .env
--no-firewall         не настраивать ufw
--reset-firewall      удалить правила ufw
--no-reset-firewall   не сбрасывать ufw (по умолчанию)
--force-dns           продолжить при несовпадении DNS
--keep-build-tools    не удалять Go, xcaddy, build-essential и кэши сборки (по умолчанию удаляются)
--ssh-port N          SSH-порт для UFW
--node-image REF      образ ноды; по умолчанию remnawave/node:3.4.4@sha256:...
--no-save-token       не записывать токены Cloudflare и панели в env-файл (только в памяти)
--custom-core-url URL кастомный Xray-core: uwuray или https:// URL бинарника
--self-steal-template T  тема фасада (vaultdrop, mail, cloud, admin, docs, none — свой сайт)
--min-client-ver X.Y.Z   минимальная версия клиента REALITY (по умолчанию 0.0.0 — совместимо с Mihomo)
--xhttp-target TARGET    target REALITY для XHTTP: host:port, self или local (локальный 127.0.0.1:9443, экспериментально)
--acme-method M         auto | dns | http: DNS-01 без простоя 443/tcp, HTTP-01 — fallback
--xray-template T     шаблон подписки: standard или split
--cloudflare          создать A-записи через Cloudflare API
--no-cloudflare       не использовать Cloudflare
--panel-url URL       URL панели Remnawave (для авто-настройки)
--node-tag TAG        уникальный тег балансировки ноды (A-Z0-9_:, до 32 символов)
--warp                поднять исходящий туннель Cloudflare WARP (WireGuard) для AI-сервисов
--no-warp             не ставить WARP
--warp-route MODE     ai (только AI/заблокированные сервисы, по умолчанию) или all (весь трафик)
--warp-mark N         метка пакетов для WARP (sockopt.mark, по умолчанию 255)
--quick               быстрый режим мастера: 9 вопросов, остальное — авто/случайно
--advanced            расширенный режим мастера: все вопросы по блокам
--uninstall           удалить managed-компоненты (нода, Caddyfile, сертификаты, UFW, env); пакеты остаются
--reconfigure         интерактивно изменить настройки установленной ноды (фасад, XHTTP/CDN, WARP, minClientVer, ACME)
--restore-backup FILE восстановить конфигурацию из снимка (проверяет пути/типы; UFW не трогает)
--dry-run             показать план --uninstall или --restore-backup без изменений
--version             показать версию/ревизию
-y, --yes             подтвердить yes/no
--non-interactive     из env/дефолтов
-h, --help            справка
```

Переменные: `BASE_DOMAIN`, `PREFIX`, `SELF_STEAL_HOST`, `ENABLE_XHTTP`, `XHTTP_SNI`, `XHTTP_PATH`, `REALITY_MIN_CLIENT_VER`, `XHTTP_TARGET`, `ENABLE_CDN`, `CDN_HOST`, `CDN_TRANSPORT`, `CDN_WS_PATH`, `CDN_XHTTP_PATH`, `CDN_GRPC_PATH`,
`ENABLE_WARP`, `WARP_ROUTE_MODE`, `WARP_FWMARK`, `WARP_TABLE`, `WARP_MTU`, `WARP_IFACE`,
`WARP_ROUTE_DOMAINS`, `WARP_ROUTE_GEOSITE`, `WARP_LICENSE`, `WGCF_VERSION`, `PANEL_IP`, `NODE_API_PORT`, `SECRET_KEY`, `NODE_IMAGE`, `CUSTOM_CORE_URL`, `SELF_STEAL_TEMPLATE`, `SELF_STEAL_TEMPLATE_URL`, `SELF_STEAL_ROOT`, `MULTISELECT_TEMPLATE_URL`, `SELF_STEAL_RAW_BASE`, `NODE_TAG`, `ACME_METHOD`, `XRAY_LOG_DIR`, `XCADDY_VERSION`, `CADDY_VERSION`, `CADDY_L4_VERSION`, `DOCKER_INSTALL_URL`, `DOCKER_INSTALL_SHA256`, `ACME_INSTALL_URL`, `ACME_INSTALL_SHA256`, `ACME_AUTO_UPGRADE`, `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ZONE`, `REMNAWAVE_PANEL_URL`, `REMNAWAVE_API_TOKEN`, `REMNAWAVE_AUTO_SETUP`, `QUICK_SETUP`, `XRAY_TEMPLATE_CHOICE`, `NODE_DIR`, `CERT_DIR`, `ENV_STORE`, `KEEP_BUILD_TOOLS`, `SAVE_TOKENS`, `BACKUP_DIR`, `BACKUP_KEEP`. Логические понимают `y/yes/1/true/on`/`n/no/0/false/off`. `SERVER_IP` из env важнее автодетекта (для NAT).

## Внешние источники и воспроизводимость

| Источник | Что берётся | Как зафиксировать |
|---|---|---|
| `docker/docker-install@ada7a567` | Docker, если не установлен | `DOCKER_INSTALL_URL` + `DOCKER_INSTALL_SHA256` |
| `acme.sh v3.1.6` | `acme.sh` в `/root/.acme.sh` | `ACME_INSTALL_URL` + `ACME_INSTALL_SHA256`; автообновление — `ACME_AUTO_UPGRADE=1` |
| `wgcf v2.3.1` | Регистрация аккаунта WARP и WireGuard-профиль | `WGCF_VERSION` + `WGCF_SHA256_AMD64` / `WGCF_SHA256_ARM64` (проверяется при скачивании) |
| `dl.google.com/go` | Go для сборки Caddy | `GO_VERSION` + SHA256 |
| `caddyserver/caddy` | исходники Caddy | `CADDY_VERSION` |
| `mholt/caddy-l4` | layer4 | `CADDY_L4_VERSION` |
| `raw.githubusercontent.com` | темы и `Multiselect.json` | `SELF_STEAL_RAW_BASE`/`MULTISELECT_TEMPLATE_URL` |
| `MakostaDev/UwURay` или свой URL | кастомный Xray-core (`CUSTOM_CORE_URL`) | закрепить конкретный release URL; SHA256 установщик не проверяет |
| реестр образов | `remnawave/node` | по умолчанию закреплён `remnawave/node:3.4.4@sha256:...`; свой — `NODE_IMAGE` с `@sha256:` |

`bash <(curl …)` доверяет `main`; для аудита — качайте, проверяйте, запускайте из клона. Версии связаны: Caddy ≥2.11.6 требует Go ≥1.26 (проверка в CI).

## Логи и диск

Два независимых механизма, оба ограничены:

- **stdout контейнера** — Docker `log-opts` в `/etc/docker/daemon.json` и в `docker-compose.yml`: `max-size=50m`, `max-file=5`. Это основной путь, если Xray пишет в stdout (поведение по умолчанию).
- **файлы Xray** — если образ пишет `/var/log/xray/*.log`, каталог смонтирован на хост: `XRAY_LOG_DIR` (по умолчанию `/var/log/remnanode/xray`). `/etc/logrotate.d/remnanode-xray` ротирует `*.log` по `50M`, хранит 5 копий, сжимает и использует `copytruncate` (Xray не переоткрывает файл). `copytruncate` может потерять несколько строк в момент ротации — это приемлемая цена без перезапуска контейнера.

Проверка: `docker system df`, `du -sh "$XRAY_LOG_DIR"`, `logrotate -d /etc/logrotate.d/remnanode-xray`. `selfcheck.sh` предупреждает при занятости `/` ≥80% и выдаёт ошибку при ≥90%. `--uninstall` удаляет `XRAY_LOG_DIR` и конфиг logrotate.

## Диагностика

| Симптом | Куда смотреть | Зачем |
|---|---|---|
| Сертификат не выпускается | ACME_METHOD: DNS-01 ↔ HTTP-01, A-запись DNS only | HTTP-01 требует прямого IP:80; DNS-01 требует токен `DNS:Edit` |
| Сертификаты не продлеваются | `crontab -l \| grep acme.sh`, `ACME_METHOD` | cron восстанавливается каждый запуск; DNS-01 не требует :80 |
| Разрывы `443/tcp` при продлении | `ACME_METHOD=http` в сводке | HTTP-01 останавливает Caddy; включите DNS-01 |
| Диск заполняется | `docker system df`, `$XRAY_LOG_DIR`, `/etc/logrotate.d/remnanode-xray` | stdout — Docker 50m×5; файлы — logrotate 50M×5 |
| Self-steal сломался после Cloudflare | DNS only | прокси ломает REALITY |
| Нода `Offline` | Node Port/`SECRET_KEY`/UFW/`docker logs` | не зависит от хостов |
| Клиент на `1044x` | Host → Port `443` | `10443` локальный |
| Нет виртуального хоста | Видимость ON, Hide OFF, squad | без него нет шаблона |
| Один outbound | Hide ON, тег `NODE_TAG` (авто-тег с суффиксом адреса) | иначе не в `injectHosts`; две ноды не должны иметь один тег |
| Вторая нода смешала хосты | `NODE_TAG`/`Xray_template.json` | общий `USA` или одинаковый PREFIX смешивает `injectHosts` |
| XHTTP не работает | одинаковые path/SNI в профиле/хосте/установщике; `XHTTP_TARGET` | рассогласование target/serverNames |
| CDN не подключается | Host: Port `443`, Address/CDN-домен, SNI `cdn`, TLS, path | локальный порт не для клиента |
| CDN ошибка сертификата | Full (strict): `openssl s_client -connect 127.0.0.1:9444 -servername cdn...`; `bash selfcheck.sh` | origin должен быть валидным; 526 = origin-сертификат |
| gRPC не работает | ALPN `h2`, serviceName `/...` | Cloudflare нужен HTTP/2 |
| Mihomo `authentication failed` | `REALITY_MIN_CLIENT_VER`/`minClientVer` | Mihomo представляется `1.8.2`; `0.0.0` совместим, `26.3.27` его отсекает |
| Self-steal 404 | `SELF_STEAL_TEMPLATE=none` и пустой `index.html` | положите свой сайт в `SELF_STEAL_ROOT` |
| BBR нет | ядро/перезагрузка | `tcp_bbr` |
| Нет 301 на `:80` | Caddyfile, UFW, `curl` | 301 обязателен |
| IPv6 панель | `IPV6=yes` в `/etc/default/ufw` | иначе правило не сработает |
| Панель: «не удалось проверить» / HTTP 401 | токен из Settings → API Tokens (не `SECRET_KEY` ноды и не пароль) | 401 — токен неверный, просрочен или удалён |
| Панель: HTTP 403 | права токена: чтение **и** запись для `config-profiles`, `nodes`, `hosts`, `internal-squads`, **`subscription-template`**, плюс `keygen` для авто-получения `SECRET_KEY` | `:write` без `:read` не даёт читать список; проще выдать `*` или `config-profiles:*`, `nodes:*`, `hosts:*`, `internal-squads:*`, `subscription-template:*`, `keygen:*` |
| Панель: HTTP 404 | URL — корень панели без пути: `https://panel.example.com` | `/api` установщик добавляет сам |
| Панель: HTML вместо JSON | Cloudflare Access/страница входа перед панелью | API недоступен без обхода Access |
| Панель: нет соединения (`000`) | DNS/сертификат/доступность домена с сервера ноды | проверьте `curl -I https://panel.example.com` |
| Панель: «Авто-настройка завершена с ошибками» | строка выше с HTTP-кодом: права токена или конфликт имён; перезапуск установщика идемпотентен | установщик больше не пишет «успешно», если хосты/нода не созданы |
| Cloudflare не создаёт | права токена, `CLOUDFLARE_ZONE` | ошибка API в логе |
| CDN-домена нет в Cloudflare | сводка мастера, строка `CDN DNS`: при `ВРУЧНУЮ` запись не создавалась (`--no-cloudflare`, нет токена или токен не видит зону CDN-домена) | без проксируемой A-записи CDN не заработает — создайте её или перезапустите без `--no-cloudflare` |

## IPv6, UFW и ACME

- Только A, без AAAA (Hysteria2 `0.0.0.0:443` — IPv4). Проверка A/AAAA в установщике.
- `PANEL_IP` IPv4/IPv6 — правило UFW проверяется, `IPV6=no` — предупреждение.
- Node API — только firewall; `--no-firewall` — предупреждение.
- Сертификаты — только `acme.sh` в `/etc/remna-certs/`; Caddy/Xray не управляют. CDN — DNS-01 (`dns_cf`), cron без `:80`.
- `:80` — `pre-hook`/`post-hook` останавливают Caddy на challenge (сохраняются для продления, на секунды недоступен `443/tcp`).
- `:80` свободен от nginx/apache.
- Приватный `SERVER_IP` или `PANEL_IP==SERVER_IP` — предупреждение.
- Лог `/var/log/remnanode-setup-*.log` 0600 (только root).

## Повторный запуск и безопасность

- `.env` 0600, лог 0600, `SECRET_KEY` не в лог/экран (только число символов).
- Проверка срока сертификата (<7 дней → `--force`), ранняя проверка занятого `443/tcp`, `flock` против параллельного запуска, очистка кэша Go, восстановление cron `acme.sh`.
- `ls` в контейнере (busybox), ключи read-only, UFW только с IP панели, удаление старых правил Node Port, не более 3/5/10 бэкапов, финал только после слушателей и TLS-проверок.
- `--reset-firewall` только на чистом сервере. Обновление Node — `NODE_IMAGE` + повторный запуск (дефолт закреплён дайджестом: `remnawave/node:3.4.4@sha256:...`).
- **Снимок перед изменениями:** установщик сохраняет `create_config_backup` — архив управляемых файлов (`NODE_DIR`, `ENV_STORE`, Caddyfile, юниты selfcheck и WARP, sysctl/limits/logrotate, список правил UFW) в `/root/remnanode-backups/remnanode-backup-<дата>.tar.gz` (0600, каталог 0700), хранит последние `BACKUP_KEEP` (по умолчанию 5). Первая установка снимок не создаёт; `--uninstall` архивы не удаляет. Откат: `bash remnanode-setup.sh --restore-backup /root/remnanode-backups/remnanode-backup-<дата>.tar.gz` (сначала `--dry-run` покажет план). Восстановление проверяет имена путей (без ведущего `/`, `..` и `.`), разрешает только управляемые пути и только обычные файлы/каталоги, распаковывает архив во временный каталог и переносит файлы по одному через временный файл. `ufw-rules.txt` — справочный список, его не восстанавливаем: правила UFW при необходимости добавьте вручную. После восстановления установщик выполняет `systemctl daemon-reload`; перезапустите ноду/Caddy. Пути `NODE_DIR`, `ENV_STORE`, `CADDYFILE_PATH` должны совпадать с исходными.
- **Токены:** по умолчанию `CLOUDFLARE_API_TOKEN` и `REMNAWAVE_API_TOKEN` сохраняются в `ENV_STORE` (0600) для повторного запуска. Флаг `--no-save-token` (или `SAVE_TOKENS=0`) оставляет их только в памяти на время запуска; в итоговом выводе есть напоминание о ротации токенов.
- Удаление managed-компонентов — `--uninstall` (с подтверждением) или `--uninstall --dry-run` для плана; пакеты Docker/Caddy/acme.sh/ufw и чужие данные не удаляются.

## Совместимость с Remnawave 3.x

Проверено по публичным исходникам и документации Remnawave (2026). Официальный compose использует `NODE_PORT`/`SECRET_KEY`/`host`/`NET_ADMIN`; установщик добавляет лимиты/логи/сертификаты, образ `remnawave/node:3.4.4@sha256:...` (переопределяется `NODE_IMAGE`, в т.ч. тегом или `@sha256:`), опциональный `CUSTOM_CORE_URL` для стороннего Xray-core. `minClientVer: "0.0.0"` для Mihomo, `smux`/`brutal` не нужны. CI: Bash/ShellCheck, JSON5, JS, `installer-funcs`, `env-flags`, `warp`, `reliability`, `caddy-http`, проверка свежести собранного `remnanode-setup.sh`; Dependabot обновляет Actions, отдельная задача сверяет пины Go/Caddy с upstream. После установки — [проверка](#проверка-после-установки) и `selfcheck.sh`.

Источники: [Node](https://docs.rw/install/remnawave-node), [Config Profiles](https://docs.rw/learn-en/config-profiles), [Hosts](https://docs.rw/learn-en/hosts/), [XRAY_JSON](https://docs.rw/learn/xray-json-advanced), [образы Node](https://github.com/remnawave/node/pkgs/container/node), [caddy-l4 v0.1.2](https://github.com/mholt/caddy-l4/blob/v0.1.2/go.mod), [Go SHA256](https://go.dev/dl/), [Caddy v2.11.7](https://github.com/caddyserver/caddy/releases/tag/v2.11.7), [caddy-l4 + Caddy v2.11.7](https://github.com/mholt/caddy-l4/commit/77044b47bccf03b57610bb303851ab31259779bd)

## Лицензия

MIT ([LICENSE](LICENSE)): можно использовать/менять/распространять с сохранением лицензии и авторства. Форк [`1atex/multi-protocol`](https://github.com/1atex/multi-protocol) — в исходном нет лицензии, в `LICENSE` оба автора. Если автор апстрима не согласен — issue, приведём в соответствие. Уязвимости — по [SECURITY.md](SECURITY.md) (установщик от root, не публикуйте открыто).

