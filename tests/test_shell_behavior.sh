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
check 'schema-version записан' eq "$(file "$STATE/schema-version")" 3

# --- парсеры hex не зависят от регистра ---
check 'mode.jq: верхний регистр' eq "$(printf '#FFFFFF\n' | jq -rRs -f "$BIN/mode.jq")" light
check 'mode.jq: нижний регистр' eq "$(printf '#000000\n' | jq -rRs -f "$BIN/mode.jq")" dark
palette_json() {
  jq -nc --arg c "$1" '{
    colors: {source_color: {dark: {color: $c}}, primary: {dark: {color: $c}}},
    palettes: {primary: {"40": {color: $c}, "90": {color: $c}}}
  }'
}
# Первая строка — сырой preview, он сохраняет регистр; сравниваем палитру.
palette_only() { jq -r --arg mode dark -f "$BIN/colors.jq" | tail -n +2; }
check 'colors.jq: регистр не важен' eq \
  "$(palette_json '#AABBCC' | palette_only)" \
  "$(palette_json '#aabbcc' | palette_only)"

sources=$($BIN/wallpaper-colors sources)
check 'sources: валидный JSON с двумя цветами' jq -e '(.colors | length) == 2 and .theme == "wallpaper-glass"' <<<"$sources" >/dev/null
# Образец обязан показывать тот accent, что реально попадёт в colors.toml,
# а не сырой primary до выравнивания контраста.
check 'sources: preview = финальному accent' \
  jq -e --argjson c '["#3a74ad","#586f85"]' '.colors == $c' <<<"$sources" >/dev/null
check 'sources кэшируется' test -f "$STATE/sources.json"
check 'версия установки записана' eq "$(file "$STATE/install-version")" "$(jq -r .version "$ROOT/manifest.json")"
check 'applied-theme записан до reapply' eq "$(file "$STATE/applied-theme")" wallpaper-glass

# --- CLI не трогает диск без необходимости ---
check 'sources не создаёт off' test ! -e "$STATE/off"
cache_ino=$(stat -c %i "$STATE/sources.json")
$BIN/wallpaper-colors sources >/dev/null
check 'sources не переписывает неизменённый кэш' \
  eq "$(stat -c %i "$STATE/sources.json")" "$cache_ino"

# --- кэш палитр: повторный выбор не пересчитывает matugen ---
: >"$TMP/matugen.log"
$BIN/wallpaper-colors pick 0 >/dev/null
check 'pick из кэша не вызывает matugen' test ! -s "$TMP/matugen.log"

# --- повторный pick не переприменяет тему и не переписывает выбор ---
$BIN/wallpaper-colors pick 1 >/dev/null
: >"$LOG"
pick_ino=$(stat -c %i "$STATE/picks.json")
$BIN/wallpaper-colors pick 1 >/dev/null
check 'повторный pick не переприменяет тему' \
  eq "$(grep -c '^omarchy theme set' "$LOG" || true)" 0
check 'повторный pick не переписывает picks.json' \
  eq "$(stat -c %i "$STATE/picks.json")" "$pick_ino"

# --- смена режима пересобирает палитру из кэша источников, без декодирования ---
: >"$TMP/matugen.log"
$BIN/wallpaper-colors mode light >/dev/null
check 'смена режима не декодирует обои' \
  bash -c '! grep -q -- "--show-source-colors" "$1"' _ "$TMP/matugen.log"
check 'смена режима пересобирает палитру' grep -q '^color hex' "$TMP/matugen.log"
$BIN/wallpaper-colors mode auto >/dev/null

# --- замена файла по тому же пути инвалидирует кэш ---
printf 'changed\n' >>"$CUR/bg.jpg"
: >"$TMP/matugen.log"
$BIN/wallpaper-colors sources >/dev/null
check 'замена файла обоев пересобирает кэш' \
  grep -q -- '--show-source-colors' "$TMP/matugen.log"

# --- замена с сохранением mtime и размера ловится по inode ---
cp "$CUR/bg.jpg" "$TMP/bg.same"
touch -r "$CUR/bg.jpg" "$TMP/bg.same"
mv -f "$TMP/bg.same" "$CUR/bg.jpg"
: >"$TMP/matugen.log"
$BIN/wallpaper-colors sources >/dev/null
check 'новая inode обоев пересобирает кэш' \
  grep -q -- '--show-source-colors' "$TMP/matugen.log"
check 'кэш хранит ident обоев' jq -e '.ident | length > 0' "$STATE/sources.json" >/dev/null

