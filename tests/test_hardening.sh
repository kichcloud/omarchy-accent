#!/usr/bin/env bash
# Регрессионные тесты исправлений, найденных при ревью: потеря state,
# невалидируемые данные и слишком грубый ключ кэша.
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
setup_home
ORIGINAL_SHELL_JSON=$(file "$HOME_DIR/.config/omarchy/shell.json")

# --- отказ theme set при uninstall не должен удалять state и бэкапы ---
"$BIN/install" >/dev/null 2>&1 || { echo "install failed"; exit 1; }
backups_before=$(find "$STATE/backups" -type f 2>/dev/null | wc -l)
write_omarchy_failing_stub
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
rm -rf "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
set +e
"$STATE/uninstall.sh" --on-unload >/dev/null 2>&1
rc=$?
set -e
check 'unload при отказе theme set возвращает ошибку' test "$rc" -ne 0
check 'unload при отказе theme set сохраняет state' test -d "$STATE"
check 'unload при отказе theme set сохраняет бэкапы' \
  eq "$(find "$STATE/backups" -type f 2>/dev/null | wc -l)" "$backups_before"
check 'unload при отказе theme set пишет last-error' \
  grep -q 're-apply' "$STATE/last-error"
write_omarchy_stub
rm -rf "$STATE"
mkdir -p "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"

# --- повреждённый managed.json не должен тихо уничтожить state ---
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall failed"; exit 1; }
printf '{"theme":"oops"}\n' >"$STATE/managed.json"
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
rm -rf "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
set +e
"$STATE/uninstall.sh" --on-unload >/dev/null 2>&1
rc=$?
set -e
check 'unload при битом managed.json возвращает ошибку' test "$rc" -ne 0
check 'unload при битом managed.json сохраняет state' test -d "$STATE"
check 'unload при битом managed.json пишет last-error' \
  grep -q 'managed.json' "$STATE/last-error"
rm -rf "$STATE"
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
mkdir -p "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"

# --- битый picks.json должен давать диагностику, а не unbound variable ---
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for picks failed"; exit 1; }
printf '{"%s":"abc"}\n' "$CUR/bg.jpg" >"$STATE/picks.json"
rm -f "$STATE/sources.json"   # холодный кэш: publish_cache вызовет active_index
set +e
"$BIN/wallpaper-colors" sources >/dev/null 2>"$TMP/picks.err"
rc=$?
set -e
check 'sources при битом picks.json падает' test "$rc" -ne 0
check 'sources при битом picks.json пишет last-error' \
  grep -q 'corrupt picks.json' "$STATE/last-error"
check 'sources при битом picks.json не роняет bash' \
  bash -c '! grep -q "unbound variable" "$1"' _ "$TMP/picks.err"
rm -f "$STATE/picks.json"

# --- ведущий '-' в имени темы опасен для внешних команд ---
check 'имя темы с ведущим минусом отвергается' \
  bash -c 'source "$1/bin/common.sh"; ! valid_theme_name "-n"' _ "$ROOT"

# --- перезапись обоев в ту же секунду инвалидирует кэш ---
: >"$MATUGEN_LOG"
"$BIN/wallpaper-colors" sources >/dev/null 2>&1
before=$(wc -l <"$MATUGEN_LOG")
printf '#fake2\n' >"$CUR/bg.jpg"   # тот же размер, тот же inode
"$BIN/wallpaper-colors" sources >/dev/null 2>&1
after=$(wc -l <"$MATUGEN_LOG")
check 'перезапись обоев той же секунды инвалидирует кэш' \
  bash -c 'test "$1" -gt "$2"' _ "$after" "$before"

# --- log_error дедуплицирует не только последнюю строку ---
rm -f "$STATE/last-error"
bash -c '
  source "$1/bin/common.sh"
  log_error "первая"
  log_error "первая"
  log_error "вторая"
  log_error "первая"
' _ "$ROOT"
check 'log_error не дублирует сообщения' eq "$(wc -l <"$STATE/last-error")" 2

