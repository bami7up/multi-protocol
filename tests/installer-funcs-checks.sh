#!/usr/bin/env bash
# Юнит-проверки функций установщика.
# Функции импортируются из lib/*.sh (без sed-извлечения), чтобы регрессия
# (например, «висячие» одинарные двоеточия в is_ipv6 или отвергание punycode
# TLD в is_fqdn) ломала CI, а не сервер пользователя.
# shellcheck disable=SC2030,SC2031
set -Eeuo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="$SRC/remnanode-setup.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { printf '✖ %s\n' "$*" >&2; exit 1; }

[[ -r "$SETUP" ]] || fail "не найден $SETUP"

# Источник истины — lib/*.sh. Тесты не извлекают функции sed-ом.
for f in "$SRC"/lib/*.sh; do
  [[ "$(basename "$f")" == "90-main.sh" ]] && continue
  # shellcheck source=/dev/null
  . "$f"
done

# Стабы окружения: функции lib используют их во время тестов.
ok()   { printf '✔ %s\n' "$*"; }
log()  { :; }
warn() { :; }
note() { :; }
die()  {
  if [[ -n "${CF_CURL_CFG:-}" && -f "$CF_CURL_CFG" ]]; then rm -f "$CF_CURL_CFG"; fi
  printf 'die: %s\n' "$*" >&2
  exit 1
}
have() { return 0; }
# shellcheck disable=SC2317
sleep() { :; }
dig()  { printf '%s\n' "${SERVER_IP:-}"; }
ok "lib/ загружен: функции валидации, Cloudflare, шаблоны, панель, Caddy и сертификаты"

(( ${#CF_HOST_ADJ[@]} >= 16 && ${#CF_HOST_NOUN[@]} >= 16 )) \
  || fail "словари генератора слишком малы: ${#CF_HOST_ADJ[@]}/${#CF_HOST_NOUN[@]}"
ok "словари генератора хостов загружены (${#CF_HOST_ADJ[@]} прилагательных, ${#CF_HOST_NOUN[@]} существительных)"

expect_valid()   { if ! "$@"; then fail "должно быть валидно: $*"; fi; }
expect_invalid() { if "$@"; then fail "должно быть невалидно: $*"; fi; }

# --- is_ipv4 ---
expect_valid   is_ipv4 '1.2.3.4'
expect_valid   is_ipv4 '10.0.0.1'
expect_valid   is_ipv4 '255.255.255.255'
expect_invalid is_ipv4 '256.1.1.1'
expect_invalid is_ipv4 '1.2.3'
expect_invalid is_ipv4 '1.2.3.4.5'
expect_invalid is_ipv4 'a.b.c.d'
expect_invalid is_ipv4 ''
expect_invalid is_ipv4 '1.2.3.4 '
ok "is_ipv4"

# --- is_ipv6: висячие одинарные двоеточия (регрессия P2-3) ---
expect_valid   is_ipv6 '2001:db8::1'
expect_valid   is_ipv6 '::1'
expect_valid   is_ipv6 '::'
expect_valid   is_ipv6 'fe80::'
expect_valid   is_ipv6 '1::'
expect_valid   is_ipv6 '2001:0db8:0000:0000:0000:0000:0000:0001'
expect_valid   is_ipv6 '::ffff:abcd'
expect_invalid is_ipv6 ':1:2:3:4:5:6:7'
expect_invalid is_ipv6 '1:2:3:4:5:6:7:'
expect_invalid is_ipv6 '1:2:3:4:5:6:7'
expect_invalid is_ipv6 '1:2:3:4:5:6:7:8:9'
expect_invalid is_ipv6 '1::2::3'
expect_invalid is_ipv6 '12345::1'
expect_invalid is_ipv6 'gggg::1'
expect_invalid is_ipv6 ':::'
expect_invalid is_ipv6 '1.2.3.4'
expect_invalid is_ipv6 ''
ok "is_ipv6"

# --- is_private_ipv4: сервер за NAT должен быть предупреждён (P3-4) ---
expect_valid   is_private_ipv4 '10.0.0.1'
expect_valid   is_private_ipv4 '10.255.255.255'
expect_valid   is_private_ipv4 '192.168.1.1'
expect_valid   is_private_ipv4 '172.16.0.1'
expect_valid   is_private_ipv4 '172.31.255.255'
expect_valid   is_private_ipv4 '127.0.0.1'
expect_valid   is_private_ipv4 '169.254.1.1'
expect_valid   is_private_ipv4 '0.0.0.0'
expect_valid   is_private_ipv4 '100.64.0.1'
expect_valid   is_private_ipv4 '100.127.255.255'
expect_invalid is_private_ipv4 '8.8.8.8'
expect_invalid is_private_ipv4 '11.0.0.1'
expect_invalid is_private_ipv4 '172.15.255.255'
expect_invalid is_private_ipv4 '172.32.0.1'
expect_invalid is_private_ipv4 '100.63.0.1'
expect_invalid is_private_ipv4 '100.128.0.1'
expect_invalid is_private_ipv4 '192.169.0.1'
expect_invalid is_private_ipv4 ''
ok "is_private_ipv4"

# --- is_private_ipv6: http:// до локальной панели ---
expect_valid   is_private_ipv6 '::1'
expect_valid   is_private_ipv6 'fe80::1'
expect_valid   is_private_ipv6 'fd00::1'
expect_invalid is_private_ipv6 '2001:db8::1'
expect_invalid is_private_ipv6 ''
ok "is_private_ipv6"

# --- is_safe_path: CERT_DIR подставляется в Caddyfile ---
expect_valid   is_safe_path '/etc/remna-certs'
expect_valid   is_safe_path '/opt/my certs'
expect_invalid is_safe_path 'relative/path'
expect_invalid is_safe_path '/etc/foo"bar'
expect_invalid is_safe_path $'/etc/foo\nbar'
expect_invalid is_safe_path '/etc/foo\\bar'
ok "is_safe_path"

# --- is_safe_remove_path: --uninstall не должен удалять / или /etc ---
expect_valid   is_safe_remove_path '/opt/remnanode'
expect_valid   is_safe_remove_path '/etc/remna-certs'
expect_valid   is_safe_remove_path '/root/remnanode.env'
expect_invalid is_safe_remove_path '/'
expect_invalid is_safe_remove_path '/etc'
expect_invalid is_safe_remove_path '/opt'
expect_invalid is_safe_remove_path '/opt/../etc'
expect_invalid is_safe_remove_path 'relative/path'
ok "is_safe_remove_path"

# --- is_fqdn, включая punycode TLD (регрессия P2-8) ---
expect_valid   is_fqdn 'example.com'
expect_valid   is_fqdn 'usa1.example.co.uk'
expect_valid   is_fqdn 'sub-domain.example.com'
expect_valid   is_fqdn 'example.xn--p1ai'
expect_valid   is_fqdn 'example.com.'
expect_invalid is_fqdn 'example'
expect_invalid is_fqdn 'example.123'
expect_invalid is_fqdn '-bad.example.com'
expect_invalid is_fqdn 'bad-.example.com'
expect_invalid is_fqdn 'bad..example.com'
expect_invalid is_fqdn ''
expect_invalid is_fqdn "$(printf 'a%.0s' {1..64}).example.com"
ok "is_fqdn"

# --- is_safe_xhttp_path ---
expect_valid   is_safe_xhttp_path '/api/v3/sync/r1'
expect_valid   is_safe_xhttp_path '/'
expect_invalid is_safe_xhttp_path 'api/v3'
expect_invalid is_safe_xhttp_path '/path?x=1'
expect_invalid is_safe_xhttp_path ''
expect_invalid is_safe_xhttp_path "$(printf '/a%.0s' {1..1100})"
ok "is_safe_xhttp_path"

# --- Cloudflare: генератор осмысленных случайных хостов (P5-фича) ---
for _ in $(seq 1 60); do
  idx="$(cf_rand_index 7)" || fail "cf_rand_index 7 отказался"
  [[ "$idx" =~ ^[0-6]$ ]] || fail "cf_rand_index 7 выдал $idx"
done
if cf_rand_index 0 >/dev/null 2>&1; then fail "cf_rand_index 0 должен отказаться"; fi
if cf_rand_index abc >/dev/null 2>&1; then fail "cf_rand_index abc должен отказаться"; fi
ok "cf_rand_index"

mapfile -t gen_hosts < <(cf_make_hosts example.com)
(( ${#gen_hosts[@]} == 2 )) || fail "cf_make_hosts выдал ${#gen_hosts[@]} строк вместо 2"
h1="${gen_hosts[0]}"; h2="${gen_hosts[1]}"
[[ "$h1" =~ ^[a-z]+-[a-z]+\.example\.com$ ]] || fail "хост 1 неверного формата: $h1"
[[ "$h2" =~ ^[a-z]+-[a-z]+\.example\.com$ ]] || fail "хост 2 неверного формата: $h2"
[[ "$h1" != "$h2" ]] || fail "хосты совпадают: $h1"
is_fqdn "$h1" || fail "хост 1 не проходит is_fqdn: $h1"
is_fqdn "$h2" || fail "хост 2 не проходит is_fqdn: $h2"
a1="${h1%%-*}"; rest="${h1#*-}"; n1="${rest%%.*}"
a2="${h2%%-*}"; rest="${h2#*-}"; n2="${rest%%.*}"
[[ "$a1" != "$a2" ]] || fail "прилагательные повторяются: $a1"
[[ "$n1" != "$n2" ]] || fail "существительные повторяются: $n1"
in_list() { local w="$1" x; shift; for x in "$@"; do if [[ "$x" == "$w" ]]; then return 0; fi; done; return 1; }
in_list "$a1" "${CF_HOST_ADJ[@]}"  || fail "слово '$a1' не из словаря прилагательных"
in_list "$a2" "${CF_HOST_ADJ[@]}"  || fail "слово '$a2' не из словаря прилагательных"
in_list "$n1" "${CF_HOST_NOUN[@]}" || fail "слово '$n1' не из словаря существительных"
in_list "$n2" "${CF_HOST_NOUN[@]}" || fail "слово '$n2' не из словаря существительных"
ok "cf_make_hosts: два непохожих валидных хоста ($h1 / $h2)"

# cf_valid_saved_host: повторный запуск переиспользует хосты только из
# текущего BASE_DOMAIN (при смене домена старые имена не годятся).
expect_valid   cf_valid_saved_host 'quiet-otter.example.com' 'example.com'
expect_valid   cf_valid_saved_host 'a.b.example.com' 'example.com'
expect_invalid cf_valid_saved_host 'quiet-otter.other.com' 'example.com'
expect_invalid cf_valid_saved_host 'quiet-otter' 'example.com'
expect_invalid cf_valid_saved_host '' 'example.com'
expect_invalid cf_valid_saved_host 'quiet-otter.example.com' ''
ok "cf_valid_saved_host"

# --- Cloudflare: оркестровка cf_setup_hosts на моках API (без сети) ---
# Функции cf_* уже загружены из lib/; curl/выход подменяются ниже.
CF_MOCK_LOG="$WORK/cf-mock.log"
CF_MOCK_ZONE_FOUND=1
CF_MOCK_ZONE_NAME=example.com
CF_MOCK_ZONE_ERROR=0
CF_MOCK_ALL_TAKEN=0
CF_MOCK_COLLIDE_ONCE=0
CF_MOCK_SAVED_TAKEN=0

cf_api() { # мок Cloudflare API: пишет журнал вызовов, отдаёт канонические ответы
  local method="$1" path="$2" body="${3:-}"
  printf '%s %s %s\n' "$method" "$path" "$body" >> "$CF_MOCK_LOG"
  if [[ "$method" == GET && "$path" == /zones?name=* ]]; then
    if [[ "$CF_MOCK_ZONE_ERROR" == 1 ]]; then
      printf '{"success":false,"errors":[{"message":"мок: нет прав"}]}'
    elif [[ "$CF_MOCK_ZONE_FOUND" == 1 && "$path" == "/zones?name=${CF_MOCK_ZONE_NAME:-example.com}&status=active" ]]; then
      printf '{"success":true,"result":[{"id":"zone123"}]}'
    else
      printf '{"success":true,"result":[]}'
    fi
    return 0
  fi
  if [[ "$method" == GET && "$path" == /zones/zone123/dns_records* ]]; then
    if [[ "$CF_MOCK_ALL_TAKEN" == 1 ]]; then
      printf '{"success":true,"result":[{"id":"taken"}]}'
      return 0
    fi
    if [[ "$CF_MOCK_COLLIDE_ONCE" == 1 && ! -f "$WORK/cf-mock-collided" ]]; then
      : > "$WORK/cf-mock-collided"
      printf '{"success":true,"result":[{"id":"taken"}]}'
      return 0
    fi
    if [[ "$CF_MOCK_SAVED_TAKEN" == 1 && "$path" == *name=quiet-otter.example.com* ]]; then
      printf '{"success":true,"result":[{"id":"old-rec"}]}'
      return 0
    fi
    printf '{"success":true,"result":[]}'
    return 0
  fi
  if [[ "$method" == POST || "$method" == PUT ]]; then
    printf '{"success":true,"result":{"id":"new-rec"}}'
    return 0
  fi
  printf '{"success":false,"errors":[{"message":"мок: неожиданный вызов %s %s"}]}' "$method" "$path"
}

# Быстрая автоустановка должна отличать неверный токен от отсутствующей зоны,
# чтобы повторно запросить соответственно токен или домен. Проверяем cleanup.
CF_MOCK_ZONE_FOUND=1
CF_MOCK_ZONE_ERROR=0
BASE_DOMAIN=example.com
CLOUDFLARE_API_TOKEN=mock-token-123
CF_CURL_CFG=""
cf_check_token_zone || fail "cf_check_token_zone: валидный токен/зона не прошли проверку"
[[ -z "$CF_CURL_CFG" ]] || fail "cf_check_token_zone: временный файл токена не удалён"
CF_MOCK_ZONE_ERROR=1
if cf_check_token_zone; then fail "cf_check_token_zone: принял ответ API с ошибкой"; else [[ "$?" == 1 ]] || fail "ошибка API должна давать статус 1"; fi
CF_MOCK_ZONE_ERROR=0
CF_MOCK_ZONE_FOUND=0
if cf_check_token_zone; then fail "cf_check_token_zone: принял отсутствующую зону"; else [[ "$?" == 2 ]] || fail "отсутствующая зона должна давать статус 2"; fi
CF_MOCK_ZONE_FOUND=1
ok "cf_check_token_zone: успех, ошибка токена/API и отсутствующая зона различаются"

# Переменные «окружения установщика»: их читает извлечённая cf_setup_hosts.
export BASE_DOMAIN=example.com
export SERVER_IP=203.0.113.10
export CLOUDFLARE_API_TOKEN=mock-token-123

# Случай 1: свежая генерация. Первая попадание имени занята — должен поменять
# имя, и создаться ровно две DNS-only записи с текущим IP.
unset VLESS_HOST HY_HOST
: > "$CF_MOCK_LOG"
rm -f "$WORK/cf-mock-collided"
CF_MOCK_ZONE_FOUND=1 CF_MOCK_ZONE_ERROR=0 CF_MOCK_ALL_TAKEN=0
CF_MOCK_COLLIDE_ONCE=1 CF_MOCK_SAVED_TAKEN=0
cf_setup_hosts
[[ "$VLESS_HOST" =~ ^[a-z]+-[a-z]+\.example\.com$ ]] || fail "сгенерированный VLESS_HOST неверного формата: ${VLESS_HOST:-пусто}"
[[ "$HY_HOST" =~ ^[a-z]+-[a-z]+\.example\.com$ ]] || fail "сгенерированный HY_HOST неверного формата: ${HY_HOST:-пусто}"
[[ "$VLESS_HOST" != "$HY_HOST" ]] || fail "генератор выдал одинаковые хосты: $VLESS_HOST"
[[ "$(grep -c '^POST ' "$CF_MOCK_LOG")" == 2 ]] || fail "ожидалось два POST (создание), получено: $(grep -c '^POST ' "$CF_MOCK_LOG")"
grep -q '"proxied":false' "$CF_MOCK_LOG" || fail "запись создаётся не в режиме DNS-only"
grep -qF "$SERVER_IP" "$CF_MOCK_LOG" || fail "в записи не текущий IP ноды"
[[ -f "$WORK/cf-mock-collided" ]] || fail "перебор занятого имени не срабатывал"
[[ -z "$CF_CURL_CFG" ]] || fail "CF_CURL_CFG не очищен после успешной работы"
ok "cf_setup_hosts: свежая генерация, обход занятого имени, две DNS-only записи"

# Случай 2: сохранённые хосты переиспользуются, чужая генерация не нужна —
# существующая запись обновляется (PUT), вторая создаётся (POST).
VLESS_HOST=quiet-otter.example.com
HY_HOST=brisk-lantern.example.com
: > "$CF_MOCK_LOG"
rm -f "$WORK/cf-mock-collided"
CF_MOCK_COLLIDE_ONCE=0 CF_MOCK_SAVED_TAKEN=1
cf_setup_hosts
[[ "$VLESS_HOST" == quiet-otter.example.com ]] || fail "сохранённый хост затёрся: $VLESS_HOST"
grep -q '^PUT /zones/zone123/dns_records/old-rec ' "$CF_MOCK_LOG" || fail "существующая запись не обновилась (нет PUT)"
grep -q '^POST ' "$CF_MOCK_LOG" || fail "вторая запись не создалась (нет POST)"
[[ "$(grep -c '^GET /zones/zone123/dns_records' "$CF_MOCK_LOG")" == 2 ]] \
  || fail "с сохранёнными хостами лишние проверки занятости (генерация не должна вызываться)"
ok "cf_setup_hosts: сохранённые хосты переиспользованы, записи обновлены"

# Случай 3: зона не найдена токеном → понятная остановка.
CF_MOCK_ZONE_FOUND=0
if ( cf_setup_hosts ) 2>"$WORK/cf-err-zone"; then
  fail "отсутствие зоны не остановило установку"
fi
grep -q 'не видит зону example.com' "$WORK/cf-err-zone" \
  || fail "нет понятной ошибки про зону: $(cat "$WORK/cf-err-zone")"
CF_MOCK_ZONE_FOUND=1
ok "cf_setup_hosts: ненайденная зона → die с правами/CLOUDFLARE_ZONE в подсказке"

# Случай 4: ошибка API (нет прав) → сообщение самой ошибки доходит до пользователя.
CF_MOCK_ZONE_ERROR=1
if ( cf_setup_hosts ) 2>"$WORK/cf-err-api"; then
  fail "ошибка API не остановила установку"
fi
grep -qF 'Cloudflare API (зоны): мок: нет прав' "$WORK/cf-err-api" \
  || fail "сообщение ошибки API потерялось: $(cat "$WORK/cf-err-api")"
CF_MOCK_ZONE_ERROR=0
ok "cf_setup_hosts: ошибка API доходит до пользователя"

# Случай 5: все имена заняты → перебор исчерпан с явной ошибкой.
unset VLESS_HOST HY_HOST
CF_MOCK_ALL_TAKEN=1
if ( cf_setup_hosts ) 2>"$WORK/cf-err-taken"; then
  fail "исчерпание перебора имён не остановило установку"
fi
grep -q 'Не удалось подобрать свободные' "$WORK/cf-err-taken" \
  || fail "нет ошибки исчерпания перебора: $(cat "$WORK/cf-err-taken")"
CF_MOCK_ALL_TAKEN=0
ok "cf_setup_hosts: занятая зона → явная ошибка после 5 попыток"

# Случай 6: запись CDN-хоста создаётся проксируемой (оранжевое облако) — иначе
# трафик не пошёл бы через CDN, а постучался прямо в ноду.
: > "$CF_MOCK_LOG"
cf_curl_cfg_init
cf_upsert_a zone123 cdn.example.com proxied
grep -q '"proxied":true' "$CF_MOCK_LOG" || fail "запись CDN-хоста создаётся без proxied:true"
grep -qF 'cdn.example.com' "$CF_MOCK_LOG" || fail "в записи нет CDN-хоста"
rm -f "$CF_CURL_CFG"
CF_CURL_CFG=""
ok "cf_upsert_a: CDN-хост создаётся проксируемым (proxied=on)"

# Случай 7 (регрессия «не создаёт домен для CDN»): cf_setup_hosts не
# вызывался (CF_MODE=n, хосты VLESS/Hysteria2 созданы вручную), токен
# задан только ради CDN. Проксируемая запись обязана создаться, а зона —
# найтись перебором суффиксов CDN-хоста.
export CDN_HOST=cdn.example.com
export CF_ZONE_ID="" CF_ZONE_NAME="" CDN_DNS_MANAGED=""
CF_MOCK_ZONE_FOUND=1 CF_MOCK_ZONE_ERROR=0 CF_MOCK_ALL_TAKEN=0
CF_MOCK_COLLIDE_ONCE=0 CF_MOCK_SAVED_TAKEN=0 CF_MOCK_ZONE_NAME=example.com
: > "$CF_MOCK_LOG"
cf_setup_cdn_host
[[ "$CDN_DNS_MANAGED" == cloudflare ]] || fail "CDN-запись без CF_MODE не помечена созданной (CDN_DNS_MANAGED=$CDN_DNS_MANAGED)"
[[ "$(grep -c '^POST ' "$CF_MOCK_LOG")" == 1 ]] || fail "ожидался ровно один POST (CDN-запись), журнал: $(cat "$CF_MOCK_LOG")"
grep -q '"proxied":true' "$CF_MOCK_LOG" || fail "CDN-запись без CF_MODE создаётся без proxied:true"
grep -q '^GET /zones?name=example.com&status=active' "$CF_MOCK_LOG" \
  || fail "зона CDN-хоста не искалась суффиксами, журнал: $(cat "$CF_MOCK_LOG")"
[[ -z "$CF_CURL_CFG" ]] || fail "CF_CURL_CFG не очищен после cf_setup_cdn_host"
ok "cf_setup_cdn_host: запись создаётся без CF_MODE, зона найдена суффиксами хоста"

# Случай 8: зона, уже найденная cf_setup_hosts, переиспользуется —
# повторных запросов /zones не нужно.
CF_ZONE_ID=zone123 CF_ZONE_NAME=example.com
: > "$CF_MOCK_LOG"
cf_setup_cdn_host
[[ "$CDN_DNS_MANAGED" == cloudflare ]] || fail "переиспользование зоны не помечено созданной записью"
if grep -q '^GET /zones?' "$CF_MOCK_LOG"; then
  fail "при готовой зоне выполнен лишний поиск /zones: $(cat "$CF_MOCK_LOG")"
fi
[[ "$(grep -c '^POST ' "$CF_MOCK_LOG")" == 1 ]] || fail "при готовой зоне запись CDN не создалась: $(cat "$CF_MOCK_LOG")"
ok "cf_setup_cdn_host: зона cf_setup_hosts переиспользуется без поиска"

# Случай 9: CDN-хост в другой зоне, чем BASE_DOMAIN: готовая зона не
# подходит, нужна своя — запись должна уйти в зону CDN-хоста.
CDN_HOST=cdn.other.org CF_MOCK_ZONE_NAME=other.org
: > "$CF_MOCK_LOG"
cf_setup_cdn_host
[[ "$CDN_DNS_MANAGED" == cloudflare ]] || fail "CDN-хост в чужой зоне не помечен созданным"
grep -q '^GET /zones?name=other.org&status=active' "$CF_MOCK_LOG" \
  || fail "зона CDN-хоста other.org не искалась: $(cat "$CF_MOCK_LOG")"
grep -qF 'cdn.other.org' "$CF_MOCK_LOG" || fail "в запросах нет CDN-хоста другой зоны"
CDN_HOST=cdn.example.com CF_MOCK_ZONE_NAME=example.com
ok "cf_setup_cdn_host: CDN-хост в другой зоне получает свою зону"

# Случай 10: токен зону CDN-хоста не видит → установка не падает, но
# результат честно manual (пользователь увидит действие в сводке),
# а не тишина, как раньше.
CF_ZONE_ID="" CF_ZONE_NAME="" CF_MOCK_ZONE_FOUND=0
: > "$CF_MOCK_LOG"
cf_setup_cdn_host
[[ "$CDN_DNS_MANAGED" == manual ]] || fail "невидимая зона не помечена manual (получено: $CDN_DNS_MANAGED)"
[[ "$(grep -c '^POST ' "$CF_MOCK_LOG")" == 0 ]] \
  || fail "при невидимой зоне запись всё равно создавалась"
CF_MOCK_ZONE_FOUND=1
ok "cf_setup_cdn_host: невидимая токеном зона → manual без записи"

# Случай 11: явный --no-cloudflare → ни одного вызова API, запись manual.
export CF_MODE_SETTING=0
: > "$CF_MOCK_LOG"
cf_setup_cdn_host
[[ "$CDN_DNS_MANAGED" == manual ]] || fail "--no-cloudflare не помечен manual"
[[ ! -s "$CF_MOCK_LOG" ]] || fail "--no-cloudflare всё равно ходил в API: $(cat "$CF_MOCK_LOG")"
unset CF_MODE_SETTING
ok "cf_setup_cdn_host: --no-cloudflare не трогает Cloudflare API"

# Мастер обязан предлагать уникальный CDN-домен для каждой ноды сам
# (cdn-<6 hex>.<базовый домен> — без коллизии между несколькими нодами на домене).
cdn_gen_1="$(gen_cdn_host "example.com")"
cdn_gen_2="$(gen_cdn_host "example.com")"
[[ "$cdn_gen_1" =~ ^cdn-[0-9a-f]{6}\.example\.com$ ]] \
  || fail "gen_cdn_host вернул неожиданный формат: $cdn_gen_1"
[[ "$cdn_gen_1" != "$cdn_gen_2" ]] \
  || fail "gen_cdn_host сгенерировал одинаковый домен дважды подряд: $cdn_gen_1"
# shellcheck disable=SC2016
grep -qF 'gen_cdn_host "${BASE_DOMAIN:-}"' "$SRC/lib/15-wizard.sh" \
  || fail "мастер не предлагает уникальный CDN-домен через gen_cdn_host"
ok "CDN_HOST: по умолчанию генерируется уникальный cdn-<hex6>.<BASE_DOMAIN> на каждую ноду"

# --- Быстрый режим: нормализация вводов и случайные значения ---------------
# Домен и URL панели люди вставляют «как из браузера»: со схемой, слэшем в
# конце, в верхнем регистре. Мастер обязан приводить это к рабочему виду,
# а не умирать с непонятной ошибкой Cloudflare/панели.
[[ "$(normalize_domain_input 'https://Example.COM/')" == "example.com" ]] \
  || fail "normalize_domain_input: https://Example.COM/ не приведён к example.com"
[[ "$(normalize_domain_input 'example.com.')" == "example.com" ]] \
  || fail "normalize_domain_input: хвостовая точка не срезана"
[[ "$(normalize_domain_input 'www.example.com/path')" == "example.com" ]] \
  || fail "normalize_domain_input: www и путь не срезаны"
[[ "$(normalize_panel_url 'panel.example.com')" == "https://panel.example.com" ]] \
  || fail "normalize_panel_url: без схемы должен добавляться https://"
[[ "$(normalize_panel_url 'https://panel.example.com/')" == "https://panel.example.com" ]] \
  || fail "normalize_panel_url: хвостовой слэш не срезан"
[[ "$(normalize_panel_url 'http://127.0.0.1:3000/')" == "http://127.0.0.1:3000" ]] \
  || fail "normalize_panel_url: http для localhost/private должен сохраняться"
[[ "$(normalize_panel_url 'HTTPS://panel.example.com')" == "https://panel.example.com" ]] \
  || fail "normalize_panel_url: схема в верхнем регистре не нормализуется"
if normalize_panel_url 'http://panel.example.com' >/dev/null; then
  fail "normalize_panel_url: публичный http:// принят (токен ушёл бы открыто)"
fi
if normalize_panel_url 'ftp://panel.example.com' >/dev/null; then
  fail "normalize_panel_url: чужая схема принята"
fi
if normalize_panel_url 'https://panel.example.com/login' >/dev/null; then
  fail "normalize_panel_url: URL с путём принят"
fi
if normalize_panel_url 'https://panel.example.com:99999' >/dev/null; then
  fail "normalize_panel_url: порт вне диапазона принят"
fi
if normalize_panel_url 'https://panel.example.com:' >/dev/null; then
  fail "normalize_panel_url: пустой порт принят"
fi
if normalize_panel_url 'https://' >/dev/null; then
  fail "normalize_panel_url: пустой хост принят"
fi
[[ "$(panel_url_host 'https://panel.example.com:8443')" == "panel.example.com" ]] \
  || fail "panel_url_host: порт не срезан"
ok "нормализация домена и URL панели (https:// добавляется, слэш/путь срезаются)"

# IP панели по её домену: dig подменён стабом выше (отвечает SERVER_IP).
[[ "$(resolve_ipv4_host '203.0.113.7')" == "203.0.113.7" ]] \
  || fail "resolve_ipv4_host: готовый IPv4 должен возвращаться как есть"
[[ "$(resolve_ipv4_host 'panel.example.com')" == "$SERVER_IP" ]] \
  || fail "resolve_ipv4_host: A-запись домена панели не определилась"
ok "resolve_ipv4_host: IP панели определяется по её домену"

# Случайные значения быстрого режима: формат и диапазон, а не конкретные числа.
hex8="$(random_hex 8)"
[[ "$hex8" =~ ^[0-9a-f]{8}$ ]] || fail "random_hex 8 выдал «$hex8»"
rand_path="$(gen_random_api_path /api/v3/sync)"
[[ "$rand_path" =~ ^/api/v3/sync/[0-9a-f]{8}$ ]] || fail "gen_random_api_path выдал «$rand_path»"
is_safe_xhttp_path "$rand_path" || fail "случайный путь не проходит is_safe_xhttp_path: $rand_path"
for _ in $(seq 1 30); do
  rand_port="$(random_node_port)"
  [[ "$rand_port" =~ ^[0-9]+$ ]] || fail "random_node_port выдал «$rand_port»"
  (( rand_port >= 11000 && rand_port <= 59999 )) \
    || fail "случайный порт вне безопасного диапазона: $rand_port"
  case "$rand_port" in
    10443|10444|10446|10447|10448|9443|9444) fail "случайный порт совпал с портом схемы: $rand_port" ;;
  esac
done
ok "случайные путь и порт быстрого режима (формат и диапазон)"

unset BASE_DOMAIN SERVER_IP CLOUDFLARE_API_TOKEN VLESS_HOST HY_HOST CDN_HOST CF_ZONE_ID CF_ZONE_NAME CDN_DNS_MANAGED CF_MOCK_ZONE_NAME

# --- multiselect_filter: готовый Config Profile для панели ---
# Профиль обязан следовать режиму XHTTP: с выключенным XHTTP inbound
# REALITY_XHTTP уходит из профиля, иначе нода поднимала бы 127.0.0.1:10444,
# к которому Caddy больше не маршрутизирует (см. L4-блок в установщике).
# Заодно проверяем, что плейсхолдеры шаблона заменены на реальные хосты.
command -v jq >/dev/null 2>&1 || fail "для проверки Config Profile нужен jq"
MULTISELECT="$SRC/Multiselect.json"
[[ -r "$MULTISELECT" ]] || fail "не найден $MULTISELECT"
export SELF_STEAL_HOST=usa1.example.com HY_HOST=usa3.example.com
export XHTTP_SNI=www.gstatic.com XHTTP_PATH=/api/v3/sync/r1 CERT_DIR=/etc/remna-certs
# CDN-режим: набор inbound'ов обязан следовать за ENABLE_CDN/CDN_TRANSPORT,
# а пути CDN — подставляться в профиль вместо шаблонных.
export CDN_HOST=cdn.example.com CDN_TRANSPORT=ws
export CDN_WS_PATH=/api/v1/stream CDN_XHTTP_PATH=/api/v3/sync/c1 CDN_GRPC_PATH=/api/v4/stream
export ENABLE_CDN=0

export ENABLE_XHTTP=1
multiselect_filter < "$MULTISELECT" > "$WORK/profile-on.json"
jq -e . "$WORK/profile-on.json" >/dev/null || fail "профиль с XHTTP — не валидный JSON"
[[ "$(jq -c '[.inbounds[].tag]' "$WORK/profile-on.json")" == '["REALITY_VISION","REALITY_XHTTP","HYSTERIA2"]' ]] \
  || fail "с включённым XHTTP профиль потерял inbound: $(jq -c '[.inbounds[].tag]' "$WORK/profile-on.json")"
[[ "$(jq -r '.inbounds[] | select(.tag=="REALITY_VISION") | .streamSettings.realitySettings.serverNames[0]' "$WORK/profile-on.json")" == "$SELF_STEAL_HOST" ]] \
  || fail "в Vision не подставлен self-steal домен"
[[ "$(jq -r '.inbounds[] | select(.tag=="REALITY_XHTTP") | .streamSettings.xhttpSettings.path' "$WORK/profile-on.json")" == "$XHTTP_PATH" ]] \
  || fail "в XHTTP не подставлен path"
[[ "$(jq -r '.inbounds[] | select(.tag=="REALITY_XHTTP") | .streamSettings.realitySettings.target' "$WORK/profile-on.json")" == "$XHTTP_SNI:443" ]] \
  || fail "target XHTTP не следует за внешним SNI"
[[ "$(jq -r '.inbounds[] | select(.tag=="HYSTERIA2") | .streamSettings.tlsSettings.certificates[0].keyFile' "$WORK/profile-on.json")" == "$CERT_DIR/$HY_HOST/key.pem" ]] \
  || fail "в Hysteria2 не подставлен путь к сертификату"
if grep -q '<prefix>' "$WORK/profile-on.json"; then
  fail "в профиле остались плейсхолдеры <prefix>1.<domain>/<prefix>3.<domain>"
fi
ok "multiselect_filter: хосты подставлены, XHTTP включён"

export ENABLE_XHTTP=0
multiselect_filter < "$MULTISELECT" > "$WORK/profile-off.json"
jq -e . "$WORK/profile-off.json" >/dev/null || fail "профиль без XHTTP — не валидный JSON"
[[ "$(jq -c '[.inbounds[].tag]' "$WORK/profile-off.json")" == '["REALITY_VISION","HYSTERIA2"]' ]] \
  || fail "неверный набор inbound'ов без XHTTP: $(jq -c '[.inbounds[].tag]' "$WORK/profile-off.json")"
[[ "$(jq '[.inbounds[] | select((.streamSettings.network // "") == "xhttp")] | length' "$WORK/profile-off.json")" == 0 ]] \
  || fail "с выключенным XHTTP в профиле остался xhttp-inbound"
# Остальные разделы (dns/outbounds/routing) адаптация задевать не должна.
[[ "$(jq -S 'del(.inbounds)' "$MULTISELECT")" == "$(jq -S 'del(.inbounds)' "$WORK/profile-off.json")" ]] \
  || fail "адаптация профиля затронула dns/outbounds/routing"
ok "multiselect_filter: с выключенным XHTTP остаются только Vision и Hysteria2"

# cdn_transport_enabled: строка CDN_TRANSPORT → набор транспортов. От неё
# зависят и промпты, и состав профиля, поэтому проверяем все значения.
for spec in \
  'ws:ws' 'ws:!xhttp' 'ws:!grpc' \
  'xhttp:xhttp' 'xhttp:!ws' 'xhttp:!grpc' \
  'grpc:grpc' 'grpc:!ws' 'grpc:!xhttp' \
  'both:ws' 'both:xhttp' 'both:!grpc' \
  'all:ws' 'all:xhttp' 'all:grpc' \
  'bogus:!ws' 'bogus:!xhttp' 'bogus:!grpc' \
  ':!ws' ':!grpc'; do
  spec_transport="${spec%%:*}"
  spec_expect="${spec#*:}"
  spec_name="${spec_expect#!}"
  if CDN_TRANSPORT="$spec_transport" cdn_transport_enabled "$spec_name"; then
    [[ "$spec_expect" == "$spec_name" ]] \
      || fail "CDN_TRANSPORT='$spec_transport' не должен включать транспорт $spec_name"
  else
    [[ "$spec_expect" == "!$spec_name" ]] \
      || fail "CDN_TRANSPORT='$spec_transport' должен включать транспорт $spec_name"
  fi
done
ok "cdn_transport_enabled: ws/xhttp/grpc/both/all, чужое значение не включает ничего"

# Таблица вариантов: xhttp:cdn:transport → ожидаемые теги inbound'ов.
while IFS=: read -r xhttp cdn transport want; do
  [[ -n "${want:-}" ]] || continue
  ENABLE_XHTTP="$xhttp" ENABLE_CDN="$cdn" CDN_TRANSPORT="$transport" \
    multiselect_filter < "$MULTISELECT" > "$WORK/profile-variant.json" \
    || fail "фильтр профиля упал: xhttp=$xhttp cdn=$cdn transport=$transport"
  got="$(jq -c '[.inbounds[].tag]' "$WORK/profile-variant.json")"
  [[ "$got" == "$want" ]] \
    || fail "xhttp=$xhttp cdn=$cdn transport=$transport: ожидались $want, получено $got"
done <<'CASES'
1:0:ws:["REALITY_VISION","REALITY_XHTTP","HYSTERIA2"]
0:0:ws:["REALITY_VISION","HYSTERIA2"]
1:1:ws:["REALITY_VISION","REALITY_XHTTP","HYSTERIA2","VLESS_CDN_WS"]
1:1:xhttp:["REALITY_VISION","REALITY_XHTTP","HYSTERIA2","VLESS_CDN_XHTTP"]
1:1:both:["REALITY_VISION","REALITY_XHTTP","HYSTERIA2","VLESS_CDN_WS","VLESS_CDN_XHTTP"]
0:1:xhttp:["REALITY_VISION","HYSTERIA2","VLESS_CDN_XHTTP"]
0:1:both:["REALITY_VISION","HYSTERIA2","VLESS_CDN_WS","VLESS_CDN_XHTTP"]
1:1:grpc:["REALITY_VISION","REALITY_XHTTP","HYSTERIA2","VLESS_CDN_GRPC"]
0:1:grpc:["REALITY_VISION","HYSTERIA2","VLESS_CDN_GRPC"]
1:1:all:["REALITY_VISION","REALITY_XHTTP","HYSTERIA2","VLESS_CDN_WS","VLESS_CDN_XHTTP","VLESS_CDN_GRPC"]
0:1:all:["REALITY_VISION","HYSTERIA2","VLESS_CDN_WS","VLESS_CDN_XHTTP","VLESS_CDN_GRPC"]
# Неизвестный транспорт не должен оставлять «все» CDN-инбаунды: без выбранного
# транспорта профиль обязан совпасть с режимом без CDN.
1:1:bogus:["REALITY_VISION","REALITY_XHTTP","HYSTERIA2"]
CASES
ok "multiselect_filter: состав профиля следует за XHTTP и CDN (ws/xhttp/grpc/all)"

# Пути CDN-транспортов в профиле должны совпадать с маршрутами Caddy.
ENABLE_XHTTP=0 ENABLE_CDN=1 CDN_TRANSPORT=all \
  multiselect_filter < "$MULTISELECT" > "$WORK/profile-cdn.json"
[[ "$(jq -r '.inbounds[] | select(.tag=="VLESS_CDN_WS") | .streamSettings.wsSettings.path' "$WORK/profile-cdn.json")" == "$CDN_WS_PATH" ]] \
  || fail "в CDN WebSocket не подставлен path"
[[ "$(jq -r '.inbounds[] | select(.tag=="VLESS_CDN_XHTTP") | .streamSettings.xhttpSettings.path' "$WORK/profile-cdn.json")" == "$CDN_XHTTP_PATH" ]] \
  || fail "в CDN XHTTP не подставлен path"
[[ "$(jq -r '.inbounds[] | select(.tag=="VLESS_CDN_GRPC") | .streamSettings.grpcSettings.serviceName' "$WORK/profile-cdn.json")" == "$CDN_GRPC_PATH" ]] \
  || fail "в CDN gRPC не подставлен serviceName"
[[ "$(jq -c '[.inbounds[] | select(.tag|startswith("VLESS_CDN_")) | {tag, net: .streamSettings.network, listen, port}]' "$WORK/profile-cdn.json")" \
   == '[{"tag":"VLESS_CDN_WS","net":"ws","listen":"127.0.0.1","port":10446},{"tag":"VLESS_CDN_XHTTP","net":"xhttp","listen":"127.0.0.1","port":10447},{"tag":"VLESS_CDN_GRPC","net":"grpc","listen":"127.0.0.1","port":10448}]' ]] \
  || fail "CDN-инбаунды в профиле не совпадают с портами транспортов: $(jq -c '[.inbounds[] | select(.tag|startswith("VLESS_CDN_")) | {tag, net: .streamSettings.network, listen, port}]' "$WORK/profile-cdn.json")"
[[ "$(jq '[.inbounds[] | select(.tag|startswith("VLESS_CDN")) | select(.streamSettings.security != "none")] | length' "$WORK/profile-cdn.json")" == 0 ]] \
  || fail "CDN-инбаунды в профиле должны быть без собственного TLS (security: none)"
# gRPC без TLS — это h2c: Caddy обязан ходить в него тем же протоколом.
[[ "$(jq -r '.inbounds[] | select(.tag=="VLESS_CDN_GRPC") | .streamSettings.security' "$WORK/profile-cdn.json")" == "none" ]] \
  || fail "CDN gRPC в профиле должен быть без TLS (security: none = h2c со стороны Caddy)"
ok "multiselect_filter: пути и security CDN-инбаундов корректны"

# write_config_profile — вторая половина задачи: готовый профиль должен ещё и
# сохраниться на диск. Локальный шаблон рядом со скриптом берётся без сети
# (тот же шаблон, что в репозитории), поэтому пишем в отдельный NODE_DIR.
# have/warn — стабы, объявленные выше для Cloudflare-кейсов; здесь нужен только retry.
retry() { local _tries="$1" _delay="$2"; shift 2; "$@"; }
export NODE_DIR="$WORK/node" SCRIPT_DIR="$SRC"
export ENABLE_XHTTP=1
export ENABLE_CDN=0
write_config_profile >/dev/null
[[ -f "$NODE_DIR/Multiselect.json" ]] || fail "Config Profile не сохранён в $NODE_DIR"
[[ "$(stat -c '%a' "$NODE_DIR/Multiselect.json")" == "600" ]] \
  || fail "Config Profile с REALITY privateKey должен быть 0600, а не $(stat -c '%a' "$NODE_DIR/Multiselect.json")"
jq -e . "$NODE_DIR/Multiselect.json" >/dev/null \
  || fail "сохранённый Config Profile — не валидный JSON"
[[ "$(jq -c '[.inbounds[].tag]' "$NODE_DIR/Multiselect.json")" == '["REALITY_VISION","REALITY_XHTTP","HYSTERIA2"]' ]] \
  || fail "в сохранённом профиле неверный набор inbound'ов"
# С включённым CDN в сохранённом файле появляются выбранные CDN-инбаунды
# (both — прежнее значение env-файлов, all — все три транспорта).
export ENABLE_CDN=1 CDN_TRANSPORT=both
write_config_profile >/dev/null
[[ "$(jq -c '[.inbounds[].tag]' "$NODE_DIR/Multiselect.json")" == '["REALITY_VISION","REALITY_XHTTP","HYSTERIA2","VLESS_CDN_WS","VLESS_CDN_XHTTP"]' ]] \
  || fail "в сохранённом профиле нет CDN-инбаундов: $(jq -c '[.inbounds[].tag]' "$NODE_DIR/Multiselect.json")"
export ENABLE_CDN=1 CDN_TRANSPORT=grpc
write_config_profile >/dev/null
[[ "$(jq -c '[.inbounds[].tag]' "$NODE_DIR/Multiselect.json")" == '["REALITY_VISION","REALITY_XHTTP","HYSTERIA2","VLESS_CDN_GRPC"]' ]] \
  || fail "CDN_TRANSPORT=grpc не оставил в профиле только gRPC-инбаунд: $(jq -c '[.inbounds[].tag]' "$NODE_DIR/Multiselect.json")"
ok "write_config_profile: профиль сохранён в NODE_DIR/Multiselect.json"

# --- условный L4-маршрут XHTTP в Caddyfile ---
# С выключенным XHTTP Caddy не должен уводить SNI XHTTP в 127.0.0.1:10444,
# где после отключения inbound'а никто не слушает.
export XHTTP_SNI=www.gstatic.com
l4_block_with_xhttp() {
  local enable="$1"
  ( ENABLE_XHTTP="$enable"; xhttp_l4_block )
}
[[ "$(l4_block_with_xhttp 1)" == *"@xhttp tls sni www.gstatic.com"* ]] \
  || fail "с включённым XHTTP L4-маршрут XHTTP не генерируется"
[[ -z "$(l4_block_with_xhttp 0)" ]] \
  || fail "с выключенным XHTTP L4-маршрут XHTTP всё ещё генерируется"
ok "Caddyfile: L4-маршрут XHTTP появляется только при включённом XHTTP"

# --- условный L4-маршрут CDN ---
# Без ENABLE_CDN Caddy не должен уводить SNI CDN-хоста на 127.0.0.1:9444.
cdn_block_test() {
  local enable="$1"
  ( export ENABLE_CDN="$enable" CDN_HOST=cdn.example.com CDN_TLS_PORT=9444; cdn_l4_block )
}
[[ "$(cdn_block_test 1)" == *"@cdn tls sni cdn.example.com"* ]] \
  || fail "с включённым CDN L4-маршрут CDN не генерируется"
[[ "$(cdn_block_test 1)" == *"proxy 127.0.0.1:9444"* ]] \
  || fail "L4-маршрут CDN ведёт не на CDN-сайт Caddy"
[[ -z "$(cdn_block_test 0)" ]] \
  || fail "с выключенным CDN L4-маршрут CDN всё ещё генерируется"
ok "Caddyfile: L4-маршрут CDN появляется только при включённом CDN"

unset SELF_STEAL_HOST HY_HOST XHTTP_SNI XHTTP_PATH CERT_DIR ENABLE_XHTTP NODE_DIR SCRIPT_DIR

# --- self_steal_template_url: тема фасада → URL шаблона ---
# Список тем в установщике обязан совпадать с файлами self-steal-templates/:
# иначе --self-steal-template NAME дал бы 404 прямо на ноде.
mapfile -t theme_names < <(self_steal_template_list)
(( ${#theme_names[@]} >= 2 )) || fail "список тем self-steal пуст"
themes_checked=0
for theme in "${theme_names[@]}"; do
  url="$(self_steal_template_url "$theme")" || fail "тема $theme не разрешается в URL"
  [[ "$url" == "$SELF_STEAL_RAW_BASE/self-steal-templates/$theme.html" ]] \
    || fail "тема $theme → неожиданный URL: $url"
  [[ -r "$SRC/self-steal-templates/$theme.html" ]] \
    || fail "в репозитории нет файла темы $theme"
  themes_checked=$((themes_checked + 1))
done
[[ "$themes_checked" == "${#theme_names[@]}" ]] || fail "проверены не все темы"
export SELF_STEAL_TEMPLATE_URL='https://example.com/custom.html'
[[ "$(self_steal_template_url '')" == 'https://example.com/custom.html' ]] \
  || fail "пустая тема должна возвращать явный SELF_STEAL_TEMPLATE_URL"
if self_steal_template_url 'no-such-theme' >/dev/null; then
  fail "неизвестная тема не отвергается"
fi
unset SELF_STEAL_TEMPLATE_URL
ok "self_steal_template_url: $themes_checked тем совпадают с файлами, чужое имя отвергается"

# Резолвер темы из шага 1 установщика: тема → URL, явный URL важнее темы,
# чужое имя останавливает установку со списком доступных тем.
resolve_theme() { # resolve_theme <тема> <явный URL> → «URL|признак использования темы»
  (
    set -Eeuo pipefail
    export SELF_STEAL_TEMPLATE="$1"
    export SELF_STEAL_TEMPLATE_URL="$2"
    export SELF_STEAL_THEME_USED=0
    resolve_self_steal_template
    printf '%s|%s' "$SELF_STEAL_TEMPLATE_URL" "$SELF_STEAL_THEME_USED"
  )
}
[[ "$(resolve_theme mail '')" == "$SELF_STEAL_RAW_BASE/self-steal-templates/mail.html|1" ]] \
  || fail "тема mail не превратилась в URL: $(resolve_theme mail '')"
[[ "$(resolve_theme '' 'https://example.com/my.html')" == 'https://example.com/my.html|0' ]] \
  || fail "явный SELF_STEAL_TEMPLATE_URL не имеет приоритета над темой"
if resolve_theme 'no-such-theme' '' >/dev/null 2>"$WORK/theme-err"; then
  fail "неизвестная тема не остановила установку"
fi
grep -q 'Неизвестная тема self-steal: no-such-theme' "$WORK/theme-err" \
  || fail "нет понятной ошибки про неизвестную тему: $(cat "$WORK/theme-err")"
grep -qF vaultdrop "$WORK/theme-err" \
  || fail "в ошибке не перечислены доступные темы: $(cat "$WORK/theme-err")"
[[ "$(resolve_theme none '')" == '|0' ]] \
  || fail "тема none должна оставлять SELF_STEAL_TEMPLATE_URL пустым (свой сайт), получено: $(resolve_theme none '')"
ok "резолвер темы: тема → URL, явный URL важнее, none → свой сайт, чужое имя → die со списком тем"

# --- REALITY minClientVer и XHTTP target ------------------------------------
expect_valid   is_client_version '0.0.0'
expect_valid   is_client_version '26.3.27'
expect_invalid is_client_version '26.3'
expect_invalid is_client_version '26.3.27.1'
expect_invalid is_client_version 'latest'
expect_invalid is_client_version ''
[[ "$(normalize_client_version '')" == '0.0.0' ]] \
  || fail "пустой minClientVer должен давать 0.0.0"
[[ "$(normalize_client_version ' 26.3.27 ')" == '26.3.27' ]] \
  || fail "minClientVer с пробелами не нормализуется"
if normalize_client_version '26.3' >/dev/null; then
  fail "неполная версия клиента принимается"
fi
ok "minClientVer: x.y.z валиден, пусто → 0.0.0, мусор отвергается"

expect_valid   is_host_port 'www.gstatic.com:443'
expect_valid   is_host_port '1.2.3.4:8443'
expect_invalid is_host_port 'www.gstatic.com'
expect_invalid is_host_port 'www.gstatic.com:0'
expect_invalid is_host_port 'www.gstatic.com:70000'
expect_invalid is_host_port 'bad host:443'
[[ "$(normalize_xhttp_target '')" == 'www.gstatic.com:443' ]] \
  || fail "пустой XHTTP_TARGET должен давать внешний target по умолчанию"
[[ "$(export SELF_STEAL_TLS_PORT=9555; normalize_xhttp_target self)" == '127.0.0.1:9555' ]] \
  || fail "XHTTP_TARGET=self должен вести на локальный self-steal порт"
[[ "$(export SELF_STEAL_TLS_PORT=9555; normalize_xhttp_target local)" == '127.0.0.1:9555' ]] \
  || fail "XHTTP_TARGET=local должен вести на локальный self-steal порт"
XHTTP_TARGET=127.0.0.1:9443 is_xhttp_target_local \
  || fail "is_xhttp_target_local не распознал loopback target"
if XHTTP_TARGET=www.gstatic.com:443 is_xhttp_target_local; then
  fail "is_xhttp_target_local считает внешний target локальным"
fi
if normalize_xhttp_target 'no-port' >/dev/null; then
  fail "XHTTP_TARGET без порта принимается"
fi
ok "XHTTP_TARGET: host:port валиден, self/local → 127.0.0.1:<self-steal>, мусор отвергается"

# --- ACME method selection ---------------------------------------------------
[[ "$(ACME_METHOD=auto CLOUDFLARE_API_TOKEN=tok acme_method_resolved)" == 'dns' ]] \
  || fail "ACME_METHOD=auto с токеном должен выбирать DNS-01"
[[ "$(ACME_METHOD=auto CLOUDFLARE_API_TOKEN='' acme_method_resolved)" == 'http' ]] \
  || fail "ACME_METHOD=auto без токена должен выбирать HTTP-01"
[[ "$(ACME_METHOD=http CLOUDFLARE_API_TOKEN=tok acme_method_resolved)" == 'http' ]] \
  || fail "явный ACME_METHOD=http переопределяется"
[[ "$(ACME_METHOD=dns CLOUDFLARE_API_TOKEN='' acme_method_resolved)" == 'dns' ]] \
  || fail "явный ACME_METHOD=dns переопределяется"
ok "ACME_METHOD: auto → dns при токене, http без токена, явные значения сохраняются"

# issue_cert_selected: auto сначала пробует DNS-01, а при отказе (токен не видит
# зону домена) откатывается на HTTP-01; явный dns не откатывается.
run_selected() { # <ACME_METHOD> <токен> <код issue_cert_dns>
  (
    set -Eeuo pipefail
    export ACME_METHOD="$1" CLOUDFLARE_API_TOKEN="$2"
    dns_rc="$3"
    # shellcheck disable=SC2317,SC2329
    issue_cert_dns() { printf 'dns'; return "$dns_rc"; }
    # shellcheck disable=SC2317,SC2329
    issue_cert()     { printf 'http'; }
    issue_cert_selected example.com
  )
}
[[ "$(run_selected auto tok 0)" == 'dns' ]]   || fail "auto+token должен пытаться через DNS-01"
[[ "$(run_selected auto tok 1)" == 'dnshttp' ]]   || fail "auto должен откатываться на HTTP-01 при отказе DNS-01"
if run_selected dns tok 1 >/dev/null 2>&1; then
  fail "явный ACME_METHOD=dns не должен откатываться на HTTP-01"
fi
ok "issue_cert_selected: auto откатывается на HTTP-01, явный dns — нет"

# --- Уникальный NODE_TAG: одинаковый PREFIX на разных IP не смешивает ноды ---
tag_a="$(NODE_TAG='' SERVER_IP='203.0.113.10' VLESS_HOST='usa1.example.com' panel_node_tag)"
tag_b="$(NODE_TAG='' SERVER_IP='198.51.100.42' VLESS_HOST='usa1.example.com' panel_node_tag)"
[[ "$tag_a" != "$tag_b" ]] \
  || fail "две ноды с одинаковым PREFIX получили один тег: $tag_a"
[[ "$tag_a" == USA1_* && "$tag_b" == USA1_* ]] \
  || fail "авто-тег потерял читаемый префикс: $tag_a / $tag_b"
[[ "$(NODE_TAG='MANUAL' SERVER_IP='203.0.113.10' VLESS_HOST='usa1.example.com' panel_node_tag)" == 'MANUAL' ]] \
  || fail "явно заданный NODE_TAG не должен дополняться суффиксом"
ok "NODE_TAG: авто-тег уникален по адресу ноды, явный тег не переписывается"

# --- acme_cert_days_left: повторный запуск не должен «пропускать» битый
#     или истекающий сертификат (регрессия P2-2) ---
export ACME_HOME="$WORK/acme"
mkdir -p "$ACME_HOME"

mkcert() { # mkcert <домен> <дней>
  local d="$1" days="$2" dir
  dir="$ACME_HOME/${d}_ecc"
  mkdir -p "$dir"
  openssl req -x509 -newkey rsa:2048 -nodes -days "$days" \
    -keyout "$dir/$d.key" -out "$dir/$d.crt" \
    -subj "/CN=$d" -addext "subjectAltName=DNS:$d" >/dev/null 2>&1 \
    || fail "openssl не смог создать тестовый сертификат $d"
}

if acme_cert_days_left 'missing.test'; then
  fail "сертификата нет, а функция вернула успех"
fi

mkcert 'fresh.test' 90
days="$(acme_cert_days_left 'fresh.test')" || fail "fresh.test: не удалось прочитать срок"
(( days >= 89 && days <= 90 )) || fail "fresh.test: неожиданный срок ${days}д (ожидалось 89–90)"

mkcert 'soon.test' 3
days="$(acme_cert_days_left 'soon.test')" || fail "soon.test: не удалось прочитать срок"
(( days <= 7 )) || fail "soon.test: срок ${days}д > 7 — перевыпуск не сработает"

mkdir -p "$ACME_HOME/corrupt.test_ecc"
printf 'это не сертификат\n' > "$ACME_HOME/corrupt.test_ecc/corrupt.test.crt"
if acme_cert_days_left 'corrupt.test'; then
  fail "битый сертификат считается валидным"
fi
ok "acme_cert_days_left: свежий учитывается, битый/отсутствующий требует перевыпуска"

# --- issue_cert_dns: ротация CF-токена должна перевыпустить сертификат -------
# acme.sh сохраняет CF_Token в своём конфиге; если токен сменился, простой
# «сертификат ещё валиден — пропускаю» оставил бы cron со старым токеном.
ACME="$WORK/acme/fake-acme.sh"
export ISSUE_LOG="$WORK/acme/issues.log"
export FAKE_DOMAIN="dns.test"
: > "$ISSUE_LOG"
cat > "$ACME" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "--list" ]]; then
  printf 'Main_Domain\tKeyLength\tSAN_Domains\tCA\tCreated\tRenew\n'
  printf '%s\n' "${FAKE_DOMAIN:-}"
  exit 0
fi
printf '%s\n' "$*" >> "${ISSUE_LOG:?}"
exit 0
SH
chmod +x "$ACME"
mkcert 'dns.test' 90
export CLOUDFLARE_API_TOKEN="token-one"
issue_cert_dns 'dns.test' >/dev/null || fail "issue_cert_dns: первый выпуск упал"
[[ "$(wc -l < "$ISSUE_LOG")" == "1" ]] || fail "issue_cert_dns: первый выпуск не вызвал acme.sh"
grep -q -- '--force' "$ISSUE_LOG" || fail "issue_cert_dns: без маркера токена не форсирует выпуск"
issue_cert_dns 'dns.test' >/dev/null || fail "issue_cert_dns: повторный вызов упал"
[[ "$(wc -l < "$ISSUE_LOG")" == "1" ]] \
  || fail "issue_cert_dns: повторный вызов с тем же токеном зря перевыпускает"
export CLOUDFLARE_API_TOKEN="token-two"
issue_cert_dns 'dns.test' >/dev/null || fail "issue_cert_dns: смена токена упала"
[[ "$(wc -l < "$ISSUE_LOG")" == "2" ]] \
  || fail "issue_cert_dns: смена CF-токена не перевыпустила сертификат (старые креды останутся в cron)"
ok "issue_cert_dns: смена CF-токена перевыпускает сертификат, тот же токен — пропускает"
unset CLOUDFLARE_API_TOKEN


# --- Panel API: HTTP-код обязан доживать до panel_api_success ---
# Регрессия: panel_api вызывается через $(...), и выставленный внутри подоболочки
# PANEL_HTTP_CODE не возвращался вызывающему. Из-за этого panel_api_success
# всегда видел «000» и считал ошибкой даже 200 с валидным токеном («не удалось
# подключиться к панели» при заведомо рабочем токене).

PANEL_STATE_DIR="$WORK/panel-state"
mkdir -p "$PANEL_STATE_DIR"
PANEL_MOCK_CALLS="$WORK/panel-calls.log"
PANEL_MOCK_PROFILES_BODY='{"response":{"total":0,"configProfiles":[]}}'
PANEL_MOCK_NODES_BODY='{"response":[]}'

curl() { # мок панели: тело и код задаются переменными сценария
  local url="" a body code
  for a in "$@"; do url="$a"; done
  printf '%s\n' "$url" >> "$PANEL_MOCK_CALLS"
  body="$PANEL_MOCK_PROFILES_BODY"; code="$PANEL_MOCK_PROFILES_CODE"
  if [[ "$url" == */nodes ]]; then
    body="$PANEL_MOCK_NODES_BODY"; code="$PANEL_MOCK_NODES_CODE"
  fi
  [[ -z "$PANEL_MOCK_ERR" ]] || printf '%s\n' "$PANEL_MOCK_ERR" >&2
  printf '%s\n%s' "$body" "$code"
  return "${PANEL_MOCK_RC:-0}"
}

