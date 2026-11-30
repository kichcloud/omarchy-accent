#!/usr/bin/env bash
# Полный жизненный цикл: install → повторный install → uninstall.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
setup_home

ORIGINAL_SHELL_JSON=$(file "$HOME_DIR/.config/omarchy/shell.json")
ORIGINAL_SHELL_TOML=$(file "$HOME_DIR/.config/omarchy/shell.toml")
ORIGINAL_HYPR=$(file "$HOME_DIR/.config/hypr/hyprland.lua")

"$BIN/install" >/dev/null 2>&1 || { echo "install failed"; exit 1; }

check 'theme-set хук не нужен' test ! -e "$HOME_DIR/.config/omarchy/hooks/theme-set.d/wallpaper-colors"
check 'uninstall скопирован в state' test -x "$STATE/uninstall.sh"
check 'colors.toml сгенерирован' grep -q '^accent' "$THEMES/wallpaper-glass/colors.toml"
check 'ошибок установки нет' test ! -e "$STATE/last-error"
check 'shell.json не тронут' eq "$(file "$HOME_DIR/.config/omarchy/shell.json")" "$ORIGINAL_SHELL_JSON"
check 'shell.toml не тронут' eq "$(file "$HOME_DIR/.config/omarchy/shell.toml")" "$ORIGINAL_SHELL_TOML"
check 'hyprland.lua не тронут' eq "$(file "$HOME_DIR/.config/hypr/hyprland.lua")" "$ORIGINAL_HYPR"
check 'нет cursor-темы' test ! -e "$HOME_DIR/.local/share/icons/Omarchy-Accent"
check 'нет xsettings-состояния' test ! -e "$STATE/xsettings.pid"
check 'нет Discord/Glass-ассетов' test ! -e "$ROOT/assets"
check 'schema-version записан' eq "$(file "$STATE/schema-version")" 2

"$BIN/install" --ensure >/dev/null 2>&1
check 'install --ensure не создаёт хук' test ! -e "$HOME_DIR/.config/omarchy/hooks/theme-set.d/wallpaper-colors"
check 'install --ensure не меняет версию' eq "$(file "$STATE/install-version")" "$(jq -r .version "$ROOT/manifest.json")"

# --- in-place обновление без bump версии обновляет state-копию uninstall ---
COPY2=$TMP/plugin-update
mkdir -p "$COPY2"
cp -a "$BIN" "$COPY2/bin"
cp "$ROOT/manifest.json" "$COPY2/"
printf '\n# newer cleanup\n' >>"$COPY2/bin/uninstall"
"$COPY2/bin/install" --ensure >/dev/null 2>&1
check 'install --ensure обновил uninstall.sh без смены версии' \
  grep -q '# newer cleanup' "$STATE/uninstall.sh"
check 'install --ensure сохранил install-version' \
  eq "$(file "$STATE/install-version")" "$(jq -r .version "$ROOT/manifest.json")"
cp "$ROOT/bin/uninstall" "$STATE/uninstall.sh"

# --- выгрузка сервиса: очистка только при выключенном плагине ---
# Omarchy не поддерживает хуки удаления: `omarchy plugin remove` выключает
# плагин (сервис уничтожается) и удаляет каталог. Очистку выполняет сам
# сервис через uninstall --on-unload.

# shell.json всё ещё содержит плагин → он включён, тему не трогаем.
"$STATE/uninstall.sh" --on-unload
check 'unload при включённом плагине сохраняет тему' grep -q '^accent' "$THEMES/wallpaper-glass/colors.toml"
check 'unload при включённом плагине сохраняет state' test -d "$STATE"

# Сессия завершается, IPC недоступен → тоже ничего не меняем.
OMARCHY_SHELL_DOWN=1 "$STATE/uninstall.sh" --on-unload
check 'unload без оболочки сохраняет state' test -d "$STATE"
check 'unload без оболочки сохраняет тему' grep -q '^accent' "$THEMES/wallpaper-glass/colors.toml"

# Плагин выключен: id убран из shell.json.
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
out=$("$STATE/uninstall.sh" --on-unload 2>&1)
check 'unload после выключения возвращает тему' grep -q 'original theme palette' "$THEMES/wallpaper-glass/colors.toml"
check 'unload после выключения удаляет state' test ! -d "$STATE"
check 'unload после выключения молчит' eq "$out" ""

printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall failed"; exit 1; }

# Потерянный бэкап не должен приводить к удалению сгенерированного файла:
# иначе uninstall молча уничтожит и оверлей, и единственную копию.
cp "$STATE/managed.json" "$TMP/managed.json"
jq '."wallpaper-glass".backup = "/nonexistent/backup.toml"' \
  "$STATE/managed.json" >"$TMP/managed.bad.json"
mv "$TMP/managed.bad.json" "$STATE/managed.json"
set +e
"$STATE/uninstall.sh" >"$TMP/uninstall.out" 2>"$TMP/uninstall.err"
rc=$?
set -e
check 'uninstall падает при потере бэкапа' test "$rc" -ne 0
check 'uninstall сохраняет state при ошибке' test -f "$STATE/managed.json"
check 'uninstall не удаляет colors.toml без бэкапа' test -f "$THEMES/wallpaper-glass/colors.toml"
mv "$TMP/managed.json" "$STATE/managed.json"

"$STATE/uninstall.sh" >/dev/null 2>&1

check 'хук не появился после uninstall' test ! -e "$HOME_DIR/.config/omarchy/hooks/theme-set.d/wallpaper-colors"
check 'colors.toml восстановлен' grep -q 'original theme palette' "$THEMES/wallpaper-glass/colors.toml"
check 'shell.json остался прежним' eq "$(file "$HOME_DIR/.config/omarchy/shell.json")" "$ORIGINAL_SHELL_JSON"
check 'shell.toml остался прежним' eq "$(file "$HOME_DIR/.config/omarchy/shell.toml")" "$ORIGINAL_SHELL_TOML"
check 'state каталог удалён' test ! -d "$STATE"
check 'hyprland.lua не изменён' eq "$(file "$HOME_DIR/.config/hypr/hyprland.lua")" "$ORIGINAL_HYPR"
check 'cursor-темы не появилось' test ! -e "$HOME_DIR/.local/share/icons/Omarchy-Accent"

# --- uninstall из state не зависит от каталога плагина ---
# ровно это происходит при `omarchy plugin remove`: каталога уже нет, а
# очистка ещё должна выполниться.
COPY=$TMP/plugin-copy
mkdir -p "$COPY"
cp -a "$BIN" "$COPY/bin"
cp -a "$ROOT/manifest.json" "$COPY/"
"$COPY/bin/install" >/dev/null 2>&1 || { echo "install from copy failed"; exit 1; }
check 'копия установила state' test -f "$STATE/uninstall.sh"
rm -rf "$COPY"
check 'state uninstall работает без каталога плагина' bash "$STATE/uninstall.sh"
check 'state uninstall после удаления плагина удалил state' test ! -d "$STATE"
check 'state uninstall вернул исходную палитру' grep -q 'original theme palette' "$THEMES/wallpaper-glass/colors.toml"

report
