#!/usr/bin/env bash
# selfcheck.sh — периодическая проверка работающей ноды multi-protocol.
#
# Проверяет то, что установщик проверяет только в момент установки:
#   * срок сертификатов в CERT_DIR (порог: <14 дней — предупреждение,
#     истёк/осталось <7 — ошибка);
#   * локальный TLS self-steal сайта (127.0.0.1:9443);
#   * доступность CDN-хоста и типичные ошибки Cloudflare 525/526/530
#     (обычно это не продлившийся origin-сертификат или Full (strict));
#   * слушатели 443/tcp, 443/udp, Node API и loopback-порты Xray;
#   * контейнер ноды remnanode: запущен ли он, сколько было перезапусков и тот
#     ли образ (docker inspect: State.Status, RestartCount и Config.Image против NODE_IMAGE);
#   * WARP (если включён): активность туннеля, правило fwmark, rp_filter,
#     свежесть хэндшейка;
#   * свободное место на /.
#
# Запуск:
#   bash selfcheck.sh                # читает /root/remnanode.env, если он есть
#   ENV_STORE=/path bash selfcheck.sh
#   bash selfcheck.sh --quiet        # печатать только проблемы
#   bash selfcheck.sh --notify-test  # проверить канал уведомлений
#
# Установщик ставит ежедневный systemd-таймер remnanode-selfcheck.timer
# (копия скрипта — /usr/local/bin/remnanode-selfcheck). При предупреждениях и
# ошибках скрипт шлёт уведомление, если в env заданы:
#   SELFCHECK_TELEGRAM_BOT_TOKEN + SELFCHECK_TELEGRAM_CHAT_ID — Telegram;
#   SELFCHECK_WEBHOOK_URL — POST JSON {"text": "..."} на webhook.
#
# Код возврата: 0 — всё в порядке, 1 — есть предупреждения, 2 — ошибки.
# Скрипт ничего не меняет: только чтение и сетевые probe.
set -uo pipefail

ENV_STORE="${ENV_STORE:-/root/remnanode.env}"
CERT_DIR="${CERT_DIR:-/etc/remna-certs}"
NODE_DIR="${NODE_DIR:-/opt/remnanode}"
SELF_STEAL_TLS_PORT="${SELF_STEAL_TLS_PORT:-9443}"
NODE_API_PORT="${NODE_API_PORT:-2222}"
WARP_IFACE="${WARP_IFACE:-warp}"
WARP_FWMARK="${WARP_FWMARK:-255}"
WARP_TABLE="${WARP_TABLE:-51820}"
WARN_DAYS=14
CRIT_DAYS=7
# Перезапуски контейнера: единичный рестарт после обновления — норма,
# частые — признак падения. Пороги: >=3 — предупреждение, >=10 — ошибка.
RESTART_WARN=3
RESTART_FAIL=10
NODE_CONTAINER="${NODE_CONTAINER:-remnanode}"
QUIET=0
WARNINGS=0
ERRORS=0
NOTIFY_TEST=0
ALERT_LINES=()

for arg in "$@"; do
  case "$arg" in
    --quiet|-q) QUIET=1 ;;
    --notify-test) NOTIFY_TEST=1 ;;
    -h|--help) awk 'NR>1 && /^set -/{exit} NR>1{sub(/^# ?/,""); print}' "$0"; exit 0 ;;
    *) printf 'Неизвестный аргумент: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

note() { (( QUIET )) || printf '   %s\n' "$*"; }
ok()   { (( QUIET )) || printf ' ✔ %s\n' "$*"; }
warn() { WARNINGS=$((WARNINGS + 1)); ALERT_LINES+=("WARN: $*"); printf ' ▲ %s\n' "$*" >&2; }
fail() { ERRORS=$((ERRORS + 1)); ALERT_LINES+=("FAIL: $*"); printf ' ✖ %s\n' "$*" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }

# --- Уведомления ------------------------------------------------------------
# Токены передаются curl через временный config-файл (-K), а не в argv: иначе
# они попали бы в ps и историю. Файл создаётся 0600 и удаляется сразу после.
notify_configured() {
  [[ -n "${SELFCHECK_TELEGRAM_BOT_TOKEN:-}" && -n "${SELFCHECK_TELEGRAM_CHAT_ID:-}" ]] \
    || [[ -n "${SELFCHECK_WEBHOOK_URL:-}" ]]
}

send_telegram() {
  local text="$1" cfg rc=0
  have curl || return 1
  cfg="$(mktemp)" || return 1
  ( umask 077
    printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$SELFCHECK_TELEGRAM_BOT_TOKEN" > "$cfg"
  ) || { rm -f -- "$cfg"; return 1; }
  curl -fsS --max-time 15 -K "$cfg" \
    --data-urlencode "chat_id=$SELFCHECK_TELEGRAM_CHAT_ID" \
    --data-urlencode "text=$text" >/dev/null 2>&1 || rc=1
  rm -f -- "$cfg"
  return "$rc"
}