PANEL_MOCK_PROFILES_CODE=200
PANEL_MOCK_NODES_CODE=200
PANEL_MOCK_RC=0
PANEL_MOCK_ERR=""
panel_mock_reset() {
  export PANEL_HTTP_BODY=""
  export PANEL_HTTP_CODE_FILE=""
  export PANEL_HTTP_ERROR_FILE=""
  export PANEL_CONN_REASON=""
  export PANEL_CONN_DETAIL=""
  export PANEL_CONN_CODE=""
  PANEL_MOCK_PROFILES_CODE=200
  PANEL_MOCK_NODES_CODE=200
  PANEL_MOCK_PROFILES_BODY='{"response":{"total":0,"configProfiles":[]}}'
  PANEL_MOCK_NODES_BODY='{"response":[]}'
  PANEL_MOCK_RC=0
  PANEL_MOCK_ERR=""
  rm -f "${PANEL_CURL_CFG:-}" 2>/dev/null || true
  PANEL_CURL_CFG=""
  : > "$PANEL_MOCK_CALLS"
  panel_curl_cfg_init
}

export REMNAWAVE_PANEL_URL="https://panel.example.com/"
REMNAWAVE_API_TOKEN="$(printf 'eyJ%s' "$(printf 'A%.0s' {1..220})")"
export REMNAWAVE_API_TOKEN

