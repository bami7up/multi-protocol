#!/usr/bin/env bash
# Проверки надёжности установщика:
#   * снимок управляемых файлов перед изменениями (create_config_backup):
#     архив 0600, состав, ротация BACKUP_KEEP, отсутствие снимка на чистом сервере;
#   * безопасное восстановление снимка (restore_config_backup): dry-run,
#     восстановление без записи в /, отказ чужим путям и ссылкам;
#   * идемпотентность write_env_store и --no-save-token;
#   * ошибочная запись не портит существующий файл;
#   * проверка NODE_IMAGE/CUSTOM_CORE_URL идёт до записи env-файла.
# shellcheck disable=SC2030,SC2031,SC2317,SC2329
set -Eeuo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { printf '✖ %s\n' "$*" >&2; exit 1; }
ok()   { printf '✔ %s\n' "$*"; }

for f in "$SRC"/lib/*.sh; do
  [[ "$(basename "$f")" == "90-main.sh" ]] && continue
  # shellcheck source=/dev/null
  . "$f"
done
ok()   { printf '✔ %s\n' "$*"; }
warn() { printf '▲ %s\n' "$*" >&2; }
note() { :; }
log()  { :; }
die()  { printf 'die: %s\n' "$*" >&2; exit 1; }

# --- 1. create_config_backup ------------------------------------------------
mkdir -p "$WORK/fakebin"
cat > "$WORK/fakebin/ufw" <<'UFWSTUB'
#!/usr/bin/env bash
printf 'Status: active\n[ 1] 22/tcp ALLOW IN Anywhere\n'
UFWSTUB
chmod +x "$WORK/fakebin/ufw"

node_dir="$WORK/remnanode"
mkdir -p "$node_dir"
printf 'services: {}\n' > "$node_dir/docker-compose.yml"
printf 'SECRET_KEY=test\n' > "$node_dir/.env"
env_store="$WORK/remnanode.env"
printf 'export BASE_DOMAIN=%s\n' "'example.com'" > "$env_store"
caddy_file="$WORK/Caddyfile"
printf 'example.com {\n}\n' > "$caddy_file"

backup_dir="$WORK/backups"
mkdir -p "$backup_dir"
for n in 1 2 3 4 5 6; do
  printf 'old\n' > "$backup_dir/remnanode-backup-20000101-00000$n.tar.gz"
  touch -t 200001010000 "$backup_dir/remnanode-backup-20000101-00000$n.tar.gz"
done

backup_once() {
  (
    set -Eeuo pipefail
    NODE_DIR="$node_dir"
    ENV_STORE="$env_store"
    CADDYFILE_PATH="$caddy_file"
    BACKUP_DIR="$backup_dir"
    BACKUP_KEEP=5
    SELFCHECK_SERVICE_NAME="remnanode-test-absent"
    WARP_CONF="$WORK/absent-warp.conf"
    WARP_RP_FILTER_FILE="$WORK/absent-rp.conf"
    DRY_RUN=0
    have() { command -v "$1" >/dev/null 2>&1; }
    create_config_backup
  )
}

PATH="$WORK/fakebin:$PATH" backup_once > "$WORK/backup-out" 2>&1 \
  || fail "create_config_backup завершился ошибкой: $(cat "$WORK/backup-out")"

mapfile -t kept < <(find "$backup_dir" -maxdepth 1 -type f -name 'remnanode-backup-*.tar.gz' | sort)
[[ "${#kept[@]}" == 5 ]] || fail "ротация снимков: ожидалось 5 архивов, осталось ${#kept[@]}"
new_archive="$(find "$backup_dir" -maxdepth 1 -type f -name 'remnanode-backup-*.tar.gz' ! -name '*-20000101-*' | head -1)"
[[ -n "$new_archive" && -f "$new_archive" ]] || fail "новый снимок не найден в $backup_dir"
[[ "$(stat -c '%a' "$new_archive")" == 600 ]] || fail "снимок должен быть 0600, а не $(stat -c '%a' "$new_archive")"
[[ "$(stat -c '%a' "$backup_dir")" == 700 ]] || fail "каталог снимков должен быть 700, а не $(stat -c '%a' "$backup_dir")"
[[ -z "$(find "$backup_dir" -maxdepth 1 -type f -name '.*.tmp.*' -o -name '*.tmp.*')" ]] \
  || fail "после снимка остались временные файлы"

mkdir -p "$WORK/extract"
tar -xzf "$new_archive" -C "$WORK/extract"
[[ -f "$WORK/extract/ufw-rules.txt" ]] || fail "в снимке нет списка правил ufw"
grep -q '22/tcp ALLOW IN' "$WORK/extract/ufw-rules.txt" || fail "список правил ufw пуст"
extracted_node="$WORK/extract/${node_dir#/}"
[[ -f "$extracted_node/docker-compose.yml" && -f "$extracted_node/.env" ]] \
  || fail "в снимке нет NODE_DIR: $(tar -tzf "$new_archive" | tr '\n' ' ')"
extracted_env="$WORK/extract/${env_store#/}"
[[ -f "$extracted_env" ]] || fail "в снимке нет ENV_STORE"
extracted_caddy="$WORK/extract/${caddy_file#/}"
[[ -f "$extracted_caddy" ]] || fail "в снимке нет Caddyfile"
ok "create_config_backup: архив 0600, состав (NODE_DIR, env, Caddyfile, ufw) и ротация 6→5"

# На чистом сервере копировать нечего: каталог снимков не создаётся.
empty_backup="$WORK/empty-backups"
(
  set -Eeuo pipefail
  NODE_DIR="$WORK/absent-node-dir"
  ENV_STORE="$WORK/absent.env"
  CADDYFILE_PATH="$WORK/absent-Caddyfile"
  BACKUP_DIR="$empty_backup"
  BACKUP_KEEP=5
  SELFCHECK_SERVICE_NAME="remnanode-test-absent"
  WARP_CONF="$WORK/absent-warp.conf"
  WARP_RP_FILTER_FILE="$WORK/absent-rp.conf"
  DRY_RUN=0
  have() { return 1; }
  create_config_backup
)
[[ ! -e "$empty_backup" ]] || fail "на чистом сервере create_config_backup создал лишний каталог"
ok "create_config_backup: без управляемых файлов снимок не создаётся"

# --- 1b. restore_config_backup: безопасное восстановление -------------------
r_dir="$WORK/restore-srv/opt/remnanode"
r_env="$WORK/restore-srv/root/remnanode.env"
r_caddy="$WORK/restore-srv/etc/caddy/Caddyfile"
r_backups="$WORK/restore-backups"
mkdir -p "$r_dir" "$(dirname "$r_env")" "$(dirname "$r_caddy")"
printf 'services: restored-v1\n' > "$r_dir/docker-compose.yml"
printf 'OLD=1\n' > "$r_dir/.env"
chmod 600 "$r_dir/.env"
printf 'OLD=env\n' > "$r_env"
printf 'old-caddy\n' > "$r_caddy"
printf '#!/bin/sh\n' > "$r_dir/tool"
chmod 4755 "$r_dir/tool"

run_restore_env() { # <DRY_RUN> <архив> [доп. действие] — выполняет функцию в подоболочке
  (
    set -Eeuo pipefail
    NODE_DIR="$r_dir"
    ENV_STORE="$r_env"
    CADDYFILE_PATH="$r_caddy"
    BACKUP_DIR="$r_backups"
    BACKUP_KEEP=5
    SELFCHECK_SERVICE_NAME="remnanode-test-absent"
    WARP_CONF="$WORK/absent-warp.conf"
    WARP_RP_FILTER_FILE="$WORK/absent-rp.conf"
    DRY_RUN="$1"
    have() { return 1; }
    restore_config_backup "$2"
  )
}

(
  set -Eeuo pipefail
  NODE_DIR="$r_dir"
  ENV_STORE="$r_env"
  CADDYFILE_PATH="$r_caddy"
  BACKUP_DIR="$r_backups"
  BACKUP_KEEP=5
  SELFCHECK_SERVICE_NAME="remnanode-test-absent"
  WARP_CONF="$WORK/absent-warp.conf"
  WARP_RP_FILTER_FILE="$WORK/absent-rp.conf"
  DRY_RUN=0
  have() { return 1; }
  create_config_backup
) > "$WORK/restore-backup-out" 2>&1 \
  || fail "снимок для восстановления не создан: $(cat "$WORK/restore-backup-out")"
r_archive="$(find "$r_backups" -maxdepth 1 -type f -name 'remnanode-backup-*.tar.gz' | head -1)"
[[ -n "$r_archive" && -f "$r_archive" ]] || fail "архив для восстановления не найден"

had_root_ufw=0
if [[ -e /ufw-rules.txt ]]; then had_root_ufw=1; fi
printf 'CHANGED\n' > "$r_dir/docker-compose.yml"
printf 'CHANGED\n' > "$r_dir/.env"
printf 'CHANGED\n' > "$r_env"
printf 'CHANGED\n' > "$r_caddy"

run_restore_env 1 "$r_archive" > "$WORK/restore-dry-out" 2>&1 \
  || fail "--restore-backup --dry-run завершился ошибкой: $(cat "$WORK/restore-dry-out")"
[[ "$(cat "$r_dir/docker-compose.yml")" == CHANGED ]] \
  || fail "dry-run восстановления изменил файлы"
grep -qF '[dry-run] восстановить' "$WORK/restore-dry-out" \
  || fail "dry-run не показал план восстановления"

run_restore_env 0 "$r_archive" > "$WORK/restore-out" 2>&1 \
  || fail "восстановление из снимка завершилось ошибкой: $(cat "$WORK/restore-out")"
[[ "$(cat "$r_dir/docker-compose.yml")" == 'services: restored-v1' ]] \
  || fail "restore не восстановил docker-compose.yml"
[[ "$(cat "$r_dir/.env")" == 'OLD=1' ]] || fail "restore не восстановил .env ноды"
[[ "$(cat "$r_env")" == 'OLD=env' ]] || fail "restore не восстановил ENV_STORE"
[[ "$(cat "$r_caddy")" == 'old-caddy' ]] || fail "restore не восстановил Caddyfile"
[[ "$(stat -c '%a' "$r_dir/.env")" == 600 ]] || fail "restore не сохранил режим 0600 у .env"
[[ "$(stat -c '%a' "$r_dir/tool")" != *4* && "$(stat -c '%a' "$r_dir/tool")" == 755 ]] \
  || fail "restore сохранил suid у файла ($(stat -c '%a' "$r_dir/tool"))"
if (( had_root_ufw == 0 )); then
  [[ ! -e /ufw-rules.txt ]] || fail "restore создал ufw-rules.txt в корне /"
fi
grep -qF 'Правила UFW автоматически не восстанавливаются' "$WORK/restore-out" \
  || fail "restore не предупредил, что правила UFW не применяются"
ok "restore_config_backup: dry-run, восстановление файлов/режимов и ufw-rules.txt не в /"

# Чужой путь в архиве (вне управляемых) отвергается до записи.
mkdir -p "$WORK/bad-extra/etc"
printf 'evil\n' > "$WORK/bad-extra/etc/evil.txt"
printf 'x\n' > "$WORK/bad-extra/ufw-rules.txt"
tar -czf "$WORK/bad-extra.tar.gz" -C "$WORK/bad-extra" ufw-rules.txt etc/evil.txt
if run_restore_env 0 "$WORK/bad-extra.tar.gz" > "$WORK/bad-extra-out" 2>&1; then
  fail "restore принял архив с путём вне управляемых"
fi
[[ ! -e /etc/evil.txt ]] || fail "restore записал файл вне управляемых путей"
if (
  set -Eeuo pipefail
  NODE_DIR=/etc
  ENV_STORE="$r_env"
  CADDYFILE_PATH="$r_caddy"
  SELFCHECK_SERVICE_NAME="remnanode-test-absent"
  WARP_CONF="$WORK/absent-warp.conf"
  WARP_RP_FILTER_FILE="$WORK/absent-rp.conf"
  DRY_RUN=0
  have() { return 1; }
  restore_config_backup "$WORK/bad-extra.tar.gz"
) > "$WORK/bad-node-dir-out" 2>&1; then
  fail "restore с NODE_DIR=/etc открыл пути вне управляемых"
fi

# Ссылка вместо файла в разрешённом пути отвергается.
mkdir -p "$WORK/bad-link/files/${r_dir#/}"
printf 'x\n' > "$WORK/bad-link/ufw-rules.txt"
ln -s /etc/passwd "$WORK/bad-link/files/${r_dir#/}/docker-compose.yml"
tar -czf "$WORK/bad-link.tar.gz" -C "$WORK/bad-link" ufw-rules.txt \
  -C "$WORK/bad-link/files" "${r_dir#/}/docker-compose.yml"
printf 'KEEP\n' > "$r_dir/docker-compose.yml"
if run_restore_env 0 "$WORK/bad-link.tar.gz" > "$WORK/bad-link-out" 2>&1; then
  fail "restore принял архив со ссылкой вместо файла"
fi
[[ "$(cat "$r_dir/docker-compose.yml")" == KEEP ]] \
  || fail "отвергнутый архив со ссылкой изменил файл"
ok "restore_config_backup: чужой путь и ссылка в снимке отвергаются"

# --- 2. write_env_store: идемпотентность и --no-save-token -------------------
write_store() { # <SAVE_TOKENS> <файл>
  (
    set -Eeuo pipefail
    SERVER_IP=203.0.113.10
    BASE_DOMAIN=example.com
    PREFIX=usa
    VLESS_HOST=usa1.example.com
    HY_HOST=usa3.example.com
    ACME_EMAIL=admin@example.com
    SELF_STEAL_HOST=usa1.example.com
    VISION_SNI=usa1.example.com
    ENABLE_XHTTP=1
    XHTTP_SNI=www.gstatic.com
    XHTTP_PATH=/api/v3/sync/r1
    REALITY_MIN_CLIENT_VER=0.0.0
    XHTTP_TARGET=www.gstatic.com:443
    ACME_METHOD=auto
    XRAY_LOG_DIR=/var/log/remnanode/xray
    ENABLE_CDN=0
    ENABLE_WARP=0
    PANEL_IP=203.0.113.10
    NODE_API_PORT=2222
    NODE_IMAGE=remnawave/node:3.4.4
    CUSTOM_CORE_URL=""
    NODE_TAG=USA
    SELF_STEAL_TEMPLATE=vaultdrop
    SELF_STEAL_TEMPLATE_URL=""
    XRAY_TEMPLATE_CHOICE=standard
    CF_MODE=1
    QUICK_SETUP=0
    CLOUDFLARE_API_TOKEN=cf-secret
    CLOUDFLARE_ZONE=example.com
    REMNAWAVE_AUTO_SETUP=0
    REMNAWAVE_PANEL_URL=https://panel.example.com
    REMNAWAVE_API_TOKEN=panel-secret
    SELFCHECK_WEBHOOK_URL=""
    SELFCHECK_TELEGRAM_BOT_TOKEN=""
    SELFCHECK_TELEGRAM_CHAT_ID=""
    SAVE_TOKENS="$1"
    ENV_STORE="$2"
    write_env_store
  ) >/dev/null 2>&1
}

env1="$WORK/env1"
env2="$WORK/env2"
env3="$WORK/env3"
write_store 1 "$env1" || fail "write_env_store (1) завершился ошибкой"
write_store 1 "$env2" || fail "повторный write_env_store завершился ошибкой"
cmp -s "$env1" "$env2" || fail "повторная запись env-файла даёт другой результат (не идемпотентна)"
[[ "$(stat -c '%a' "$env1")" == 600 ]] || fail "env-файл должен быть 0600"
grep -qF 'export CLOUDFLARE_API_TOKEN=cf-secret' "$env1" || fail "CLOUDFLARE_API_TOKEN не сохранён по умолчанию"
grep -qF 'export REMNAWAVE_API_TOKEN=panel-secret' "$env1" || fail "REMNAWAVE_API_TOKEN не сохранён по умолчанию"

write_store 0 "$env3" || fail "write_env_store с SAVE_TOKENS=0 завершился ошибкой"
if grep -q 'CLOUDFLARE_API_TOKEN\|REMNAWAVE_API_TOKEN' "$env3"; then
  fail "SAVE_TOKENS=0 (--no-save-token) всё равно записал токены в env-файл"
fi
grep -qF 'export BASE_DOMAIN=example.com' "$env3" || fail "SAVE_TOKENS=0 потерял остальные настройки"
ok "write_env_store: идемпотентна (0600), SAVE_TOKENS=0 не пишет токены на диск"

# --- 3. Ошибка записи не меняет существующий файл ---------------------------
target="$WORK/keep.conf"
printf 'keep\n' > "$target"
if write_atomic "$target/sub/file" 644 <<<'x' 2>/dev/null; then
  fail "write_atomic счёл успехом запись по недоступному пути"
fi
[[ "$(cat "$target")" == keep ]] || fail "ошибка записи изменила существующий файл"
ok "ошибка записи не меняет существующий файл"

# --- 4. Битый ввод отвергается до записи env-файла ---------------------------
main_file="$SRC/lib/90-main.sh"
line_image="$(grep -n 'Некорректная ссылка на образ' "$main_file" | head -1 | cut -d: -f1)"
line_core="$(grep -n 'CUSTOM_CORE_URL/--custom-core-url' "$main_file" | head -1 | cut -d: -f1)"
line_write="$(grep -n '^write_env_store$' "$main_file" | head -1 | cut -d: -f1)"
[[ -n "$line_image" && -n "$line_core" && -n "$line_write" ]] \
  || fail "не найдены проверки ввода или вызов write_env_store ($line_image/$line_core/$line_write)"
(( line_image < line_write && line_core < line_write )) \
  || fail "валидация ввода должна идти до write_env_store"
ok "валидация NODE_IMAGE и CUSTOM_CORE_URL выполняется до записи env-файла"

printf 'все проверки надёжности прошли\n'
