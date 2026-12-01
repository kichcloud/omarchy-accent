#!/usr/bin/env bash
# Общие примитивы плагина. Подключается через source, не запускается напрямую.
# Публичный API: bin/install, bin/wallpaper-colors, bin/uninstall.

PLUGIN_STATE_NAME=io.github.kichcloud.omarchy-accent
EXPECTED_STATE_DIR=$HOME/.local/state/omarchy/$PLUGIN_STATE_NAME
# Общий STATE_DIR игнорируется намеренно: он не принадлежит плагину и может
# быть унаследован от другой программы, в том числе указывать на $HOME.
STATE_DIR=${OMARCHY_ACCENT_STATE_DIR:-$EXPECTED_STATE_DIR}

canonical_path() {
  if command -v realpath >/dev/null 2>&1; then
    realpath -m -- "$1"
  else
    printf '%s\n' "$1"
  fi
}

# Допускаем только собственный каталог состояния. Иначе uninstall может
# рекурсивно удалить чужой путь, если переменную унаследовала оболочка.
resolve_state_dir() {
  local expected actual
  expected=$(canonical_path "$EXPECTED_STATE_DIR") || return 1
  actual=$(canonical_path "$STATE_DIR") || return 1
  [[ $actual == "$expected" ]] || return 1
  STATE_DIR=$actual
}

if ! resolve_state_dir; then
  echo "common: refusing unexpected state directory: $STATE_DIR" >&2
  exit 1
fi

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
