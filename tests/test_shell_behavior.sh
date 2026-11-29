#!/usr/bin/env bash
# Изолированные тесты публичного CLI. Пишут только во временный HOME.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
setup_home

# Следы версии 4.x: живой XSETTINGS-демон, собранная тема курсора и подмена
# icons/default. install должен убрать их, не трогая сохранённую чужую тему.
mkdir -p "$TMP/legacy" "$HOME_DIR/.local/share/icons/Omarchy-Accent-deadbeef"
cat >"$TMP/legacy/xsettings-cursor" <<SH
#!/bin/sh
trap 'echo stopped >"$TMP/legacy/stopped"; exit 0' TERM
while :; do sleep 0.05; done
SH
chmod +x "$TMP/legacy/xsettings-cursor"
"$TMP/legacy/xsettings-cursor" &
printf '%s\n' "$!" >"$STATE/xsettings.pid"
ln -s Omarchy-Accent-deadbeef "$HOME_DIR/.local/share/icons/default"
printf 'Bibata-Accent\n' >"$STATE/default.previous"

# Следы 2.x: маркер владения первой строкой colors.toml.
mkdir -p "$THEMES/legacy-v2"
printf '%s\naccent = "#000000"\n' \
  '# Written by the Wallpaper Colors plugin. Choose Theme default in its bar popup to remove it.' \
  >"$THEMES/legacy-v2/colors.toml"

"$BIN/install" >/dev/null 2>&1 || { echo "install failed"; exit 1; }

for _ in $(seq 1 40); do [[ -f $TMP/legacy/stopped ]] && break; sleep 0.05; done
check 'старый XSETTINGS-демон остановлен' test -f "$TMP/legacy/stopped"
check 'pid-файл старого демона удалён' test ! -e "$STATE/xsettings.pid"
check 'собранная тема курсора удалена' test ! -e "$HOME_DIR/.local/share/icons/Omarchy-Accent-deadbeef"
check 'icons/default возвращён прежней теме' eq "$(readlink "$HOME_DIR/.local/share/icons/default")" Bibata-Accent
check 'маркер 2.x удалён' eq "$(head -n 1 "$THEMES/legacy-v2/colors.toml")" 'accent = "#000000"'
check 'schema-version записан' eq "$(file "$STATE/schema-version")" 2

# --- парсеры hex не зависят от регистра ---
check 'mode.jq: верхний регистр' eq "$(printf '#FFFFFF\n' | jq -rRs -f "$BIN/mode.jq")" light
check 'mode.jq: нижний регистр' eq "$(printf '#000000\n' | jq -rRs -f "$BIN/mode.jq")" dark
palette_json() {
  jq -nc --arg c "$1" '{
    colors: {source_color: {dark: {color: $c}}, primary: {dark: {color: $c}}},
    palettes: {primary: {"40": {color: $c}, "90": {color: $c}}}
  }'
}
check 'colors.jq: регистр не важен' eq \
  "$(palette_json '#AABBCC' | jq -r --arg mode dark -f "$BIN/colors.jq")" \
  "$(palette_json '#aabbcc' | jq -r --arg mode dark -f "$BIN/colors.jq")"

sources=$($BIN/wallpaper-colors sources)
check 'sources: валидный JSON с двумя цветами' jq -e '(.colors | length) == 2 and .theme == "wallpaper-glass"' <<<"$sources" >/dev/null
check 'sources кэшируется' test -f "$STATE/sources.json"
check 'версия установки записана' eq "$(file "$STATE/install-version")" "$(jq -r .version "$ROOT/manifest.json")"

# --- палитра ---
$BIN/wallpaper-colors pick 1 >/dev/null
check 'pick → picks.json' jq -e --arg i "$CUR/bg.jpg" '.[$i] == 1' "$STATE/picks.json" >/dev/null
check 'pick снимает off' test ! -s "$STATE/off"
check 'colors.toml создан' test -f "$THEMES/wallpaper-glass/colors.toml"
check 'managed.json знает тему' jq -e '."wallpaper-glass" != null' "$STATE/managed.json" >/dev/null
check 'бэкап создан' test -n "$(find "$STATE/backups" -type f -print -quit)"