panel_mock_reset
panel_check_connection \
  || fail "panel_check_connection: валидный ответ 200 считается ошибкой (код HTTP терялся в подоболочке)"
[[ "$(panel_api_code)" == "200" ]] || fail "panel_api_code: код 200 не сохранился"
grep -q '^header = "Authorization: Bearer eyJ' "$PANEL_CURL_CFG" \
  || fail "panel_curl_cfg_init: токен не попал в curl config"
ok "panel_api: HTTP-код и токен доходят до проверки (регрессия ложного «не удалось подключиться»)"

# 200 с response:null и текстом ошибки — это не успех (раньше has("response")
# делал такой ответ «успешным», и auto-setup рапортовал о создании хостов).
panel_mock_reset
printf '200' > "$(panel_http_code_file)"
if panel_api_success '{"response":null,"message":"Forbidden"}'; then
  fail "panel_api_success: response:null с ошибкой принят как успех"
fi
if panel_api_success '{"data":null}'; then
  fail "panel_api_success: data:null принят как успех"
fi
ok "panel_api_success: null response/data не считается успехом"

panel_mock_reset
PANEL_MOCK_PROFILES_CODE=401
PANEL_MOCK_NODES_CODE=401
PANEL_MOCK_PROFILES_BODY='{"message":"Unauthorized","code":"A001"}'
PANEL_MOCK_NODES_BODY='{"message":"Unauthorized","code":"A001"}'
if panel_check_connection; then fail "panel_check_connection: 401 принят как успех"; fi
[[ "$PANEL_CONN_REASON" == "unauthorized" ]] || fail "401 не распознан как проблема токена: $PANEL_CONN_REASON"
[[ "$(panel_connection_hint)" == *"HTTP 401"* ]] || fail "подсказка для 401 не упоминает HTTP 401"
ok "panel_api: 401 → «токен отклонён», а не общая ошибка"