# --- симлинк в OMARCHY_PATH отвергается ---
ln -s "$TMP/share" "$TMP/share-link"
root=$(OMARCHY_PATH="$TMP/share-link/omarchy" \
  bash -c 'source "$1/bin/common.sh"; omarchy_root' _ "$ROOT")
check 'OMARCHY_PATH с симлинком заменяется стоковым' eq "$root" /usr/share/omarchy

# --- подменённая копия uninstall.sh в state не выполняется ---
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for integrity failed"; exit 1; }
printf '\n# tampered\n' >>"$STATE/uninstall.sh"
set +e
bash "$STATE/uninstall.sh" >/dev/null 2>&1
rc=$?
set -e
check 'подменённая копия uninstall.sh отвергается' test "$rc" -ne 0
check 'причина подмены записана в last-error' \
  grep -q 'state copy is modified' "$STATE/last-error"

# --- uninstall самодостаточен: общие примитивы не должны расходиться ---
# uninstall не source-ит common.sh, поэтому функции скопированы. Держим их
# побайтово одинаковыми, иначе правка безопасности в одном месте затеряется.
check 'общие примитивы common.sh и uninstall не разошлись' \
  bash -c '
    extract() { sed -n "/^$2() {/,/^}/p" "$1"; }
    for fn in canonical_path safe_root valid_theme_name ensure_state_file state_append; do
      diff <(extract "$1" "$fn") <(extract "$2" "$fn") >/dev/null || exit 1
    done
    for fn in clamp_timeout plugin_palette_backup; do
      diff <(extract "$3" "$fn") <(extract "$2" "$fn") >/dev/null || exit 1
    done
  ' _ "$ROOT/bin/common.sh" "$BIN/uninstall" "$BIN/wallpaper-colors"

# --- симлинк каталога темы не должен вывести запись за пределы оверлея ---
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for theme-dir test failed"; exit 1; }
VICTIM=$TMP/overlay-victim
mkdir -p "$VICTIM"
ln -s "$VICTIM" "$THEMES/evil-overlay"
printf 'evil-overlay\n' >"$CUR/theme.name"
set +e
"$BIN/wallpaper-colors" sync >/dev/null 2>&1
rc=$?
set -e
check 'sync отвергает симлинк каталога темы' test "$rc" -ne 0
check 'sync не пишет colors.toml по симлинку' test ! -e "$VICTIM/colors.toml"
printf 'wallpaper-glass\n' >"$CUR/theme.name"

# --- git-тема тоже оставляет applied-theme, иначе возврат теряется ---
mkdir -p "$THEMES/git-theme/.git"
printf 'git theme\n' >"$THEMES/git-theme/colors.toml"
printf 'git-theme\n' >"$CUR/theme.name"
"$BIN/wallpaper-colors" sync >/dev/null 2>&1
check 'git-тема обновляет applied-theme' eq "$(file "$STATE/applied-theme")" git-theme
printf 'wallpaper-glass\n' >"$CUR/theme.name"

# --- mode пишется через state_write и отвергает симлинк ---
printf 'mode-victim\n' >"$TMP/mode-victim"
rm -f "$STATE/mode"; ln -s "$TMP/mode-victim" "$STATE/mode"
set +e
"$BIN/wallpaper-colors" mode dark >/dev/null 2>&1
rc=$?
set -e
check 'mode отвергает симлинк' test "$rc" -ne 0
check 'цель симлинка mode не урезана' grep -q 'mode-victim' "$TMP/mode-victim"
rm -f "$STATE/mode"

# --- миграция 004 убирает legacy-ассеты логина ---
printf '3\n' >"$STATE/schema-version"
printf 'legacy\n' >"$THEMES/wallpaper-glass/unlock.png"
printf 'legacy\n' >"$THEMES/wallpaper-glass/preview-unlock.png"
"$BIN/install" >/dev/null 2>&1
check 'миграция 004 удалила unlock.png' test ! -e "$THEMES/wallpaper-glass/unlock.png"
check 'миграция 004 удалила preview-unlock.png' test ! -e "$THEMES/wallpaper-glass/preview-unlock.png"
check 'schema-version обновлён до 4' eq "$(file "$STATE/schema-version")" 4

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
