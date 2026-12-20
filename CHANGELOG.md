# Changelog

## [Unreleased]

### Added
- **Снимок конфигурации перед установкой:** `create_config_backup` пишет архив управляемых файлов (NODE_DIR, env, Caddyfile, юниты selfcheck/WARP, sysctl/limits/logrotate, правила UFW) в `/root/remnanode-backups/` (0600, каталог 0700), хранит последние `BACKUP_KEEP=5`. Путь к снимку печатается при сбое установки; `--uninstall` архивы сохраняет. Безопасный откат — `--restore-backup ARCHIVE` (`restore_config_backup`): проверяет пути и типы файлов, распаковывает во временный каталог и переносит только управляемые файлы; `ufw-rules.txt` остаётся справочным. Работает с `--dry-run`.
- **`--no-save-token` / `SAVE_TOKENS=0`:** токены Cloudflare и панели не пишутся в env-файл и остаются только в памяти на время запуска; в итоговом выводе есть напоминание о ротации.
- **Дрейф образа в selfcheck:** `docker inspect` сравнивает `Config.Image` контейнера с `NODE_IMAGE` из env и предупреждает, если контейнер запущен с другим образом.
- **Тесты надёжности:** `tests/reliability-checks.sh` — снимок и его ротация, идемпотентность `write_env_store`, `SAVE_TOKENS=0`, ошибочная запись не портит файл, валидация ввода до записи env.
- **Dependabot и проверка пинов:** `.github/dependabot.yml` обновляет GitHub Actions; `.github/workflows/version-check.yml` еженедельно сверяет `GO_VERSION`, `CADDY_VERSION`, `CADDY_L4_VERSION`, `XCADDY_VERSION` с upstream и пишет предупреждение в summary.
- **Таймер selfcheck:** установщик кладёт копию `selfcheck.sh` в `/usr/local/bin/remnanode-selfcheck` и включает ежедневный `remnanode-selfcheck.timer` (06:15 + случайная задержка, `Persistent=true`; отключается `SELFCHECK_TIMER=n`, расписание — `SELFCHECK_ON_CALENDAR`). `--uninstall` снимает юнит и бинарь. Реализация — `lib/65-selfcheck.sh`.
- **selfcheck: контейнер `remnanode`:** проверка через `docker inspect` — запущен ли контейнер (`State.Status`) и число перезапусков (`RestartCount`: `>=3` — предупреждение, `>=10` — ошибка); при отсутствии контейнера или недоступном Docker — явная ошибка/предупреждение в итоге и уведомлении.
- **Уведомления selfcheck:** при предупреждениях/ошибках `selfcheck.sh` шлёт сообщение в Telegram (`SELFCHECK_TELEGRAM_BOT_TOKEN` + `SELFCHECK_TELEGRAM_CHAT_ID`) и/или webhook (`SELFCHECK_WEBHOOK_URL`, POST JSON `{"text": "..."}`). Токены передаются curl через временный `-K`-файл 0600. Флаг `--notify-test` проверяет канал. Переменные сохраняются в `remnanode.env` (0600).

### Changed
- **Образ ноды закреплён дайджестом:** `NODE_IMAGE` по умолчанию — `remnawave/node:3.4.4@sha256:19ca38195f699f59c0e5978489a18173234aca4b1bd29bab495b16e9d6423f70` (index multi-arch). Тег без `@sha256:` даёт предупреждение; ссылка `CUSTOM_CORE_URL` на `releases/latest` предупреждает о плавающем бинарнике без проверки SHA256.
- **Атомарная запись управляемых файлов:** `write_atomic` (временный файл рядом с целью + `mv`) для Caddyfile, `remnanode.env`, `.env` и `docker-compose.yml` ноды, `daemon.json`, sysctl/limits/logrotate, конфига и юнитов WARP, юнитов selfcheck. Прерывание посреди записи больше не оставляет обрезанный конфиг.

## [1.3.0] — 2026-11-10