panel_mock_reset
PANEL_MOCK_PROFILES_CODE=403
PANEL_MOCK_NODES_CODE=403
PANEL_MOCK_PROFILES_BODY='{"message":"Forbidden resource","code":"A040"}'
PANEL_MOCK_NODES_BODY='{"message":"Forbidden resource","code":"A040"}'
if panel_check_connection; then fail "panel_check_connection: 403 принят как успех"; fi
[[ "$PANEL_CONN_REASON" == "scope" ]] || fail "403 не распознан как нехватка прав: $PANEL_CONN_REASON"
[[ "$(panel_connection_hint)" == *"прав"* ]] || fail "подсказка для 403 не говорит о правах токена"
ok "panel_api: 403 → «токен рабочий, не хватает прав»"

panel_mock_reset
PANEL_MOCK_PROFILES_CODE=403
PANEL_MOCK_PROFILES_BODY='{"message":"Forbidden resource","code":"A040"}'
if panel_check_connection; then fail "panel_check_connection: 403 config-profiles принят как успех"; fi
[[ "$PANEL_CONN_REASON" == "scope" ]] || fail "403 на одном разделе не распознан: $PANEL_CONN_REASON"
[[ "$PANEL_CONN_DETAIL" == *"config-profiles"* ]] || fail "в отказе не назван раздел: $PANEL_CONN_DETAIL"
[[ "$PANEL_CONN_DETAIL" != *"nodes"* ]] || fail "в отказ попал доступный раздел: $PANEL_CONN_DETAIL"
ok "panel_api: 403 называет только разделы без прав"