# --- палитра ---
$BIN/wallpaper-colors pick 1 >/dev/null
check 'pick → picks.json' jq -e --arg i "$CUR/bg.jpg" '.[$i] == 1' "$STATE/picks.json" >/dev/null
check 'pick снимает off' test ! -s "$STATE/off"
check 'colors.toml создан' test -f "$THEMES/wallpaper-glass/colors.toml"
check 'managed.json знает тему' jq -e '."wallpaper-glass" != null' "$STATE/managed.json" >/dev/null
check 'бэкап создан' test -n "$(find "$STATE/backups" -type f -print -quit)"

# --- битый picks.json не перезаписывается молча ---
cp "$STATE/picks.json" "$TMP/picks.ok.json"
printf 'not json\n' >>"$STATE/picks.json"
set +e
$BIN/wallpaper-colors pick 0 >/dev/null 2>"$TMP/picks.err"
rc=$?
set -e
check 'pick при битом picks.json падает' test "$rc" -ne 0
check 'pick при битом picks.json сохраняет файл' grep -q 'not json' "$STATE/picks.json"
check 'pick при битом picks.json пишет ошибку' test -s "$TMP/picks.err"
mv "$TMP/picks.ok.json" "$STATE/picks.json"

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

# --- чтение панели не должно прятать ошибку неудачного apply ---
write_omarchy_stub
$BIN/wallpaper-colors pick 0 >/dev/null
write_omarchy_failing_stub
rm -f "$STATE/last-error"
set +e
$BIN/wallpaper-colors pick 1 >/dev/null 2>"$TMP/hidden.err"
rc=$?
set -e
check 'pick при сбое apply возвращает ошибку' test "$rc" -ne 0
check 'pick при сбое apply пишет last-error' test -s "$STATE/last-error"
sources_json=$($BIN/wallpaper-colors sources)
check 'sources не стирает last-error' test -s "$STATE/last-error"
check 'sources отдаёт last_error в JSON' jq -e '(.last_error // "") | length > 0' <<<"$sources_json" >/dev/null
check 'BarWidget показывает persistent error' grep -q 'stateError' "$ROOT/BarWidget.qml"
check 'manifest id — namespaced' jq -e '.id == "io.github.kichcloud.omarchy-accent"' "$ROOT/manifest.json" >/dev/null
check 'BarWidget moduleName обновлён' grep -q 'moduleName: "io.github.kichcloud.omarchy-accent"' "$ROOT/BarWidget.qml"
check 'BarWidget ipcTarget обновлён' grep -q 'ipcTarget: "io.github.kichcloud.omarchy-accent"' "$ROOT/BarWidget.qml"
check 'state каталог переименован' \
  grep -q 'PLUGIN_STATE_NAME=io.github.kichcloud.omarchy-accent' "$ROOT/bin/common.sh"
check 'BarWidget следит за managed.json' grep -q 'stateDir + "/managed.json"' "$ROOT/BarWidget.qml"
check 'BarWidget следит за last-error' grep -q 'stateDir + "/last-error"' "$ROOT/BarWidget.qml"
check 'BarWidget не следит за Plymouth' \
  bash -c '! grep -q "plymouthLogo" "$1"' _ "$ROOT/BarWidget.qml"
# `Style` и `Util` приходят из неалиасированного импорта qs.Commons: удаление
# этого импорта вместе с Util ломает всю разметку панели (Style is not defined).
check 'BarWidget сохраняет импорт qs.Commons' \
  grep -qx 'import qs.Commons' "$ROOT/BarWidget.qml"
check 'BarWidget обновляет статус без переоткрытия' grep -q 'onFileChanged: root.watchStatus()' "$ROOT/BarWidget.qml"
write_omarchy_stub
$BIN/wallpaper-colors sync >/dev/null
check 'успешный sync после сбоя очищает last-error' test ! -e "$STATE/last-error"

# reset не должен фиксировать off/managed, если не удалось применить тему:
# иначе следующий sync выйдет сразу на is_off и оставит старую палитру.
$BIN/wallpaper-colors pick 1 >/dev/null
write_omarchy_failing_stub
set +e
$BIN/wallpaper-colors reset >/dev/null 2>"$TMP/reset-reapply.err"
rc=$?
set -e
check 'reset при сбое apply возвращает ошибку' test "$rc" -ne 0
check 'reset при сбое apply не помечает тему off' \
  bash -c '! grep -qxF wallpaper-glass "$1"' _ "$STATE/off"
check 'reset при сбое apply сохраняет managed' \
  jq -e '."wallpaper-glass" != null' "$STATE/managed.json" >/dev/null
