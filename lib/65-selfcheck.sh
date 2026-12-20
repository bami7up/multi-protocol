# --- Периодический selfcheck: копия скрипта и systemd-таймер ---

selfcheck_calendar_valid() {
  local c="${1:-}"
  [[ -n "$c" && ${#c} -le 64 && "$c" =~ ^[0-9A-Za-z*:,./\ -]+$ ]]
}

# Ставит копию selfcheck.sh в /usr/local/bin/remnanode-selfcheck и ежедневный
# таймер remnanode-selfcheck.timer. Скрипт сам читает ENV_STORE (там же токены
# уведомлений), поэтому таймеру не нужно окружение systemd, кроме пути к файлу.
selfcheck_install_timer() {
  local enabled src tmp="" dst="$SELFCHECK_BIN" calendar store
  enabled="$(parse_bool "${SELFCHECK_TIMER:-y}" 1)"
  if (( ! enabled )); then
    if [[ -d /run/systemd/system ]] && have systemctl; then
      selfcheck_remove_timer
    fi
    note "Таймер selfcheck отключён (SELFCHECK_TIMER=n)."
    return 0
  fi
  if [[ ! -d /run/systemd/system ]] || ! have systemctl; then
    warn "systemd недоступен — таймер selfcheck не установлен (selfcheck.sh можно запускать вручную)."
    return 0
  fi

  if [[ -r "$SCRIPT_DIR/selfcheck.sh" ]]; then
    src="$SCRIPT_DIR/selfcheck.sh"
  else
    tmp="$(mktemp)" || return 1
    if ! retry 3 5 curl -fsSL "$SELFCHECK_RAW_URL" -o "$tmp"; then
      rm -f -- "$tmp"
      warn "Не удалось скачать selfcheck.sh ($SELFCHECK_RAW_URL) — таймер не установлен."
      return 0
    fi
    src="$tmp"
  fi
  if ! bash -n "$src"; then
    [[ -n "$tmp" ]] && rm -f -- "$tmp"
    warn "selfcheck.sh не прошёл проверку синтаксиса — таймер не установлен."
    return 0
  fi
  if ! write_atomic "$dst" 755 < "$src"; then
    [[ -n "$tmp" ]] && rm -f -- "$tmp"
    warn "Не удалось установить $dst — таймер selfcheck не установлен."
    return 0
  fi
  [[ -n "$tmp" ]] && rm -f -- "$tmp"

  calendar="${SELFCHECK_ON_CALENDAR:-}"
  if ! selfcheck_calendar_valid "$calendar"; then
    warn "SELFCHECK_ON_CALENDAR='$calendar' не похож на расписание systemd — использую '*-*-* 06:15:00'."
    calendar='*-*-* 06:15:00'
  fi
  # Путь к env-файлу попадает в unit: кавычка или перевод строки сломали бы
  # systemd-юнит, поэтому экзотическое значение заменяется на путь по умолчанию.
  store="$ENV_STORE"
  [[ -n "$store" && "$store" != *'"'* && "$store" != *$'\n'* && "$store" == /* ]] \
    || store=/root/remnanode.env

  if ! write_atomic "/etc/systemd/system/${SELFCHECK_SERVICE_NAME}.service" 644 <<EOF
[Unit]
Description=Remnawave node self-check (multi-protocol)
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=oneshot
Environment="ENV_STORE=$store"
ExecStart="$dst" --quiet
EOF
  then
    warn "Не удалось записать ${SELFCHECK_SERVICE_NAME}.service — таймер не установлен."
    return 0
  fi
  if ! write_atomic "/etc/systemd/system/${SELFCHECK_SERVICE_NAME}.timer" 644 <<EOF
[Unit]
Description=Daily Remnawave node self-check (multi-protocol)

[Timer]
OnCalendar=$calendar
RandomizedDelaySec=30m
Persistent=true

[Install]
WantedBy=timers.target
EOF
  then
    rm -f -- "/etc/systemd/system/${SELFCHECK_SERVICE_NAME}.service"
    warn "Не удалось записать ${SELFCHECK_SERVICE_NAME}.timer — таймер не установлен."
    return 0
  fi
  systemctl daemon-reload >/dev/null 2>&1 \
    || warn "systemctl daemon-reload завершился с ошибкой."
  systemctl enable --now "${SELFCHECK_SERVICE_NAME}.timer" >/dev/null 2>&1 \
    || warn "Не удалось включить ${SELFCHECK_SERVICE_NAME}.timer."
  ok "Таймер самопроверки установлен: ${SELFCHECK_SERVICE_NAME}.timer ($calendar; лог: journalctl -u ${SELFCHECK_SERVICE_NAME})"
  if [[ -n "${SELFCHECK_WEBHOOK_URL:-}${SELFCHECK_TELEGRAM_BOT_TOKEN:-}" ]]; then
    ok "Уведомления selfcheck настроены (проверка: $dst --notify-test)"
  else
    note "Уведомления selfcheck не настроены: задайте SELFCHECK_WEBHOOK_URL или SELFCHECK_TELEGRAM_BOT_TOKEN + SELFCHECK_TELEGRAM_CHAT_ID в $store и перезапустите установщик."
  fi
}

selfcheck_remove_timer() {
  systemctl disable --now "${SELFCHECK_SERVICE_NAME}.timer" >/dev/null 2>&1 || true
  rm -f -- "/etc/systemd/system/${SELFCHECK_SERVICE_NAME}.service" \
            "/etc/systemd/system/${SELFCHECK_SERVICE_NAME}.timer" \
            "$SELFCHECK_BIN"
  systemctl daemon-reload >/dev/null 2>&1 || true
}