panel_mock_reset
PANEL_MOCK_PROFILES_CODE=000
PANEL_MOCK_NODES_CODE=000
PANEL_MOCK_RC=7
PANEL_MOCK_ERR="curl: (7) Failed to connect to panel.example.com port 443"
if panel_check_connection; then fail "panel_check_connection: сетевая ошибка принята как успех"; fi
[[ "$PANEL_CONN_REASON" == "network" ]] || fail "сетевая ошибка не распознана: $PANEL_CONN_REASON"
[[ "$PANEL_CONN_DETAIL" == *"curl: (7)"* ]] || fail "текст ошибки curl потерялся: $PANEL_CONN_DETAIL"
ok "panel_api: сетевой сбой → код 000 и текст curl в диагностике"

panel_mock_reset
PANEL_MOCK_PROFILES_CODE=200
PANEL_MOCK_PROFILES_BODY='<!DOCTYPE html><html><body>Cloudflare Access</body></html>'
if panel_check_connection; then fail "panel_check_connection: HTML вместо JSON принят как успех"; fi
[[ "$PANEL_CONN_REASON" == "not-json" ]] || fail "HTML вместо JSON не распознан: $PANEL_CONN_REASON"
ok "panel_api: HTML (Cloudflare Access) не считается успешным ответом"

panel_mock_reset
PANEL_MOCK_PROFILES_CODE=403
PANEL_MOCK_PROFILES_BODY='{"message":"Forbidden resource"}'
if panel_api_retry GET /config-profiles >/dev/null; then fail "panel_api_retry: 403 принят как успех"; fi
[[ "$(wc -l < "$PANEL_MOCK_CALLS")" == 1 ]] || fail "panel_api_retry ретраит 4xx (403)"
panel_mock_reset
PANEL_MOCK_PROFILES_CODE=500
PANEL_MOCK_PROFILES_BODY='{"message":"Internal error"}'
if panel_api_retry GET /config-profiles >/dev/null; then fail "panel_api_retry: 500 принят как успех"; fi
[[ "$(wc -l < "$PANEL_MOCK_CALLS")" == 3 ]] || fail "panel_api_retry: 500 не повторился 3 раза"
panel_mock_reset
ok "panel_api_retry: 403 не ретраится, 5xx — три попытки"

# Имя Config Profile: точки из домена запрещены API (400 на POST).
BASE_DOMAIN="example.com"
name="$(panel_profile_name)"
[[ "$name" != *.* ]] || fail "panel_profile_name: точка осталась в имени ($name)"
[[ "$name" =~ ^[A-Za-z0-9_\ -]{2,30}$ ]] || fail "panel_profile_name: недопустимые символы ($name)"
BASE_DOMAIN="$(printf 'very-long-subdomain-%.0s' {1..3}).example.com"
name="$(panel_profile_name)"
(( ${#name} <= 30 )) || fail "panel_profile_name: имя длиннее 30 символов (${#name})"
[[ "$name" =~ ^[A-Za-z0-9_\ -]{2,30}$ ]] || fail "panel_profile_name: недопустимые символы ($name)"
unset BASE_DOMAIN
ok "panel_profile_name: домен с точками санируется, длина ≤ 30"

# Ответы-обёртки Remnawave 3.x: {response:{configProfiles:[...]}}.
found="$( (
  # shellcheck disable=SC2317,SC2329  # вызывается косвенно; код зависит от версии shellcheck
  panel_api() { printf '%s' '{"response":{"total":1,"configProfiles":[{"uuid":"p-1","name":"multi-example-com"}]}}'; }
  panel_find_profile_by_name 'multi-example-com'
) )"
[[ "$found" == "p-1" ]] || fail "panel_find_profile_by_name не читает {response:{configProfiles}}: '$found'"
ok "panel_find_profile_by_name: список профилей в обёртке response.configProfiles"

# JSON5 → JSON: комментарии вне строк удаляются, URL внутри строк не ломается.
converted="$(printf '%s\n' $'{\n  "url": "https://example.com/x", // комментарий\n  "list": [1, 2,],\n}\n' | json5_to_json | jq -c .)" \
  || fail "json5_to_json: результат не разбирается jq"
[[ "$converted" == '{"url":"https://example.com/x","list":[1,2]}' ]] \
  || fail "json5_to_json: неверный результат: $converted"
for tpl in Xray_template.json Xray_template_split.json; do
  json5_to_json < "$SRC/$tpl" | jq -e . >/dev/null 2>&1 \
    || fail "json5_to_json: $tpl не превращается в валидный JSON"
done
ok "json5_to_json: комментарии и висячие запятые убраны, шаблоны валидны"

# Результат upsert-функции: она печатает ok/warn и лишь последней строкой uuid.
# При ошибке код возврата ненулевой, и текст предупреждения НЕ должен стать uuid
# (иначе он уходил бы в URL запросов и установка «завершалась успешно»).
res="$(panel_result_uuid $'  ✔ Config Profile создан: x (5f0f1a76-1111-2222-3333-444455556666)\n5f0f1a76-1111-2222-3333-444455556666' 0)"
[[ "$res" == "5f0f1a76-1111-2222-3333-444455556666" ]] \
  || fail "panel_result_uuid: uuid не извлечён из вывода функции: '$res'"
res="$(panel_result_uuid '  ▲ Не удалось создать Config Profile: Internal server error (код A500, HTTP 500)' 1)"
[[ -z "$res" ]] || fail "panel_result_uuid: текст ошибки принят за uuid: '$res'"
ok "panel_result_uuid: uuid берётся только из успешного вызова"

# shellcheck disable=SC2317,SC2329  # вызывается косвенно; код зависит от версии shellcheck
panel_upsert_host() { return "${HOST_STUB_RC:-0}"; }
out="$(panel_try_host a b c)"
[[ -z "$out" ]] || fail "panel_try_host: в консоль попал вывод успешного вызова: '$out'"
HOST_STUB_RC=1
rc=0
panel_try_host a b c >/dev/null || rc=$?
[[ "$rc" -eq 1 ]] || fail "panel_try_host: код ошибки потерян (rc=$rc)"
HOST_STUB_RC=0
unset -f panel_upsert_host
# Вернуть настоящую функцию из lib/ (стаб выше был только для panel_try_host).
# shellcheck source=/dev/null
. "$SRC/lib/40-panel.sh"
ok "panel_try_host: успех молчит, ошибка возвращает код"

# panel_fetch_node_secret: Remnawave 3.x (secretKey) и 2.x (pubKey)
panel_mock_reset
key="$( (
  # shellcheck disable=SC2317,SC2329
  panel_api() { printf '%s' '{"response":{"secretKey":"eyJhbGciOiJSUzI1NiJ9.v3key"}}'; }
  # shellcheck disable=SC2317,SC2329
  panel_api_code() { printf '200'; }
  panel_fetch_node_secret
) )"
[[ "$key" == "eyJhbGciOiJSUzI1NiJ9.v3key" ]] || fail "panel_fetch_node_secret v3 secretKey не извлечён: '$key'"

