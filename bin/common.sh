#!/usr/bin/env bash
# Общие примитивы плагина. Подключается через source, не запускается напрямую.
# Публичный API: bin/install, bin/wallpaper-colors, bin/uninstall.

PLUGIN_STATE_NAME=io.github.kichcloud.omarchy-accent
PLUGIN_ID_MARKER=plugin-id

canonical_path() {
  if command -v realpath >/dev/null 2>&1; then
    realpath -m -- "$1"
  else
    printf '%s\n' "$1"
  fi
}

# Корень состояния Omarchy строим лексически из канонического HOME. Общий
# STATE_DIR игнорируется намеренно: он не принадлежит плагину и может быть
# унаследован от другой программы, в том числе указывать на $HOME.
HOME_ROOT=$(canonical_path "$HOME") || exit 1
EXPECTED_STATE_DIR=$HOME_ROOT/.local/state/omarchy/$PLUGIN_STATE_NAME
STATE_DIR=${OMARCHY_ACCENT_STATE_DIR:-$EXPECTED_STATE_DIR}

# Допускаем только лексический дочерний каталог под корнем Omarchy. Симлинки
# в критических компонентах запрещены: realpath по симлинку превратил бы
# ожидаемый путь в чужой каталог, и uninstall мог бы удалить не своё.
resolve_state_dir() {
  local candidate path component
  candidate=${OMARCHY_ACCENT_STATE_DIR:-$EXPECTED_STATE_DIR}
  # Канонический переданный путь должен совпадать именно с лексическим
  # ожидаемым. Если сам ожидаемый путь — симлинк, каноническое значение
  # уведёт в цель симлинка и совпадения не будет.
  [[ $(canonical_path "$candidate") == "$EXPECTED_STATE_DIR" ]] || return 1

  path=$HOME_ROOT
  for component in .local state omarchy "$PLUGIN_STATE_NAME"; do
    path=$path/$component
    if [[ -L $path ]]; then
      return 1
    fi
  done

  # Для операций используем лексический путь, а не результат realpath.
  STATE_DIR=$EXPECTED_STATE_DIR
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
