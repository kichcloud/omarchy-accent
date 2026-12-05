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

# --- больше нет устаревшей логин-надстройки (Omarchy 4.6) ---
check 'нет генератора ассетов логина' test ! -e "$BIN/login-assets"
check 'нет теста ассетов логина' test ! -e "$ROOT/tests/test_login_assets.sh"
check 'нет вызова omarchy-plymouth-set-by-theme' \
  bash -c '! grep -qs "omarchy-plymouth-set-by-theme" "$1/bin/wallpaper-colors" \
     "$1/bin/uninstall" "$1/BarWidget.qml" "$1/Service.qml"' _ "$ROOT"
check 'sources не отдаёт login_pending' \
  bash -c '! grep -qs "login_pending" "$1/bin/wallpaper-colors"' _ "$ROOT"
check 'managed.json не хранит asset_palette' \
  bash -c '! grep -qs "asset_palette" "$1/bin/wallpaper-colors"' _ "$ROOT"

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

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