key="$( (
  # shellcheck disable=SC2317,SC2329
  panel_api() { printf '%s' '{"response":{"pubKey":"eyJhbGciOiJSUzI1NiJ9.v2key"}}'; }
  # shellcheck disable=SC2317,SC2329
  panel_api_code() { printf '200'; }
  panel_fetch_node_secret
) )"
[[ "$key" == "eyJhbGciOiJSUzI1NiJ9.v2key" ]] || fail "panel_fetch_node_secret legacy pubKey не извлечён: '$key'"

if (
  # shellcheck disable=SC2317,SC2329
  panel_api() { printf '%s' '{"message":"Forbidden resource"}'; }
  # shellcheck disable=SC2317,SC2329
  panel_api_code() { printf '403'; }
  # shellcheck disable=SC2317,SC2329
  panel_api_success() { return 1; }
  panel_fetch_node_secret
); then
  fail "panel_fetch_node_secret вернул успех при ошибке API"
fi
ok "panel_fetch_node_secret: извлекает secretKey / pubKey и возвращает ошибку при сбое"

# --- normalize_node_image и защита от голого образа «latest» -----------------
NODE_IMAGE_PIN='remnawave/node:3.4.4@sha256:19ca38195f699f59c0e5978489a18173234aca4b1bd29bab495b16e9d6423f70'
[[ "$(normalize_node_image '')" == "$NODE_IMAGE_PIN" ]] \
  || fail "normalize_node_image '': ожидался закреплённый $NODE_IMAGE_PIN"
[[ "$(normalize_node_image 'latest')" == 'remnawave/node:latest' ]] \
  || fail "normalize_node_image 'latest': голый тег не дополнен репозиторием"
[[ "$(normalize_node_image '3.1.1')" == 'remnawave/node:3.1.1' ]] \
  || fail "normalize_node_image '3.1.1': короткая версия не дополнена до remnawave/node:3.1.1"
[[ "$(normalize_node_image 'node:3.1.1')" == 'remnawave/node:3.1.1' ]] \
  || fail "normalize_node_image 'node:3.1.1': ожидался remnawave/node:3.1.1"
[[ "$(normalize_node_image 'remnawave/node:3.1.1')" == 'remnawave/node:3.1.1' ]] \
  || fail "normalize_node_image изменил валидный remnawave/node:3.1.1"
[[ "$(normalize_node_image 'ghcr.io/remnawave/node:latest')" == 'ghcr.io/remnawave/node:latest' ]] \
  || fail "normalize_node_image сломал внешний реестр ghcr.io"
[[ "$(normalize_node_image 'registry.local:5000/remnawave/node:3.1.1')" == 'registry.local:5000/remnawave/node:3.1.1' ]] \
  || fail "normalize_node_image сломал реестр с портом"
# shellcheck disable=SC2016
grep -qF "NODE_IMAGE_DEFAULT=\"$NODE_IMAGE_PIN\"" "$SRC/lib/00-header.sh" \
  || fail "дефолт NODE_IMAGE в установщике не закреплён дайджестом $NODE_IMAGE_PIN"
# shellcheck disable=SC2016
grep -qF "image: \${NODE_IMAGE:-$NODE_IMAGE_PIN}" "$SRC/lib/90-main.sh" \
  || fail "в docker-compose.yml не указан закреплённый образ ноды"
# shellcheck disable=SC2016
if grep -qF 'image: ${NODE_IMAGE:-latest}' "$SRC/lib/90-main.sh"; then
  fail "в docker-compose.yml остался голый образ latest без репозитория"
fi

# --- CUSTOM_CORE_URL: UwURay-пресет и безопасный https URL ------------------
[[ "$(normalize_custom_core_url '')" == "" ]] \
  || fail "пустой CUSTOM_CORE_URL должен означать штатный Xray"
[[ "$(normalize_custom_core_url 'official')" == "" ]] \
  || fail "official не должен превращаться в кастомный core"
case "$(uname -m)" in
  x86_64|amd64) uwu_expected='https://github.com/MakostaDev/UwURay/releases/latest/download/Xray-linux-64' ;;
  aarch64|arm64) uwu_expected='https://github.com/MakostaDev/UwURay/releases/latest/download/Xray-linux-arm64-v8a' ;;
  *) uwu_expected='' ;;
esac
if [[ -n "$uwu_expected" ]]; then
  [[ "$(normalize_custom_core_url 'uwuray')" == "$uwu_expected" ]] \
    || fail "uwuray-пресет не соответствует архитектуре"
fi
[[ "$(normalize_custom_core_url 'https://example.com/Xray-linux-64')" == 'https://example.com/Xray-linux-64' ]] \
  || fail "валидный https URL кастомного core отвергнут"
if normalize_custom_core_url 'http://example.com/xray' >/dev/null; then
  fail "http:// URL кастомного core принимается (нужен https)"
fi
if normalize_custom_core_url 'https://example.com/a b' >/dev/null; then
  fail "URL кастомного core с пробелом принимается"
fi
# shellcheck disable=SC2016
grep -qF 'CUSTOM_CORE_URL=${CUSTOM_CORE_URL:-}' "$SRC/lib/90-main.sh" \
  || fail "CUSTOM_CORE_URL не передаётся в docker-compose environment"
ok "CUSTOM_CORE_URL: uwuray по архитектуре, https-валидация, compose"
ok "normalize_node_image и docker-compose.yml: голый образ latest исключён"

# --- write_config_profile: X25519 ключи REALITY и их идемпотентность ----------
(
  NODE_DIR="$WORK/reality-keys"
  CERT_DIR="/etc/remna-certs"
  SCRIPT_DIR="$SRC"
  SELF_STEAL_HOST="usa1.example.com"
  HY_HOST="usa3.example.com"
  ENABLE_XHTTP=1
  XHTTP_SNI="www.gstatic.com"
  XHTTP_PATH="/api/v3/sync/r1"
  ENABLE_CDN=0
  CDN_TRANSPORT="ws"
  CDN_WS_PATH="/api/v1/stream"
  CDN_XHTTP_PATH="/api/v3/sync/c1"
  CDN_GRPC_PATH="/api/v4/stream"
  write_config_profile >/dev/null
  pk_vision="$(jq -r '.inbounds[] | select(.tag=="REALITY_VISION") | .streamSettings.realitySettings.privateKey' "$NODE_DIR/Multiselect.json")"
  sid_vision="$(jq -r '.inbounds[] | select(.tag=="REALITY_VISION") | .streamSettings.realitySettings.shortIds[0]' "$NODE_DIR/Multiselect.json")"
  pk_xhttp="$(jq -r '.inbounds[] | select(.tag=="REALITY_XHTTP") | .streamSettings.realitySettings.privateKey' "$NODE_DIR/Multiselect.json")"
  [[ -n "$pk_vision" && -n "$pk_xhttp" && "$pk_vision" != "$pk_xhttp" ]] \
    || fail "write_config_profile не сгенерировал независимые X25519 ключи REALITY"
  [[ "$sid_vision" =~ ^[0-9a-f]{8}$ ]] \
    || fail "write_config_profile: shortId не 8 hex-символов ($sid_vision)"
  node -e '
    const { createPrivateKey, createPublicKey } = require("node:crypto");
    // X25519 privateKey в Xray — 32 сырых байта. Оборачиваем в PKCS8 DER:
    // JWK с пустым x Node 24 отвергает (Invalid JWK OKP key).
    const prefix = Buffer.from("302e020100300506032b656e04220420", "hex");
    for (const b64 of process.argv.slice(1)) {
      const raw = Buffer.from(b64, "base64");
      if (raw.length !== 32) process.exit(1);
      const priv = createPrivateKey({ key: Buffer.concat([prefix, raw]), format: "der", type: "pkcs8" });
      const pub = createPublicKey(priv).export({ format: "jwk" });
      if (!pub.x || pub.x.length !== 43) process.exit(1);
    }
  ' -- "$pk_vision" "$pk_xhttp" "-GtSD1XDWxkwZUgqmAzNWaj4XGyw1P0p7ClRI6YHwl4" \
    || fail "X25519 privateKey не проходит проверку Remnawave resolveInboundAndPublicKey"
  # Повторный вызов обязан сохранить уже созданные ключи, а не вращать их.
  write_config_profile >/dev/null
  pk_vision_again="$(jq -r '.inbounds[] | select(.tag=="REALITY_VISION") | .streamSettings.realitySettings.privateKey' "$NODE_DIR/Multiselect.json")"
  [[ "$pk_vision_again" == "$pk_vision" ]] \
    || fail "повторный write_config_profile перезаписал существующий REALITY privateKey"
)
ok "write_config_profile: валидные X25519 ключи REALITY генерируются и сохраняются при повторе"

# --- Полный цикл panel_auto_setup против строгого мока Remnawave 3.x API ------
kv() { :; }