# --- ручная правка не должна теряться без бэкапа ---
printf '# user edit\n' >>"$THEMES/wallpaper-glass/colors.toml"
before=$(find "$STATE/backups" -type f | wc -l)
$BIN/wallpaper-colors pick 0 >/dev/null
after=$(find "$STATE/backups" -type f | wc -l)
check 'ручная правка создаёт новый бэкап' test "$after" -eq "$((before + 1))"
check 'ручная правка сохранена в бэкапе' grep -Rqs '# user edit' "$STATE/backups"

$BIN/wallpaper-colors mode dark >/dev/null
check 'mode → state' eq "$(file "$STATE/mode")" dark
$BIN/wallpaper-colors mode auto >/dev/null
check 'mode auto удаляет файл' test ! -f "$STATE/mode"

# reset перезаписывает colors.toml, поэтому ручная правка тоже должна попасть
# в бэкапы, как и при обычной перегенерации палитры.
printf '# reset edit\n' >>"$THEMES/wallpaper-glass/colors.toml"
before_reset=$(find "$STATE/backups" -type f | wc -l)
$BIN/wallpaper-colors reset >/dev/null
after_reset=$(find "$STATE/backups" -type f | wc -l)
check 'reset сохраняет ручную правку в бэкап' test "$after_reset" -eq "$((before_reset + 1))"
check 'reset-бэкап содержит правку' grep -Rqs '# reset edit' "$STATE/backups"

check 'reset → off содержит тему' grep -qxF wallpaper-glass "$STATE/off"
check 'reset вернул исходный colors.toml' grep -q 'original theme palette' "$THEMES/wallpaper-glass/colors.toml"
check 'reset убрал тему из managed' jq -e '."wallpaper-glass" == null' "$STATE/managed.json" >/dev/null
check 'reset удалил кэш' test ! -f "$STATE/sources.json"

# reset удаляет кэш источников: следующий выбор цвета должен его пересобрать,
# а не падать с «no color with index ... (available 0)».
$BIN/wallpaper-colors pick 0 >/dev/null
check 'pick после reset пересобрал кэш' test -f "$STATE/sources.json"
check 'pick после reset снова ведёт тему' jq -e '."wallpaper-glass" != null' "$STATE/managed.json" >/dev/null

# --- применение темы повторяется после сбоя ---
check 'current/theme отражает оверлей' cmp -s "$CUR/theme/colors.toml" "$THEMES/wallpaper-glass/colors.toml"
write_omarchy_failing_stub
set +e
$BIN/wallpaper-colors pick 1 >/dev/null 2>"$TMP/reapply.err"
rc=$?
set -e
check 'сбой omarchy theme set виден по коду возврата' test "$rc" -ne 0
check 'сбой omarchy theme set пишется в stderr' test -s "$TMP/reapply.err"
check 'сбой omarchy theme set пишется в last-error' test -s "$STATE/last-error"
check 'current/theme отстаёт после сбоя' bash -c '! cmp -s "$1" "$2"' _ "$CUR/theme/colors.toml" "$THEMES/wallpaper-glass/colors.toml"
write_omarchy_stub
$BIN/wallpaper-colors sync >/dev/null
check 'sync повторяет применение после сбоя' cmp -s "$CUR/theme/colors.toml" "$THEMES/wallpaper-glass/colors.toml"
check 'успешный sync очищает last-error' test ! -e "$STATE/last-error"

# --- reset не должен терять файл, если бэкап исчез ---
cp "$STATE/managed.json" "$TMP/managed.ok.json"
jq '."wallpaper-glass".backup = "/nonexistent/original.toml"' \
  "$STATE/managed.json" >"$TMP/managed.missing.json"
mv "$TMP/managed.missing.json" "$STATE/managed.json"
before_hash=$(sha256sum "$THEMES/wallpaper-glass/colors.toml" | cut -d' ' -f1)
set +e
$BIN/wallpaper-colors reset >/dev/null 2>"$TMP/reset.err"
rc=$?
set -e
check 'reset падает при потере бэкапа' test "$rc" -ne 0
check 'reset сохраняет colors.toml' \
  eq "$(sha256sum "$THEMES/wallpaper-glass/colors.toml" | cut -d' ' -f1)" "$before_hash"
check 'reset не помечает тему off' bash -c '! grep -qxF wallpaper-glass "$1"' _ "$STATE/off"
check 'reset сохраняет managed' \
  eq "$(jq -r '."wallpaper-glass" != null' "$STATE/managed.json")" true