send_webhook() {
  local text="$1" cfg payload esc rc=0
  have curl || return 1
  cfg="$(mktemp)" || return 1
  ( umask 077
    printf 'url = "%s"\n' "$SELFCHECK_WEBHOOK_URL" > "$cfg"
  ) || { rm -f -- "$cfg"; return 1; }
  if have jq; then
    payload="$(jq -n --arg t "$text" '{text: $t}')" || payload=""
  fi
  if [[ -z "${payload:-}" ]]; then
    esc="$(printf '%s' "$text" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk '{printf "%s\\n", $0}')"
    payload="$(printf '{"text":"%s"}' "$esc")"
  fi
  curl -fsS --max-time 15 -K "$cfg" -H 'Content-Type: application/json' \
    --data-binary "$payload" >/dev/null 2>&1 || rc=1
  rm -f -- "$cfg"
  return "$rc"
}

notify_send() {
  local text="$1" sent=0
  if [[ -n "${SELFCHECK_TELEGRAM_BOT_TOKEN:-}" && -n "${SELFCHECK_TELEGRAM_CHAT_ID:-}" ]]; then
    if send_telegram "$text"; then sent=1; else printf ' ⚠ Не удалось отправить уведомление в Telegram\n' >&2; fi
  fi
  if [[ -n "${SELFCHECK_WEBHOOK_URL:-}" ]]; then
    if send_webhook "$text"; then sent=1; else printf ' ⚠ Не удалось отправить уведомление на webhook\n' >&2; fi
  fi
  (( sent )) || return 1
  return 0
}

build_alert_text() {
  local host text line
  host="$(hostname 2>/dev/null || echo node)"
  text="$(printf 'Remnawave selfcheck %s: ошибок %d, предупреждений %d' "$host" "$ERRORS" "$WARNINGS")"
  if (( ${#ALERT_LINES[@]} > 0 )); then
    for line in "${ALERT_LINES[@]}"; do
      text+=$'\n'"$line"
    done
  fi
  printf '%s' "$text"
}

if [[ -r "$ENV_STORE" ]]; then
  # ENV_STORE — управляемый установщиком файл; альтернативный путь задаётся явно.
  # shellcheck disable=SC1090
  . "$ENV_STORE"
  note "Переменные загружены из $ENV_STORE"
else
  note "ENV_STORE $ENV_STORE не найден — использую значения по умолчанию/окружение"
fi

CERT_DIR="${CERT_DIR:-/etc/remna-certs}"
NODE_DIR="${NODE_DIR:-/opt/remnanode}"
NODE_API_PORT="${NODE_API_PORT:-2222}"
SELF_STEAL_TLS_PORT="${SELF_STEAL_TLS_PORT:-9443}"

if (( NOTIFY_TEST )); then
  if ! notify_configured; then
    printf ' ✖ Уведомления не настроены: задайте SELFCHECK_TELEGRAM_BOT_TOKEN и SELFCHECK_TELEGRAM_CHAT_ID или SELFCHECK_WEBHOOK_URL\n' >&2
    exit 2
  fi
  if notify_send "Remnawave selfcheck: тестовое уведомление с $(hostname 2>/dev/null || echo node)"; then
    printf ' ✔ Тестовое уведомление отправлено\n'
    exit 0
  fi
  printf ' ✖ Не удалось отправить тестовое уведомление\n' >&2
  exit 2
fi

printf '\n== Сертификаты (%s) ==\n' "$CERT_DIR"
if [[ -d "$CERT_DIR" ]]; then
  found=0
  while IFS= read -r crt; do
    found=1
    domain="$(basename "$(dirname "$crt")")"
    if ! end="$(openssl x509 -in "$crt" -noout -enddate 2>/dev/null | cut -d= -f2-)"; then
      fail "$domain: сертификат не читается ($crt)"
      continue
    fi
    end_epoch="$(LC_ALL=C date -d "$end" +%s 2>/dev/null || echo 0)"
    days=$(( (end_epoch - $(date +%s)) / 86400 ))
    if (( days < 0 )); then
      fail "$domain: сертификат истёк ($end)"
    elif (( days < CRIT_DAYS )); then
      fail "$domain: осталось ${days} дн. — срочно проверьте acme.sh --cron"
    elif (( days < WARN_DAYS )); then
      warn "$domain: осталось ${days} дн. — проверьте автопродление acme.sh"
    else
      ok "$domain: ${days} дн."
    fi
  done < <(find "$CERT_DIR" -mindepth 2 -maxdepth 2 -type f -name 'fullchain.pem' 2>/dev/null | sort)
  (( found )) || warn "в $CERT_DIR нет fullchain.pem — проверьте CERT_DIR"
else
  fail "каталог сертификатов $CERT_DIR не найден"
fi

printf '\n== Локальный self-steal TLS ==\n'
if [[ -n "${SELF_STEAL_HOST:-}" ]] && have openssl; then
  if out="$(timeout 10 openssl s_client -connect "127.0.0.1:$SELF_STEAL_TLS_PORT" \
      -servername "$SELF_STEAL_HOST" -verify_hostname "$SELF_STEAL_HOST" \
      -verify_return_error -brief </dev/null 2>&1)" \
      && grep -Eq 'CONNECTION ESTABLISHED|Protocol version:' <<<"$out"; then
    ok "127.0.0.1:$SELF_STEAL_TLS_PORT отвечает валидным TLS для $SELF_STEAL_HOST"
  else
    fail "TLS self-steal не прошёл: $(head -1 <<<"$out")"
  fi
else
  warn "SELF_STEAL_HOST не задан или openssl нет — проверка TLS пропущена"
fi

printf '\n== CDN origin ==\n'
cdn_on="${ENABLE_CDN:-n}"; cdn_on="${cdn_on,,}"
if [[ "$cdn_on" =~ ^(1|y|yes|true|on)$ && -n "${CDN_HOST:-}" ]] && have curl; then
  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "https://$CDN_HOST/" 2>/dev/null || echo 000)"
  case "$code" in
    525|526|530)
      fail "CDN $CDN_HOST вернул $code: проверьте origin-сертификат (DNS-01/продление) и SSL/TLS mode Full (strict)" ;;
    000)
      fail "CDN $CDN_HOST недоступен (таймаут/DNS/TLS)" ;;
    2??|3??)
      ok "CDN $CDN_HOST отвечает $code" ;;
    4??)
      warn "CDN $CDN_HOST отвечает $code — проверьте DNS-запись и CDN-домен" ;;
    *)
      warn "CDN $CDN_HOST отвечает $code — проверьте Cloudflare/origin" ;;
  esac
  if have openssl; then
    if out="$(timeout 10 openssl s_client -connect "127.0.0.1:${CDN_TLS_PORT:-9444}" \
        -servername "$CDN_HOST" -verify_hostname "$CDN_HOST" -verify_return_error -brief \
        </dev/null 2>&1)" \
        && grep -Eq 'CONNECTION ESTABLISHED|Protocol version:' <<<"$out"; then
      ok "origin 127.0.0.1:${CDN_TLS_PORT:-9444} отдаёт валидный TLS для $CDN_HOST"
    else
      fail "origin TLS для $CDN_HOST не прошёл — CDN вернёт 526"
    fi
  fi