write_omarchy_stub
$BIN/wallpaper-colors sync >/dev/null
check 'reset повторяет применение после сбоя' \
  cmp -s "$CUR/theme/colors.toml" "$THEMES/wallpaper-glass/colors.toml"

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

mkdir -p "$TMP/git-repo/.git"
printf 'git theme via symlink\n' >"$TMP/git-repo/colors.toml"
ln -s "$TMP/git-repo" "$THEMES/symlink-git"
printf 'symlink-git\n' >"$CUR/theme.name"
sources=$($BIN/wallpaper-colors sources)
check 'git-тема через симлинк помечена locked' eq "$(jq -r '.locked' <<<"$sources")" true
check 'git-тема через симлинк не перекрашена' \
  eq "$(file "$TMP/git-repo/colors.toml")" 'git theme via symlink'
printf 'wallpaper-glass\n' >"$CUR/theme.name"

# --- unsafe имя темы из theme.name отклоняется ---
printf '../evil\n' >"$CUR/theme.name"
set +e
$BIN/wallpaper-colors sources >/dev/null 2>"$TMP/theme.err"
rc=$?
set -e
check 'theme.name с путём отклоняется' test "$rc" -ne 0
check 'theme.name с путём не пишет за каталог тем' \
  test ! -e "$HOME_DIR/.config/omarchy/evil/colors.toml"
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
check 'Service.qml не читает обои в память' grep -q 'preload: false' "$ROOT/Service.qml"
check 'Service.qml вызывает очистку при выгрузке' grep -q -- '--on-unload' "$ROOT/Service.qml"
check 'Service.qml повторяет sync после сбоя' grep -q 'scheduleRetry' "$ROOT/Service.qml"
check 'Service.qml ограничивает число повторов' grep -q 'retries >= 3' "$ROOT/Service.qml"
check 'Service.qml не зацикливается на своём reapply' \
  grep -q 'actual === root.appliedTheme()' "$ROOT/Service.qml"
check 'Service.qml ловит подмену симлинка обоев' grep -q 'bgStampProc' "$ROOT/Service.qml"
check 'BarWidget.qml следит за sources.json' \
  grep -q 'stateDir + "/sources.json"' "$ROOT/BarWidget.qml"
check 'uninstall поддерживает --on-unload' grep -q -- '--on-unload' "$BIN/uninstall"

# --- интеграции с shell и Hyprland не трогаются ---
check 'shell.toml не тронут' eq "$(file "$HOME_DIR/.config/omarchy/shell.toml")" '[bar]
font-size = 12'
check 'shell.json не тронут' jq -e '.bar.layout.right | length == 1' "$HOME_DIR/.config/omarchy/shell.json" >/dev/null
check 'hyprland.lua не изменён' eq "$(file "$HOME_DIR/.config/hypr/hyprland.lua")" 'require("default.hypr.omarchy")'
check 'нет theme-set хука' test ! -e "$HOME_DIR/.config/omarchy/hooks/theme-set.d/wallpaper-colors"

# --- старый matugen без подкоманды `color`: палитра через декодирование обоев ---
rm -f "$STATE/sources.json"
: >"$TMP/matugen.log"
export MATUGEN_FAIL_COLOR=1
$BIN/wallpaper-colors sources >/dev/null
unset MATUGEN_FAIL_COLOR
check 'фолбэк переключается на matugen image' \
  grep -q -- '--source-color-index' "$TMP/matugen.log"
check 'фолбэк собирает кэш' test -f "$STATE/sources.json"

# --- ошибки matugen не должны теряться ---
write_matugen_failing_stub
rm -f "$STATE/sources.json"
set +e
$BIN/wallpaper-colors sync >/dev/null 2>"$TMP/palette.err"
rc=$?
set -e
check 'сбой палитры возвращает ошибку' test "$rc" -ne 0
check 'сбой палитры не оставляет кэш' test ! -f "$STATE/sources.json"
check 'сбой палитры пишется в stderr' test -s "$TMP/palette.err"
check 'сбой палитры пишется в last-error' test -s "$STATE/last-error"
check 'временные файлы не остались' test -z "$(find "$STATE" -maxdepth 1 -name '.work.*' -print -quit)"

# --- "Тема по умолчанию": стоковая тема вместо зелёного генерата из бэкапа ---
STOCK=$TMP/share/omarchy/themes/wallpaper-glass
mkdir -p "$STOCK"
printf 'stock palette\naccent = "#7fbbb3"\n' >"$STOCK/colors.toml"
printf 'mode = "dark"\naccent = "#b2c5ff"\nbackground = "#151e33"\n' \
  >"$THEMES/wallpaper-glass/colors.toml"
