#!/usr/bin/env bash
# 4.x управлял курсором: держал XSETTINGS-демон, собирал темы курсора и
# подменял icons/default. Эти модули удалены, но следы прежней версии нужно
# убрать, иначе они переживут обновление.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/bin/common.sh"

icons=$HOME/.local/share/icons
prev=
if [[ -s $STATE_DIR/default.previous ]]; then
  IFS= read -r prev <"$STATE_DIR/default.previous" || true
fi

if [[ -f $STATE_DIR/xsettings.pid ]]; then
  pid=
  IFS= read -r pid <"$STATE_DIR/xsettings.pid" || true
  if [[ $pid =~ ^[0-9]+$ ]] && [[ -r /proc/$pid/cmdline ]] &&
    tr '\0' ' ' </proc/$pid/cmdline 2>/dev/null | grep -q 'xsettings-cursor'; then
    kill "$pid" 2>/dev/null || true
  fi
  rm -f "$STATE_DIR/xsettings.pid" "$STATE_DIR/xsettings-theme"
fi

for link in "$icons"/Omarchy-Accent*; do
  [[ -e $link || -L $link ]] || continue
  rm -rf -- "$link"
done
if [[ -L $icons/default ]] && [[ $(readlink -- "$icons/default") == Omarchy-Accent* ]]; then
  if [[ -n $prev ]]; then
    ln -sfn "$prev" "$icons/default"
  else
    rm -f -- "$icons/default"
  fi
fi

# Если gsettings всё ещё помнит удалённую тему, вернуть прежнюю или default.
if [[ ${WALLPAPER_COLORS_SKIP_TOOLS:-} != 1 ]] && command -v gsettings >/dev/null 2>&1; then
  cur=$(timeout 5 gsettings get org.gnome.desktop.interface cursor-theme 2>/dev/null || true)
  cur=${cur//\'/}
  if [[ $cur == Omarchy-Accent* ]]; then
    timeout 5 gsettings set org.gnome.desktop.interface cursor-theme "${prev:-default}" \
      >/dev/null 2>&1 || true
  fi
fi

rm -f "$STATE_DIR/default.previous" "$STATE_DIR/cursor.lock" \
  "$STATE_DIR/cursor-accent-stamp"
