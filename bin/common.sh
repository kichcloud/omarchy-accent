#!/usr/bin/env bash
# Общие примитивы плагина. Подключается через source, не запускается напрямую.
# Публичный API: bin/install, bin/wallpaper-colors, bin/uninstall.

STATE_DIR=${STATE_DIR:-$HOME/.local/state/omarchy/io.github.kichcloud.omarchy-accent}
CURRENT_DIR=$HOME/.local/state/omarchy/current
THEMES_DIR=$HOME/.config/omarchy/themes

ensure_state() { mkdir -p "$STATE_DIR"; }

state_get() { cat "$STATE_DIR/$1" 2>/dev/null || true; }

# Уведомление об отсутствующей зависимости показываем один раз на установку.
check_dep() {
  local cmd=$1 marker
  command -v "$cmd" >/dev/null && return 0
  ensure_state
  marker=$STATE_DIR/missing-$cmd
  [[ -e $marker ]] && return 1
  touch "$marker" 2>/dev/null || true
  if command -v omarchy-notification-send >/dev/null; then
    omarchy-notification-send -u critical "Omarchy Accent: missing dependency" \
      "Install '$cmd' to enable Omarchy Accent" >/dev/null 2>&1 || true
  fi
  return 1
}

require_deps() {
  local missing=0 dep
  for dep in "$@"; do check_dep "$dep" || missing=1; done
  return "$missing"
}

log_error() {
  ensure_state
  printf '%s %s\n' "$(date -Is)" "$*" >>"$STATE_DIR/last-error"
}

clear_error() { rm -f "$STATE_DIR/last-error"; }
