#!/usr/bin/env bash
# Общая обвязка изолированных тестов: временный HOME и заглушки команд.
# Ни один тест не трогает реальный ~/.config или ~/.local/state.

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN=$ROOT/bin
TMP=$(mktemp -d)

HOME_DIR=$TMP/home
STATE=$HOME_DIR/.local/state/omarchy/io.github.kichcloud.omarchy-accent
CUR=$HOME_DIR/.local/state/omarchy/current
THEMES=$HOME_DIR/.config/omarchy/themes
STUBS=$TMP/stubs
LOG=$TMP/calls.log
RUNTIME=$TMP/runtime

write_omarchy_stub() {
  cat >"$STUBS/omarchy" <<'SH'
#!/bin/sh
echo "omarchy $*" >>"$LOG"
if [ "$1" = theme ] && [ "$2" = set ]; then
  theme=$3
  src="$HOME/.config/omarchy/themes/$theme/colors.toml"
  dst="$HOME/.local/state/omarchy/current/theme/colors.toml"
  [ -f "$src" ] && cp -f "$src" "$dst"
fi
exit 0
SH
  chmod +x "$STUBS/omarchy"
}

# Отвечает как живая оболочка: плагин включён, пока его id есть в shell.json.
# OMARCHY_SHELL_DOWN=1 имитирует завершение сессии, когда IPC уже недоступен.
write_omarchy_shell_stub() {
  cat >"$STUBS/omarchy-shell" <<'SH'
#!/bin/sh
[ "${OMARCHY_SHELL_DOWN:-0}" = 1 ] && exit 1
if [ "$1" = shell ] && [ "$2" = listPlugins ]; then
  # Для bar-widget `enabled` из listPlugins — это наличие в баре, а не любое
  # упоминание id в shell.json (иначе тест plugins[] не проверяет код).
  if jq -e --arg id 'io.github.kichcloud.omarchy-accent' '
    any(.bar.layout[][]?; (if type == "string" then . else (.id // "") end) == $id)
  ' "$HOME/.config/omarchy/shell.json" >/dev/null 2>&1; then
    printf '[{"id":"io.github.kichcloud.omarchy-accent","enabled":true}]\n'
  else
    printf '[{"id":"io.github.kichcloud.omarchy-accent","enabled":false}]\n'
  fi
  exit 0
fi
exit 0
SH
  chmod +x "$STUBS/omarchy-shell"
}

write_omarchy_failing_stub() {
  cat >"$STUBS/omarchy" <<'SH'
#!/bin/sh
echo "omarchy $*" >>"$LOG"
exit 1
SH
  chmod +x "$STUBS/omarchy"
}

write_matugen_failing_stub() {
  cat >"$STUBS/matugen" <<'SH'
#!/bin/sh
for arg in "$@"; do
  if [ "$arg" = --show-source-colors ]; then
    echo "#112233"
    exit 0
  fi
done
exit 7
SH
  chmod +x "$STUBS/matugen"
}

setup_home() {
  mkdir -p "$STATE" "$CUR/theme" "$HOME_DIR/.config/omarchy" \
           "$HOME_DIR/.config/hypr" "$THEMES/wallpaper-glass" "$STUBS" \
           "$RUNTIME" "$HOME_DIR/.local/share/icons" \
           "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"

  printf 'wallpaper-glass\n' >"$CUR/theme.name"
  printf '# fake\n' >"$CUR/bg.jpg"
  ln -s "$CUR/bg.jpg" "$CUR/background"
  printf 'dark\n' >"$STATE/mode"
  printf 'accent = "#112233"\nbackground = "#000000"\n' >"$CUR/colors.toml"
  printf '# original theme palette\naccent = "#000000"\n' >"$THEMES/wallpaper-glass/colors.toml"
  printf 'require("default.hypr.omarchy")\n' >"$HOME_DIR/.config/hypr/hyprland.lua"
  printf '{"bar":{"layout":{"right":[{"id":"io.github.kichcloud.omarchy-accent"}]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
  printf '[bar]\nfont-size = 12\n' >"$HOME_DIR/.config/omarchy/shell.toml"

  write_omarchy_stub
  write_omarchy_shell_stub
  cat >"$STUBS/omarchy-notification-send" <<'SH'
#!/bin/sh
echo "omarchy-notification-send $*" >>"$LOG"
exit 0
SH
  chmod +x "$STUBS/omarchy-notification-send"

  # Миграция 002 спрашивает gsettings о теме курсора. В изолированном HOME
  # отвечаем заглушкой, чтобы тест не читал и не менял настоящие настройки.
  cat >"$STUBS/gsettings" <<'SH'
#!/bin/sh
[ "$1" = get ] && printf "'default'\n"
exit 0
SH
  chmod +x "$STUBS/gsettings"

  cat >"$STUBS/matugen" <<'PY'
#!/usr/bin/env python3
import json
import os
import sys
import time

args = sys.argv[1:]


def opt(name, default=None):
    if name in args:
        return args[args.index(name) + 1]
    return default


mode = opt("--mode", "dark")
index = int(opt("--source-color-index", "0") or 0)
delay = float(os.environ.get("MATUGEN_DELAY", "0") or 0)
if delay:
    time.sleep(delay)
if args and args[0] == "color" and os.environ.get("MATUGEN_FAIL_COLOR") == "1":
    sys.exit(7)
source = {
    0: {"dark": "#5577aa", "light": "#aabbcc"},
    1: {"dark": "#aa5577", "light": "#ccbbaa"},
}[index % 2][mode]

log = os.environ.get("MATUGEN_LOG")
if log:
    with open(log, "a") as handle:
        handle.write(" ".join(args) + "\n")

if "--show-source-colors" in args:
    print("#112233")
    print("#445566")
else:
    tones = {str(i): {"color": "#808080"} for i in range(101)}
    primary = source
    if args and args[0] == "color":
        try:
            primary = args[args.index("hex") + 1]
        except (ValueError, IndexError):
            pass
    print(json.dumps({
        "palettes": {"neutral": tones, "neutral_variant": tones, "primary": tones},
        "colors": {
            "source_color": {"dark": {"color": primary}, "light": {"color": primary}},
            "primary": {"dark": {"color": primary}, "light": {"color": primary}},
        },
    }))
PY
  chmod +x "$STUBS/matugen"

  # Наследованные переменные ломают воспроизводимость: OMARCHY_PATH уводит
  # темы в чужой каталог, STATE_DIR — состояние, таймауты меняют Budget CLI.
  unset OMARCHY_PATH OMARCHY_ACCENT_STATE_DIR \
        OMARCHY_ACCENT_MATUGEN_TIMEOUT OMARCHY_ACCENT_THEME_TIMEOUT
  export HOME="$HOME_DIR" PATH="$STUBS:$PATH" LOG \
         MATUGEN_LOG="$TMP/matugen.log" \
         XDG_CONFIG_HOME="$HOME_DIR/.config" \
         XDG_STATE_HOME="$HOME_DIR/.local/state" XDG_RUNTIME_DIR="$RUNTIME"
  [[ $HOME == "$HOME_DIR" && $XDG_CONFIG_HOME == "$HOME_DIR/.config" ]] || {
    echo "isolated HOME was not applied" >&2; exit 1
  }
  trap 'rm -rf "$TMP"' EXIT
}

pass=0
fail=0
check() {
  local name=$1; shift
  if "$@"; then printf 'OK   %s\n' "$name"; pass=$((pass + 1))
  else printf 'FAIL %s\n' "$name"; fail=$((fail + 1)); fi
}
eq() { [[ $1 == "$2" ]]; }
file() { cat "$1" 2>/dev/null || true; }
rc_of() { "$@" >/dev/null 2>&1 && echo 0 || echo $?; }
report() {
  printf '\n%d passed, %d failed\n' "$pass" "$fail"
  (( fail == 0 ))
}