mv "$TMP/managed.ok.json" "$STATE/managed.json"

# --- тема из git-репозитория не перекрашивается ---
mkdir -p "$THEMES/git-theme/.git"
printf 'git theme\n' >"$THEMES/git-theme/colors.toml"
printf 'git-theme\n' >"$CUR/theme.name"
sources=$($BIN/wallpaper-colors sources)
check 'git-тема помечена locked' eq "$(jq -r '.locked' <<<"$sources")" true
check 'git-тема не перекрашена' eq "$(file "$THEMES/git-theme/colors.toml")" 'git theme'
printf 'wallpaper-glass\n' >"$CUR/theme.name"

# --- параллельные sync сериализуются state-lock ---
export MATUGEN_DELAY=0.15
set +e
$BIN/wallpaper-colors sync >/dev/null 2>&1 & p1=$!
$BIN/wallpaper-colors sync >/dev/null 2>&1 & p2=$!
wait "$p1"; r1=$?
wait "$p2"; r2=$?
set -e
unset MATUGEN_DELAY
check 'параллельные sync завершаются успешно' test "$((r1 || r2))" -eq 0
check 'параллельные sync: managed.json валиден' eq "$(jq -r 'type' "$STATE/managed.json")" object
check 'параллельные sync: picks.json валиден' eq "$(jq -r 'type' "$STATE/picks.json")" object
check 'параллельные sync: нет временных каталогов' \
  test -z "$(find "$STATE" -maxdepth 1 -name '.work.*' -print -quit)"

# --- удалённые модули не должны вернуться ---
check 'нет cursor-модуля' test ! -e "$ROOT/cursor"
check 'нет cursor-recolor' test ! -e "$ROOT/bin/cursor-recolor"
check 'нет xsettings-демона' test ! -e "$ROOT/bin/xsettings-cursor"
check 'нет Discord/Glass-ассетов' test ! -e "$ROOT/assets"
check 'нет glass-style' test ! -e "$ROOT/bin/glass-style"
check 'нет xsettings pid' test ! -e "$STATE/xsettings.pid"
check 'нет cursor-темы' test ! -e "$HOME_DIR/.local/share/icons/Omarchy-Accent"

# --- штатное удаление: Omarchy не вызывает хуки, чистит сам сервис ---
check 'Service.qml вызывает очистку при выгрузке' grep -q -- '--on-unload' "$ROOT/Service.qml"
check 'uninstall поддерживает --on-unload' grep -q -- '--on-unload' "$BIN/uninstall"

# --- интеграции с shell и Hyprland не трогаются ---
check 'shell.toml не тронут' eq "$(file "$HOME_DIR/.config/omarchy/shell.toml")" '[bar]
font-size = 12'
check 'shell.json не тронут' jq -e '.bar.layout.right | length == 1' "$HOME_DIR/.config/omarchy/shell.json" >/dev/null
check 'hyprland.lua не изменён' eq "$(file "$HOME_DIR/.config/hypr/hyprland.lua")" 'require("default.hypr.omarchy")'
check 'нет theme-set хука' test ! -e "$HOME_DIR/.config/omarchy/hooks/theme-set.d/wallpaper-colors"

# --- сбой предпросмотра цветов не должен терять ошибку ---
rm -f "$STATE/sources.json"
export MATUGEN_FAIL_COLOR=1
set +e
$BIN/wallpaper-colors sources >/dev/null 2>"$TMP/preview.err"
rc=$?
set -e
unset MATUGEN_FAIL_COLOR
check 'сбой preview возвращает ошибку' test "$rc" -ne 0
check 'сбой preview пишется в stderr' test -s "$TMP/preview.err"
check 'сбой preview не оставляет кэш' test ! -f "$STATE/sources.json"

# --- ошибки matugen не должны теряться ---
write_matugen_failing_stub
rm -f "$STATE/sources.json"
set +e
$BIN/wallpaper-colors sync >/dev/null 2>"$TMP/palette.err"
rc=$?
set -e
check 'сбой палитры возвращает ошибку' test "$rc" -ne 0
check 'сбой палитры пишется в stderr' test -s "$TMP/palette.err"
check 'сбой палитры пишется в last-error' test -s "$STATE/last-error"
check 'временные файлы не остались' test -z "$(find "$STATE" -maxdepth 1 -name '.work.*' -print -quit)"

report