(
  # shellcheck disable=SC2034
  {
    DB="$WORK/rw3-state.json"
    cat > "$DB" <<'JSON'
{"profiles":[],"nodes":[],"hosts":[],"squads":[],"templates":[],"restarts":[],"enables":[]}
JSON
  }

  # Мок panel_api со строгими ограничениями Remnawave 3.x:
  # - securityLayer только DEFAULT | TLS | NONE («REALITY» → 400);
  # - непустой privateKey у REALITY inbound'ов;
  # - глобальный @@unique([tag]) у всех inbound'ов в БД (дубликат → 409);
  # - @unique по address и name у нод (повторный POST → 409).
  # shellcheck disable=SC2317,SC2329
  panel_api() {
    local method="$1" path="$2" body="${3:-}" out_file="$WORK/mock-resp.json" code_val="200"
    node - "$DB" "$method" "$path" "$body" "$out_file" <<'JS' > "$WORK/mock-code.txt"
const fs = require('node:fs');
const crypto = require('node:crypto');
const [dbPath, method, path, rawBody, outPath] = process.argv.slice(2);
const db = JSON.parse(fs.readFileSync(dbPath, 'utf8'));
const body = rawBody ? JSON.parse(rawBody) : {};
function syncProfileNodes(node) {
  for (const p of db.profiles) p.nodes = (p.nodes || []).filter(x => x.uuid !== node.uuid);
  const pid = node.configProfile && node.configProfile.activeConfigProfileUuid;
  const p = db.profiles.find(x => x.uuid === pid);
  if (p) {
    p.nodes = p.nodes || [];
    p.nodes.push({ uuid: node.uuid, name: node.name, countryCode: node.countryCode || 'XX' });
  }
}
const reply = (code, obj) => {
  fs.writeFileSync(outPath, JSON.stringify(obj));
  process.stdout.write(String(code));
  fs.writeFileSync(dbPath, JSON.stringify(db, null, 2));
  process.exit(0);
};

if (method === 'GET' && path === '/config-profiles') {
  reply(200, { response: { total: db.profiles.length, configProfiles: db.profiles } });
}
const inbMatch = path.match(/^\/config-profiles\/([^/]+)\/inbounds$/);
if (method === 'GET' && inbMatch) {
  const p = db.profiles.find(x => x.uuid === inbMatch[1]);
  reply(p ? 200 : 404, p ? { response: { total: p.inbounds.length, inbounds: p.inbounds } } : { message: 'Not found' });
}
if ((method === 'POST' || method === 'PATCH') && path === '/config-profiles') {
  const existing = method === 'PATCH' ? db.profiles.find(x => x.uuid === body.uuid) : null;
  if (method === 'PATCH' && !existing) reply(404, { message: 'Profile not found' });
  if (method === 'POST' && db.profiles.some(x => x.name === body.name)) {
    reply(409, { message: 'Config profile already exists' });
  }
  const inboundsCfg = (body.config && body.config.inbounds) || [];
  for (const inb of inboundsCfg) {
    if (inb.streamSettings && inb.streamSettings.realitySettings && !inb.streamSettings.realitySettings.privateKey) {
      reply(400, { message: `Empty REALITY privateKey in ${inb.tag}` });
    }
    const taken = db.profiles
      .filter(p => !existing || p.uuid !== existing.uuid)
      .some(p => p.inbounds.some(i => i.tag === inb.tag));
    if (taken) reply(409, { message: `Inbounds with same tag already exists: ${inb.tag}` });
  }
  const builtInbounds = inboundsCfg.map(inb => {
    const prev = existing && existing.inbounds.find(i => i.tag === inb.tag);
    return { uuid: prev ? prev.uuid : crypto.randomUUID(), tag: inb.tag, type: inb.protocol };
  });
  if (existing) {
    existing.name = body.name;
    existing.config = body.config;
    existing.inbounds = builtInbounds;
    reply(200, { response: existing });
  } else {
    const created = { uuid: crypto.randomUUID(), name: body.name, config: body.config, inbounds: builtInbounds };
    db.profiles.push(created);
    reply(201, { response: created });
  }
}
if (method === 'GET' && path === '/nodes') {
  reply(200, { response: db.nodes });
}
if (method === 'POST' && path === '/nodes') {
  if (db.nodes.some(n => n.address === body.address)) reply(409, { message: 'Node with this address already exists' });
  if (db.nodes.some(n => n.name === body.name)) reply(409, { message: 'Node with this name already exists' });
  const created = { uuid: crypto.randomUUID(), ...body, isDisabled: false };
  db.nodes.push(created);
  syncProfileNodes(created);
  reply(201, { response: created });
}
if (method === 'PATCH' && path === '/nodes') {
  const n = db.nodes.find(x => x.uuid === body.uuid);
  if (!n) reply(404, { message: 'Node not found' });
  Object.assign(n, body);
  syncProfileNodes(n);
  reply(200, { response: n });
}
const enableMatch = path.match(/^\/nodes\/([^/]+)\/actions\/enable$/);
if (method === 'POST' && enableMatch) {
  const n = db.nodes.find(x => x.uuid === enableMatch[1]);
  if (n) n.isDisabled = false;
  db.enables.push(enableMatch[1]);
  reply(200, { response: { eventSent: true } });
}
const restartMatch = path.match(/^\/nodes\/([^/]+)\/actions\/restart$/);
if (method === 'POST' && restartMatch) {
  db.restarts.push({ uuid: restartMatch[1], forceRestart: body.forceRestart });
  // Реальный Remnawave 3.x отвечает 202 без содержательного тела.
  reply(202, {});
}
if (method === 'GET' && path === '/hosts') {
  reply(200, { response: db.hosts });
}
if ((method === 'POST' || method === 'PATCH') && path === '/hosts') {
  const allowedLayers = ['DEFAULT', 'TLS', 'NONE'];
  if (body.securityLayer && !allowedLayers.includes(body.securityLayer)) {
    reply(400, { message: `Invalid securityLayer: ${body.securityLayer}` });
  }
  if (method === 'PATCH') {
    const h = db.hosts.find(x => x.uuid === body.uuid);
    if (!h) reply(404, { message: 'Host not found' });
    Object.assign(h, body);
    reply(200, { response: h });
  } else {
    const created = { uuid: crypto.randomUUID(), ...body };
    db.hosts.push(created);
    reply(201, { response: created });
  }
}
if (method === 'GET' && path === '/internal-squads') {
  reply(200, { response: { total: db.squads.length, internalSquads: db.squads } });
}
if (method === 'POST' && path === '/internal-squads') {
  const s = { uuid: crypto.randomUUID(), name: body.name, inbounds: (body.inbounds || []).map(u => ({ uuid: u })) };
  db.squads.push(s);
  reply(201, { response: s });
}
if (method === 'PATCH' && path === '/internal-squads') {
  const s = db.squads.find(x => x.uuid === body.uuid);
  if (!s) reply(404, { message: 'Squad not found' });
  s.inbounds = (body.inbounds || []).map(u => ({ uuid: u }));
  reply(200, { response: s });
}
if (method === 'GET' && path === '/subscription-templates') {
  reply(200, { response: { total: db.templates.length, templates: db.templates } });
}
if (method === 'POST' && path === '/subscription-templates') {
  if (!/^[A-Za-z0-9_ -]+$/.test(body.name) || body.name === 'Default') {
    reply(400, { message: `Invalid template name: ${body.name}` });
  }
  const t = { uuid: crypto.randomUUID(), name: body.name, templateType: body.templateType, templateJson: null };
  db.templates.push(t);
  reply(201, { response: t });
}
if (method === 'PATCH' && path === '/subscription-templates') {
  const t = db.templates.find(x => x.uuid === body.uuid);
  if (!t) reply(404, { message: 'Template not found' });
  t.templateJson = body.templateJson;
  reply(200, { response: t });
}
reply(404, { message: `Unhandled ${method} ${path}` });
JS
    code_val="$(cat "$WORK/mock-code.txt")"
    printf '%s' "$code_val" > "$(panel_http_code_file)"
    cat "$out_file"
    [[ "$code_val" =~ ^2[0-9][0-9]$ ]]
  }

  export NODE_DIR="$WORK/auto-node1"
  export CERT_DIR="/etc/remna-certs"
  export SCRIPT_DIR="$SRC"
  export REMNAWAVE_AUTO_SETUP=1
  export REMNAWAVE_PANEL_URL="https://panel.example.com"
  export REMNAWAVE_API_TOKEN="tok"
  export CF_MODE=1
  export BASE_DOMAIN="example.com"
  export PREFIX="usa"
  export VLESS_HOST="quiet-otter.example.com"
  export SELF_STEAL_HOST="quiet-otter.example.com"
  export HY_HOST="brisk-lantern.example.com"
  export ENABLE_XHTTP=1
  export XHTTP_SNI="www.gstatic.com"
  export XHTTP_PATH="/api/v3/sync/aabbccdd"
  export ENABLE_CDN=1
  export CDN_HOST="cdn.example.com"
  export CDN_TRANSPORT="ws"
  export CDN_WS_PATH="/api/v1/11223344"
  export CDN_XHTTP_PATH="/api/v3/sync/c1"
  export CDN_GRPC_PATH="/api/v4/stream"
  export SERVER_IP="203.0.113.10"
  export NODE_API_PORT=2222
  export XRAY_TEMPLATE_CHOICE="standard"

  # 1. Свежая установка Node 1. В панели уже есть чужой «Premium»-отряд:
  #    автонастройка обязана создать/обновить Default-Squad, а не взять первый.
  jq '.squads = [{"uuid":"premium-uuid","name":"Premium","inbounds":[{"uuid":"premium-inbound"}]}]' \
    "$DB" > "$DB.tmp" && mv "$DB.tmp" "$DB"
  write_config_profile >/dev/null
  cp "$SRC/Xray_template.json" "$NODE_DIR/Xray_template.json"
  if ! panel_auto_setup >"$WORK/auto.log" 2>&1; then
    cat "$WORK/auto.log" >&2
    cp "$DB" /tmp/auto-db.json 2>/dev/null || true
    fail "panel_auto_setup упал на чистой Remnawave 3.x БД"
  fi
  [[ -n "${PANEL_NODE_UUID:-}" ]] || fail "PANEL_NODE_UUID не заполнен после panel_auto_setup"
  panel_trigger_node_start "$PANEL_NODE_UUID" >/dev/null
  [[ "$(jq '.nodes | length' "$DB")" == "1" ]] || fail "ожидалась 1 созданная нода"
  [[ "$(jq '.hosts | length' "$DB")" == "5" ]] || fail "ожидалось 5 хостов (4 скрытых + 1 видимый), получено $(jq '.hosts | length' "$DB")"
  [[ "$(jq '[.hosts[] | select(.isHidden == true)] | length' "$DB")" == "4" ]] || fail "ожидалось 4 скрытых хоста"
  [[ "$(jq '[.hosts[] | select(.isHidden == true and .tags == ["QUIET_OTTER_631F"])] | length' "$DB")" == "4" ]] \
    || fail "скрытые хосты Node 1 должны иметь уникальный тег QUIET_OTTER_631F, а не общий USA: $(jq -c '[.hosts[].tags]' "$DB")"
  [[ "$(jq '[.hosts[] | select((.tags // []) | index("USA"))] | length' "$DB")" == "0" ]] \
    || fail "остался захардкоженный тег USA у хостов"
  [[ "$(jq '[.templates[] | select(.name == "XRAY standard quiet-otter" and .templateJson.routing.balancers[0].tag == "QUIET_OTTER_631F" and .templateJson.remnawave.injectHosts[0].selector.pattern == "^QUIET_OTTER_631F$")] | length' "$DB")" == "1" ]] \
    || fail "шаблон XRAY standard quiet-otter не переписал тег балансировки под QUIET_OTTER_631F"
  [[ "$(jq '[.hosts[] | select(.isHidden == false and (.xrayJsonTemplateUuid != null))] | length' "$DB")" == "1" ]] \
    || fail "видимый виртуальный хост не связан с XRAY_JSON шаблоном"
  [[ "$(jq '.squads | length' "$DB")" == "2" ]] || fail "Default-Squad не создан рядом с чужим Premium"
  [[ "$(jq '[.squads[] | select(.name == "Default-Squad") | .inbounds | length][0]' "$DB")" == "4" ]] \
    || fail "Default-Squad не создан с 4 inbound'ами"
  [[ "$(jq '[.squads[] | select(.name == "Premium") | .inbounds | length][0]' "$DB")" == "1" ]] \
    || fail "автонастройка изменила чужой Premium-отряд"
  [[ "$(jq '.restarts | length' "$DB")" == "1" ]] || fail "panel_trigger_node_start не вызвал /actions/restart (202 не должен ретраиться)"

  # 2. Повторный запуск на той же ноде со сменой порта и isDisabled=true
  jq '.nodes[0].isDisabled = true' "$DB" > "$DB.tmp" && mv "$DB.tmp" "$DB"
  NODE_API_PORT=34567
  panel_auto_setup >/dev/null || fail "повторный panel_auto_setup со сменой порта упал"
  [[ "$(jq '.nodes | length' "$DB")" == "1" ]] || fail "повторный запуск продублировал ноду"
  [[ "$(jq '.nodes[0].port' "$DB")" == "34567" ]] || fail "порт существующей ноды не обновился"
  [[ "$(jq '.nodes[0].isDisabled' "$DB")" == "false" ]] || fail "отключённая нода не была включена обратно"
  [[ "$(jq '.profiles | length' "$DB")" == "1" ]] || fail "повторный запуск продублировал Config Profile"
  [[ "$(jq '.hosts | length' "$DB")" == "5" ]] || fail "повторный запуск продублировал хосты"

  # 3. Вторая нода + большой split-шаблон (>30 КБ, проверка буфера mawk + write_xray_template)
  NODE_DIR="$WORK/auto-node2"
  VLESS_HOST="amber-falcon.example.com"
  SELF_STEAL_HOST="amber-falcon.example.com"
  HY_HOST="silver-birch.example.com"
  CDN_HOST="cdn-99aa11.example.com"
  SERVER_IP="198.51.100.42"
  NODE_API_PORT=41234
  XRAY_TEMPLATE_CHOICE="split"
  write_config_profile >/dev/null
  # Намеренно не копируем Xray_template.json вручную: panel_upsert_subscription_template
  # обязан вызвать write_xray_template сам, распарсить 32 КБ JSON5 и привязать к хосту.
  panel_auto_setup >/dev/null || fail "установка второй ноды со split-шаблоном упала"
  [[ "$(jq '.nodes | length' "$DB")" == "2" ]] || fail "вторая нода не создана в панели"
  [[ "$(jq '[.hosts[] | select(.isHidden == true and .tags == ["AMBER_FALCON_C34B"])] | length' "$DB")" == "4" ]] \
    || fail "скрытые хосты второй ноды не получили изолированный тег AMBER_FALCON_C34B"
  [[ "$(jq '[.templates[] | select(.name == "XRAY split amber-falcon" and .templateJson.routing.balancers[0].tag == "AMBER_FALCON_C34B" and .templateJson.remnawave.injectHosts[0].selector.pattern == "^AMBER_FALCON_C34B$")] | length' "$DB")" == "1" ]] \
    || fail "шаблон XRAY split amber-falcon не создан с тегом AMBER_FALCON_C34B"
  [[ "$(jq '[.hosts[] | select(.isHidden == false) | .xrayJsonTemplateUuid] | unique | length' "$DB")" == "2" ]] \
    || fail "видимые хосты разных нод должны ссылаться на собственные XRAY_JSON шаблоны"
  [[ "$(jq '[.squads[] | select(.name == "Default-Squad") | .inbounds | length][0]' "$DB")" == "8" ]] \
    || fail "Internal Squad затёр inbound'ы первой ноды вместо объединения: $(jq -c '[.squads[] | {name, n: (.inbounds|length)}]' "$DB")"

  # 3b. Третья нода с тем же PREFIX/хостом и другим IP не должна перезаписать
  #     первую: профиль уже назначен ноде quiet-otter, а на новом IP ноды нет.
  NODE_DIR="$WORK/auto-node-conflict"
  VLESS_HOST="quiet-otter.example.com"
  SELF_STEAL_HOST="quiet-otter.example.com"
  HY_HOST="brisk-lantern.example.com"
  CDN_HOST="cdn.example.com"
  SERVER_IP="198.51.100.99"
  NODE_API_PORT=45678
  XRAY_TEMPLATE_CHOICE="standard"
  write_config_profile >/dev/null
  if panel_auto_setup >/dev/null 2>&1; then
    fail "panel_auto_setup: конфликт имени/профиля не остановил установку"
  fi
  [[ "$(jq -r '.nodes[] | select(.name == "node-quiet-otter.example.com") | .address' "$DB")" == "203.0.113.10" ]] \
    || fail "конфликт перезаписал address первой ноды"
  [[ "$(jq '.profiles | length' "$DB")" == "2" ]] \
    || fail "конфликт создал/перезаписал профиль: $(jq -c '[.profiles[].name]' "$DB")"
  [[ "$(jq '.hosts | length' "$DB")" == "10" ]] \
    || fail "конфликт перезаписал/продублировал хосты: $(jq '.hosts | length' "$DB")"
  ok "panel_auto_setup: конфликт имени/профиля не перезаписывает чужую ноду"

  # 4. Отказ 403 на /subscription-templates (нет права subscription-template:*):
  #    panel_check_connection обязан ловить его на шаге 1, а panel_auto_setup —
  #    возвращать ненулевой код и называть subscription-template:*, а не молчать.
  # shellcheck disable=SC2317,SC2329
  panel_api() {
    if [[ "$2" == /subscription-templates* || "$2" == /templates* ]]; then
      printf '403' > "$(panel_http_code_file)"
      printf '%s' '{"message":"Forbidden resource","code":"A040"}'
      return 1
    fi
    printf '200' > "$(panel_http_code_file)"
    printf '%s' '{"response":{"total":0,"configProfiles":[],"internalSquads":[],"nodes":[],"hosts":[]}}'
    return 0
  }
  if panel_check_connection; then
    fail "panel_check_connection пропустил отсутствие доступа к subscription-templates"
  fi
  [[ "$PANEL_CONN_REASON" == "scope" && "$PANEL_CONN_DETAIL" == *"subscription-templates"* ]] \
    || fail "panel_check_connection не указал subscription-templates: $PANEL_CONN_REASON / $PANEL_CONN_DETAIL"
  [[ "$(panel_connection_hint)" == *"subscription-template:*"* ]] \
    || fail "panel_connection_hint не подсказывает право subscription-template:*"
  # shellcheck disable=SC2317,SC2329
  warn() { printf '▲ %s\n' "$*"; }
  # shellcheck disable=SC2317,SC2329
  note() { printf '   %s\n' "$*"; }
  out_403=""
  if out_403="$(panel_upsert_subscription_template "standard" 2>&1)"; then
    fail "panel_upsert_subscription_template вернул 0 при HTTP 403"
  fi
  [[ "$out_403" == *"subscription-template:*"* ]] \
    || fail "ошибка создания шаблона не подсказывает право subscription-template:*: $out_403"
)
ok "panel_auto_setup: Remnawave 3.x (создание ноды, ключи REALITY, хосты, XRAY шаблон, squad, рестарт и 403 диагностика)"