### Added
- **WARP**: исходящий туннель Cloudflare (WireGuard) для AI-сервисов и заблокированных
  доменов. Реализован нативно в установщике (`lib/45-warp.sh`), по мотивам
  [tagashi666/vps-warp](https://github.com/tagashi666/vps-warp): регистрация аккаунта через
  `wgcf` (тег и SHA256 закреплены), `wg-quick@warp` с `Table` и правилом `ip rule fwmark`,
  TCP MSS clamping, понижение `rp_filter` с закреплением в `sysctl.d`, watchdog с ротацией
  endpoint и backoff до 30 минут, CLI `remnawave-warp` (status/start/stop/rotate/log/uninstall).
  В туннель уходит только помеченный трафик — остальной идёт напрямую с IP сервера.
- `ENABLE_WARP`, `--warp` / `--no-warp`, `--warp-route ai|all`, `--warp-mark N`:
  WARP спрашивается девятым вопросом быстрого режима (по умолчанию — да) и может быть
  выключен флагом/env.
- `WARP_ROUTE_DOMAINS`, `WARP_ROUTE_GEOSITE`: свой список доменов/geosite поверх встроенного
  набора AI-сервисов (`geosite:openai`, `geosite:anthropic`, `geosite:google-gemini`,
  `geosite:category-ai-!cn`, `claude.ai`, `chatgpt.com`, `perplexity.ai`, …). Некорректные
  паттерны отбрасываются с предупреждением, а не уезжают в Config Profile.
- `Config Profile`: outbound `WARP` (`freedom` + `ForceIPv4` + `sockopt.mark`) и правило
  маршрутизации, вставляемое после BLOCK-правил и перед маршрутом по умолчанию. При повторной
  сборке профиля правило и outbound не дублируются, при выключении WARP — удаляются.
- `--reconfigure`: пункт 5 — включить/выключить WARP и выбрать режим маршрутизации.
- `selfcheck.sh`: проверка туннеля WARP (активность, правило `fwmark`, `rp_filter`, возраст
  хэндшейка), когда `ENABLE_WARP=y`.
- `tests/warp-checks.sh`: разбор профиля wgcf, конфиг WireGuard, fail-closed на битом профиле,
  нормализация маршрутов, вставка правила в профиль, тела watchdog/CLI, идемпотентность
  env-файла. CI получил отдельный шаг и инварианты WARP.

### Changed
- Нумерация шагов установки: WARP — шаг 9, нода — шаг 10, проверки — шаг 11.
  Быстрый режим теперь задаёт 9 вопросов вместо 8.
- Тест порядка шага «Нода Remnawave» ищет секцию по названию, а не по номеру: номера
  шагов сдвигаются при добавлении новых, порядок внутри секции — нет.
- `--uninstall` снимает WARP (туннель, watchdog, правило, `sysctl`-файл) до Caddy.

## [1.2.0] — 2026-11-03

### Added
- `--reconfigure`: интерактивное изменение настроек уже установленной ноды без переустановки
  (тема фасада, XHTTP/CDN, `REALITY_MIN_CLIENT_VER`, `ACME_METHOD`). Пересобирает профиль,
  XRAY-шаблон и Caddyfile, валидирует и перезапускает Caddy, обновляет панель при авто-режиме.
- `CUSTOM_CORE_URL` / `--custom-core-url`: кастомный Xray-core для ноды. Пресет `uwuray`
  (форк `MakostaDev/UwURay`) или свой `https://` URL; попадает в `.env` и compose.
- `REALITY_MIN_CLIENT_VER` / `--min-client-ver`: минимальная версия клиента REALITY.
  Дефолт `0.0.0` сохранён для совместимости с Mihomo (`1.8.2`), строгие значения — opt-in.
- `XHTTP_TARGET` / `--xhttp-target`: target REALITY для XHTTP (`host:port`, `self`/`local`).
  В мастере — выбор `external`/`local`; для `local` Caddy поднимает loopback-сайт
  `XHTTP_SNI` с `tls internal`, а публичный `443/tcp` по-прежнему идёт в Xray.
  Дефолт остаётся внешним (`www.gstatic.com:443`) до подтверждения local target тестом.
- `ACME_METHOD` / `--acme-method`: `auto|dns|http`. `auto` выбирает DNS-01 при наличии
  Cloudflare-токена, поэтому продление не останавливает Caddy и не рвёт `443/tcp`.
- `SELF_STEAL_TEMPLATE=none` и `SELF_STEAL_ROOT`: режим «свой сайт» без установки темы;
  предупреждение, если `index.html` отсутствует.
- `selfcheck.sh`: срок сертификатов, локальный TLS, CDN `525/526/530`, слушатели, диск.
- Ротация файловых логов Xray: `XRAY_LOG_DIR`, volume в compose и
  `/etc/logrotate.d/remnanode-xray` (`50M × 5`, compress, `copytruncate`).

### Changed
- Авто-тег ноды получает короткий стабильный суффикс от адреса (`QUIET_OTTER_631F`):
  две ноды с одинаковым `PREFIX` больше не смешивают `injectHosts`. Явный `NODE_TAG`
  не переписывается.
- README: явная модель угроз CDN + Hysteria2, ACME-методы, логи/диск, selfcheck,
  матрица версий и диагностика новых параметров.

## [1.1.0] — 2026-11-03

### Security
- Go для сборки Caddy обновлён до `1.26.10` (security-релиз `crypto/x509`).
- Панель Remnawave принимается только по HTTPS; `http://` разрешён лишь для
  `localhost`/приватных адресов, чтобы Bearer-токен не уходил в открытую сеть.
- Docker install script и acme.sh закреплены по commit/tag и SHA256;
  CI-бинарь Caddy проверяется по официальному `checksums.txt`.
- `Multiselect.json` с REALITY privateKey создаётся через `mktemp` и пишется с `0600`;
  `ENV_STORE` принудительно приводится к `0600`.
- Удалён флаг `--api-token`: токен в argv был виден в `ps` и истории.
- Caddy admin API отключён (`admin off`), сертификаты применяются через restart.

### Fixed
- Multi-node больше не перезаписывает чужую ноду: поиск ноды только по address,
  конфликты имени/профиля/хоста останавливают установку; remark’и хостов стабильны
  по `NODE_TAG`.
- `panel_api_success` больше не считает `{"response":null}` успехом; restart ноды
  идёт прямым POST с проверкой 2xx и не ретраится по 202.
- Internal Squad выбирается по имени `Default-Squad`, чужие отряды не трогаются.
- `openssl`/`iproute2` ставятся на шаге 0; базовые пакеты стали фатальными.
- `NODE_IMAGE` сохраняется в `ENV_STORE`; дефолт закреплён на `remnawave/node:3.4.4`.
- При смене Cloudflare-токена CDN-сертификат перевыпускается, чтобы acme.sh обновил креды.
- Чтения Panel API переведены на retry; `MULTISELECT_TEMPLATE_URL`/`SELF_STEAL_RAW_BASE`
  требуют HTTPS.
- Валидация `CERT_DIR`, `SERVER_IP`, `--ssh-port`; CF-токен очищается перед curl-config.
- `acme_cert_days_left` учитывает только ECC-сертификаты; 409 при создании ноды
  переискивается.
- Документация синхронизирована с кодом (6 вопросов, `--node-tag`, `NODE_TAG`,
  privateKey, Go `1.26.10`, `NODE_IMAGE`, `Zone:Read`, токен-ротация).

### Changed
- Установщик разбит на модули `lib/*.sh`; `remnanode-setup.sh` собирается `build.sh` и проверяется в CI.
  Тесты импортируют модули напрямую, без sed-извлечения функций.

### Added
- В быстром режиме появился выбор транспорта VLESS за CDN (`ws`, `xhttp`, `grpc`,
  `both`, `all`); раньше молча использовался только `ws`.
- `--uninstall` — удаление managed-компонентов (нода, Caddyfile, сертификаты,
  UFW-правила, env-файл) с защитой от опасных путей.
- `--dry-run` — показать план `--uninstall` без изменений.
- `--version` — вывод ревизии/тега из git.

## [0.1.0] — 2026-10-20

- Базовая версия: multi-protocol нода Remnawave, Caddy L4, VLESS Reality/XHTTP,
  Hysteria2, VLESS за CDN, авто-настройка панели, темы фасада, тесты и CI.