dirty=$(mktemp "$STATE/backups/wallpaper-glass.dirty.XXXXXX.toml")
printf 'mode = "dark"\naccent = "#00FF00"\nbackground = "#151e33"\n' >"$dirty"
jq -n --arg b "$dirty" \
  '{"wallpaper-glass": {backup:$b, hash:"", image:""}}' \
  >"$STATE/managed.json"
: >"$LOG"
OMARCHY_PATH="$TMP/share/omarchy" $BIN/wallpaper-colors reset >/dev/null 2>&1
check 'reset вернул стоковую палитру' grep -q 'stock palette' "$THEMES/wallpaper-glass/colors.toml"
check 'reset убрал зелёный акцент' eq "$(grep -c '#00FF00' "$THEMES/wallpaper-glass/colors.toml" || true)" 0
check 'reset применил тему стоковой командой' grep -q 'omarchy theme set wallpaper-glass' "$LOG"
check 'reset не запускает пересборку логина' \
  bash -c '! grep -q "floating-terminal" "$1"' _ "$LOG"

# --- безопасность: защита от симлинков в state и от унаследованных переменных ---
rm -f "$STATE/off" "$STATE/last-error"
printf '{}\n' >"$STATE/managed.json"
printf '{}\n' >"$STATE/picks.json"
printf 'wallpaper-glass\n' >"$CUR/theme.name"

check 'QML не читает env-override state' \
  bash -c '! grep -Fq "Quickshell.env(\"OMARCHY_ACCENT_STATE_DIR\")" "$1" "$2"' \
  _ "$ROOT/Service.qml" "$ROOT/BarWidget.qml"
check 'QML строит state из HOME' \
  bash -c 'grep -Fq "Quickshell.env(\"HOME\") + \"/.local/state/omarchy/io.github.kichcloud.omarchy-accent\"" "$1" "$2"' \
  _ "$ROOT/Service.qml" "$ROOT/BarWidget.qml"
check 'таймауты неймспейсированы' grep -q 'OMARCHY_ACCENT_MATUGEN_TIMEOUT' "$BIN/wallpaper-colors"
check 'OMARCHY_PATH без .. принимается' \
  eq "$(OMARCHY_PATH=/tmp/share/omarchy bash -c 'source "$1"; omarchy_root' _ "$BIN/common.sh")" \
  /tmp/share/omarchy
check 'OMARCHY_PATH с .. отвергается' \
  eq "$(OMARCHY_PATH=/tmp/../etc bash -c 'source "$1"; omarchy_root' _ "$BIN/common.sh")" \
  /usr/share/omarchy
check 'нечисловой таймаут не ломает CLI' \
  bash -c 'OMARCHY_ACCENT_MATUGEN_TIMEOUT=abc "$1" mode >/dev/null 2>&1' _ "$BIN/wallpaper-colors"
check 'state каталог 700' eq "$(stat -c %a "$STATE")" 700
check 'state-файл 600' eq "$(stat -c %a "$STATE/plugin-id")" 600

printf 'state-lock-target\n' >"$TMP/lock-target"
rm -f "$STATE/lock"; ln -s "$TMP/lock-target" "$STATE/lock"
set +e
$BIN/wallpaper-colors sources >/dev/null 2>&1
rc=$?
set -e
check 'CLI отвергает lock-симлинк' test "$rc" -ne 0
check 'цель lock-симлинка не урезана' grep -q 'state-lock-target' "$TMP/lock-target"
rm -f "$STATE/lock"

rm -f "$STATE/picks.json"; ln -s "$TMP/absent-picks" "$STATE/picks.json"
set +e
$BIN/wallpaper-colors sources >/dev/null 2>&1
rc=$?
set -e
check 'инициализация picks отвергает симлинк' test "$rc" -ne 0
check 'цель симлинка не создана' test ! -e "$TMP/absent-picks"
rm -f "$STATE/picks.json"

printf 'error-sentinel\n' >"$TMP/error-target"
rm -f "$STATE/last-error"; ln -s "$TMP/error-target" "$STATE/last-error"
write_omarchy_failing_stub
set +e
$BIN/wallpaper-colors pick 1 >/dev/null 2>&1
rc=$?
set -e
write_omarchy_stub
check 'симлинк last-error не тирает цель' grep -q 'error-sentinel' "$TMP/error-target"
rm -f "$STATE/last-error"

printf 'bad theme\n' >"$CUR/theme.name"
set +e
$BIN/wallpaper-colors sources >/dev/null 2>&1
rc=$?
set -e
check 'имя темы с пробелом отвергается' test "$rc" -ne 0
printf 'wallpaper-glass\n' >"$CUR/theme.name"

report