else
  note "CDN выключен или CDN_HOST не задан — проверка пропущена"
fi

printf '\n== Слушатели ==\n'
if have ss; then
  for spec in "tcp:443" "udp:443" "tcp:$NODE_API_PORT" \
              "tcp:9443" "tcp:10443" "tcp:10444"; do
    proto="${spec%%:*}"; port="${spec##*:}"
    if [[ "$proto" == tcp ]]; then
      if ss -H -lnt "sport = :$port" 2>/dev/null | grep -q .; then
        ok "TCP/$port слушает"
      else
        fail "TCP/$port не слушает"
      fi
    else
      if ss -H -lnu "sport = :$port" 2>/dev/null | grep -q .; then
        ok "UDP/$port слушает"
      else
        fail "UDP/$port не слушает (Hysteria2?)"
      fi
    fi
  done
else
  warn "ss не установлен — проверка слушателей пропущена"
fi

printf '\n== Контейнер ноды (%s) ==\n' "$NODE_CONTAINER"
if ! have docker; then
  warn "docker не установлен — проверка контейнера $NODE_CONTAINER пропущена"
else
  inspect_out=""; inspect_rc=0
  inspect_out="$(timeout 10 docker inspect -f '{{.State.Status}} {{.RestartCount}} {{.Config.Image}}' "$NODE_CONTAINER" 2>&1)" \
    || inspect_rc=$?
  if (( inspect_rc != 0 )); then
    if [[ "${inspect_out,,}" == *"no such"* ]]; then
      fail "контейнер $NODE_CONTAINER не найден — проверьте: docker ps -a"
    else
      fail "docker inspect $NODE_CONTAINER завершился с ошибкой ($inspect_rc): ${inspect_out%%$'\n'*}"
    fi
  else
    state=""; restarts=""; image_ref=""
    read -r state restarts image_ref <<< "$inspect_out"
    if [[ "$state" == running ]]; then
      ok "контейнер $NODE_CONTAINER запущен"
    else
      fail "контейнер $NODE_CONTAINER не запущен (статус: ${state:-неизвестен}) — docker logs $NODE_CONTAINER"
    fi
    if [[ "$restarts" =~ ^[0-9]+$ ]]; then
      if (( restarts >= RESTART_FAIL )); then
        fail "контейнер $NODE_CONTAINER перезапускался $restarts раз — проверьте docker logs $NODE_CONTAINER"
      elif (( restarts >= RESTART_WARN )); then
        warn "контейнер $NODE_CONTAINER перезапускался $restarts раз — проверьте docker logs $NODE_CONTAINER"
      else
        ok "перезапусков контейнера $NODE_CONTAINER: $restarts"
      fi
    else
      warn "не удалось прочитать число перезапусков контейнера $NODE_CONTAINER (вывод: $inspect_out)"
    fi
    if [[ -n "${NODE_IMAGE:-}" && -n "$image_ref" ]]; then
      if [[ "$image_ref" == "$NODE_IMAGE" ]]; then
        ok "образ контейнера $NODE_CONTAINER совпадает с NODE_IMAGE ($image_ref)"
      else
        warn "контейнер $NODE_CONTAINER запущен с образом $image_ref, а NODE_IMAGE=$NODE_IMAGE — обновите: docker compose -f $NODE_DIR/docker-compose.yml pull && docker compose up -d"
      fi
    fi
  fi