# Проверка буфера mawk (>8192 байт с висячими запятыми в json5_to_json)
big_json5="$(awk 'BEGIN {
  printf "{\n  // comment\n  \"pad\": \"";
  for (i = 0; i < 12000; i++) printf "x";
  printf "\",\n  \"items\": [1, 2, ],\n}\n";
}')"
big_parsed="$(json5_to_json <<<"$big_json5" | jq -r '.items | length')" \
  || fail "json5_to_json упал на файле >8192 байт с висячими запятыми (лимит sprintf в mawk)"
[[ "$big_parsed" == "2" ]] || fail "json5_to_json повредил большой JSON5 ($big_parsed)"
ok "json5_to_json: шаблоны >8 КБ с комментариями и висячими запятыми не режутся в mawk"

# --- Порядок шага «Нода Remnawave»: сначала нода в панели, затем SECRET_KEY и Docker
# Секция ищется по названию, а не по номеру: номера шагов сдвигаются, когда
# добавляется новый (так появился шаг WARP), а порядок внутри секции — нет.
step9="$(awk '/^step [0-9]+ "Нода Remnawave/{flag=1} /^step [0-9]+ "(Проверка|WARP)/{if(flag) flag=0} flag' "$SRC/lib/90-main.sh")"
line_auto="$(printf '%s\n' "$step9" | grep -n 'panel_auto_setup' | head -1 | cut -d: -f1)"
line_secret="$(printf '%s\n' "$step9" | grep -n 'ask_secret SECRET_RAW' | head -1 | cut -d: -f1)"
line_pull="$(printf '%s\n' "$step9" | grep -n 'docker compose pull' | head -1 | cut -d: -f1)"
line_start="$(printf '%s\n' "$step9" | grep -n 'panel_trigger_node_start' | head -1 | cut -d: -f1)"
[[ -n "$line_auto" && -n "$line_secret" && -n "$line_pull" && -n "$line_start" ]] \
  || fail "не найдены ключевые вызовы на шаге 9 ($line_auto/$line_secret/$line_pull/$line_start)"
(( line_auto < line_secret && line_secret < line_pull && line_pull < line_start )) \
  || fail "нарушен порядок шага 9: panel_auto_setup($line_auto) → SECRET_KEY($line_secret) → pull($line_pull) → sync($line_start)"
ok "шаг «Нода Remnawave»: нода создаётся в панели ДО запроса SECRET_KEY и docker compose pull"

# --- Атомарная запись управляемых файлов (temp + mv) ------------------------
atomic_dir="$WORK/atomic"
mkdir -p "$atomic_dir"
target="$atomic_dir/target.conf"
printf 'old\n' > "$target"
write_atomic "$target" 600 <<'EOF'
new-line-1
new-line-2
EOF
[[ "$(cat "$target")" == $'new-line-1\nnew-line-2' ]] || fail "write_atomic не записал содержимое"
[[ "$(stat -c '%a' "$target")" == 600 ]] || fail "write_atomic не выставил права 0600"
[[ -z "$(find "$atomic_dir" -name '.*.tmp.*' -o -name '*.tmp.*')" ]] \
  || fail "write_atomic оставил временные файлы: $(find "$atomic_dir" -name '.*.tmp.*' -o -name '*.tmp.*')"
# Ошибка записи (путь проходит через обычный файл) не портит цель.
blocker="$atomic_dir/blocker"
printf 'keep\n' > "$blocker"
if write_atomic "$blocker/sub/file" 644 <<<'x' 2>/dev/null; then
  fail "write_atomic счёл успехом запись по недоступному пути"
fi
[[ "$(cat "$blocker")" == keep ]] || fail "write_atomic повредил существующий файл при ошибке"
ok "write_atomic: содержимое, права 0600, без временных файлов, ошибка не портит цель"

# render_caddyfile пишет Caddyfile атомарно: рядом не остаются *.tmp.*.
CADDYFILE_PATH="$atomic_dir/Caddyfile"
SELF_STEAL_HOST="test.local"
SELF_STEAL_ROOT="$WORK/www"
CERT_DIR="$WORK/certs"
SELF_STEAL_TLS_PORT=9443
SELF_STEAL_HTTP_PORT=""
ENABLE_XHTTP=0
ENABLE_CDN=0
render_caddyfile || fail "render_caddyfile завершился с ошибкой"
[[ -s "$CADDYFILE_PATH" ]] || fail "render_caddyfile не создал Caddyfile"
[[ -z "$(find "$atomic_dir" -name '*.tmp.*' -o -name '.*.tmp.*')" ]] \
  || fail "render_caddyfile оставил временный файл: $(find "$atomic_dir" -name '*.tmp.*' -o -name '.*.tmp.*')"
grep -qF "redir https://test.local{uri} permanent" "$CADDYFILE_PATH" \
  || fail "Caddyfile после атомарной записи потерял редирект"
ok "render_caddyfile: Caddyfile пишется через временный файл + mv"

# --- selfcheck.sh: уведомления при проблемах и --notify-test ----------------
mkdir -p "$WORK/fakebin"
cat > "$WORK/fakebin/curl" <<'CURLSTUB'
#!/usr/bin/env bash
for ((i = 1; i <= $#; i++)); do
  if [[ "${!i}" == "-K" ]]; then
    j=$((i + 1))
    cat "${!j}" >> "$CURL_LOG" 2>/dev/null || true
  fi
done
printf 'ARGS %s\n' "$*" >> "$CURL_LOG"
exit 0
CURLSTUB
chmod +x "$WORK/fakebin/curl"

curl_log="$WORK/curl-telegram.log"
if ! out="$(PATH="$WORK/fakebin:$PATH" CURL_LOG="$curl_log" ENV_STORE="$WORK/no-env" \
    SELFCHECK_TELEGRAM_BOT_TOKEN=test-token SELFCHECK_TELEGRAM_CHAT_ID=42 \
    bash "$SRC/selfcheck.sh" --notify-test 2>&1)"; then
  fail "selfcheck --notify-test (Telegram) завершился с ошибкой: $out"
fi
[[ "$out" == *"Тестовое уведомление отправлено"* ]] || fail "selfcheck --notify-test не сообщил об отправке: $out"
grep -q 'api.telegram.org/bot' "$curl_log" || fail "selfcheck --notify-test не сформировал запрос к Telegram"
grep -q 'chat_id=42' "$curl_log" || fail "selfcheck --notify-test не передал chat_id"

curl_log2="$WORK/curl-webhook.log"
rc=0
PATH="$WORK/fakebin:$PATH" CURL_LOG="$curl_log2" ENV_STORE="$WORK/no-env" \
  CERT_DIR="$WORK/no-certs" SELFCHECK_WEBHOOK_URL="https://example.invalid/hook" \
  bash "$SRC/selfcheck.sh" --quiet >/dev/null 2>&1 || rc=$?
[[ "$rc" == 2 ]] || fail "selfcheck с отсутствующим CERT_DIR должен вернуть 2, а не $rc"
grep -q 'https://example.invalid/hook' "$curl_log2" || fail "selfcheck не отправил webhook при ошибке"
grep -q '"text"' "$curl_log2" || fail "selfcheck webhook без JSON-поля text"
grep -q 'FAIL:' "$curl_log2" || fail "selfcheck webhook не содержит описания проблем"
help_out="$(bash "$SRC/selfcheck.sh" -h)"
[[ "$help_out" == *"--notify-test"* && "$help_out" != *"set -u"* ]] \
  || fail "selfcheck -h печатает не только справку: $help_out"
ok "selfcheck.sh: Telegram/webhook-уведомления при проблемах, --notify-test и справка"

# --- selfcheck.sh: контейнер remnanode через docker inspect ----------------
cat > "$WORK/fakebin/docker" <<'DOCKERSTUB'
#!/usr/bin/env bash
if [[ "${1:-}" == inspect ]]; then
  printf '%s\n' "${DOCKER_INSPECT_OUT:-running 0}"
  exit "${DOCKER_INSPECT_RC:-0}"
fi
exit 0
DOCKERSTUB
chmod +x "$WORK/fakebin/docker"

# run_selfcheck_docker <вывод docker inspect> <код возврата> [NODE_IMAGE]
run_selfcheck_docker() {
  local out rc=0
  out="$(PATH="$WORK/fakebin:$PATH" ENV_STORE="$WORK/no-env" CERT_DIR="$WORK/no-certs" \
    NODE_IMAGE="${3:-}" \
    SELFCHECK_WEBHOOK_URL= SELFCHECK_TELEGRAM_BOT_TOKEN= SELFCHECK_TELEGRAM_CHAT_ID= \
    DOCKER_INSPECT_OUT="$1" DOCKER_INSPECT_RC="${2:-0}" \
    bash "$SRC/selfcheck.sh" 2>&1)" || rc=$?
  printf '%s\n' "$out"
  return "$rc"
}

out="$(run_selfcheck_docker 'running 0' 0)" || true
[[ "$out" == *"✔ контейнер remnanode запущен"* ]] \
  || fail "selfcheck не подтвердил запущенный контейнер remnanode: $out"
[[ "$out" == *"✔ перезапусков контейнера remnanode: 0"* ]] \
  || fail "selfcheck не показывает 0 перезапусков: $out"

out="$(run_selfcheck_docker 'exited 0' 0)" || true
[[ "$out" == *"✖ контейнер remnanode не запущен (статус: exited)"* ]] \
  || fail "selfcheck не сообщает о не запущенном контейнере: $out"

out="$(run_selfcheck_docker 'running 5' 0)" || true
[[ "$out" == *"▲ контейнер remnanode перезапускался 5 раз"* ]] \
  || fail "selfcheck не предупреждает о 5 перезапусках: $out"

out="$(run_selfcheck_docker 'running 12' 0)" || true
[[ "$out" == *"✖ контейнер remnanode перезапускался 12 раз"* ]] \
  || fail "selfcheck не считает 12 перезапусков ошибкой: $out"

out="$(run_selfcheck_docker 'Error response from daemon: No such object: remnanode' 1)" || true
[[ "$out" == *"✖ контейнер remnanode не найден"* ]] \
  || fail "selfcheck не сообщает об отсутствующем контейнере: $out"

out="$(run_selfcheck_docker 'running 1' 0)" || true
[[ "$out" == *"✔ перезапусков контейнера remnanode: 1"* ]] \
  || fail "одиночный перезапуск не должен считаться проблемой: $out"

out="$(run_selfcheck_docker 'running 0 remnawave/node:3.4.4' 0 'remnawave/node:3.4.4')" || true
[[ "$out" == *"✔ образ контейнера remnanode совпадает с NODE_IMAGE"* ]] \
  || fail "selfcheck не подтверждает совпадение образа: $out"

out="$(run_selfcheck_docker 'running 0 remnawave/node:3.3.0' 0 'remnawave/node:3.4.4')" || true
[[ "$out" == *"▲ контейнер remnanode запущен с образом remnawave/node:3.3.0, а NODE_IMAGE=remnawave/node:3.4.4"* ]] \
  || fail "selfcheck не предупреждает о дрейфе образа: $out"
ok "selfcheck.sh: контейнер remnanode — статус, перезапуски (0/1/5/12), дрейф образа и отсутствие контейнера"

# Календарь таймера: допустимое выражение и отказ на мусоре/инъекции.
expect_valid   selfcheck_calendar_valid '*-*-* 06:15:00'
expect_valid   selfcheck_calendar_valid 'daily'
expect_invalid selfcheck_calendar_valid ''
expect_invalid selfcheck_calendar_valid $'*-*-* 06:15:00\nExecStart=/bin/sh'
expect_invalid selfcheck_calendar_valid '*-*-* 06:15:00; rm -rf /'
ok "selfcheck_calendar_valid: принимает OnCalendar, отвергает перенос строки и инъекцию"

printf 'все проверки функций установщика прошли\n'