fi

printf '\n== WARP (исходящий туннель) ==\n'
warp_on="${ENABLE_WARP:-n}"; warp_on="${warp_on,,}"
if [[ "$warp_on" =~ ^(1|y|yes|true|on)$ ]] && have systemctl; then
  iface="${WARP_IFACE:-warp}"
  mark="${WARP_FWMARK:-255}"
  table="${WARP_TABLE:-51820}"
  if systemctl is-active --quiet "wg-quick@$iface" 2>/dev/null; then
    ok "туннель $iface активен"
  else
    fail "wg-quick@$iface не активен — AI-сервисы пойдут с реального IP (remnawave-warp start)"
  fi
  # Пропажа правила — самая коварная поломка: туннель «активен», хэндшейк
  # свежий, а помеченные пакеты Xray уходят мимо него.
  if have ip && ip rule show 2>/dev/null \
      | grep -q "fwmark 0x$(printf '%x' "$mark") lookup ${table}"; then
    ok "правило fwmark $mark → table $table на месте"
  else
    fail "нет правила fwmark $mark → table $table (трафик Xray идёт мимо WARP)"
  fi
  rp_all="$(cat /proc/sys/net/ipv4/conf/all/rp_filter 2>/dev/null || echo 0)"
  if [[ "$rp_all" == 1 ]]; then
    fail "rp_filter=1 (strict): обратный трафик туннеля будет теряться"
  else
    ok "rp_filter=${rp_all:-?} (обратный трафик проходит)"
  fi
  if have wg; then
    hs="$(wg show "$iface" latest-handshakes 2>/dev/null | awk '{print $2}' | head -1)"
    if [[ "$hs" =~ ^[0-9]+$ ]] && (( hs > 0 )); then
      age=$(( $(date +%s) - hs ))
      if (( age > 180 )); then
        warn "хэндшейк $age s назад — watchdog переключит endpoint (remnawave-warp log)"
      else
        ok "хэндшейк ${age}s назад"
      fi
    else
      fail "хэндшейка нет — endpoint заблокирован или туннель не поднялся"
    fi
  fi
elif [[ "$warp_on" =~ ^(1|y|yes|true|on)$ ]]; then
  warn "systemctl нет — проверка WARP пропущена"
else
  note "WARP выключен (ENABLE_WARP=n) — проверка пропущена"
fi

printf '\n== Диск ==\n'
if have df; then
  use="$(df -P / | awk 'NR==2{gsub(/%/,"",$5); print $5}')"
  avail="$(df -Ph / | awk 'NR==2{print $4}')"
  if [[ "$use" =~ ^[0-9]+$ ]] && (( use >= 90 )); then
    fail "занято ${use}% на / (свободно $avail) — проверьте логи и docker system df"
  elif [[ "$use" =~ ^[0-9]+$ ]] && (( use >= 80 )); then
    warn "занято ${use}% на / (свободно $avail)"
  else
    ok "занято ${use}% на / (свободно $avail)"
  fi
else
  warn "df не установлен — проверка диска пропущена"
fi

printf '\n== Итог ==\n'
if (( ERRORS > 0 )); then
  printf ' ✖ ошибок: %d, предупреждений: %d\n' "$ERRORS" "$WARNINGS"
elif (( WARNINGS > 0 )); then
  printf ' ▲ предупреждений: %d\n' "$WARNINGS"
else
  printf ' ✔ всё в порядке\n'
  exit 0
fi
if notify_configured; then notify_send "$(build_alert_text)" || true; fi
if (( ERRORS > 0 )); then exit 2; fi
exit 1
