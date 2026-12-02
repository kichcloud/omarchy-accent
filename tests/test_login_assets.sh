#!/usr/bin/env bash
# Ассеты экрана логина: генерация, учёт в managed.json, reset/uninstall.
# Использует заглушку magick и фикстуры в изолированном HOME.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
setup_home

# Редирект внутри проверки, а не на вызове check: иначе гаснет и его printf.
json_has() { jq -e "$1" >/dev/null; }
json_file_has() { jq -e "$1" "$2" >/dev/null; }

REAL_MAGICK=$(command -v magick || true)

# --- фикстуры стоковых ассетов и заглушка magick ---
OMARCHY_ROOT=$TMP/omarchy
mkdir -p "$OMARCHY_ROOT/default/plymouth"
for asset in logo bullet entry lock; do
  printf 'stock %s\n' "$asset" >"$OMARCHY_ROOT/default/plymouth/$asset.png"
done
export OMARCHY_PATH="$OMARCHY_ROOT"

write_magick_stub() {
  cat >"$STUBS/magick" <<'SH'
#!/bin/sh
last=
for arg in "$@"; do last=$arg; done
if [ "$1" = identify ]; then
  case "$last" in
    *unlock.png) [ "$3" = '%w' ] && echo 800 || echo 188 ;;
    *entry.png)  [ "$3" = '%w' ] && echo 40 || echo 40 ;;
  esac
  exit 0
fi
printf 'stub png\n' >"$last"
exit 0
SH
  chmod +x "$STUBS/magick"
}
write_magick_stub

unset WALLPAPER_COLORS_SKIP_LOGIN_ASSETS

"$BIN/install" >/dev/null 2>&1 || { echo "install failed"; exit 1; }

T=$THEMES/wallpaper-glass
check 'unlock.png создан' test -f "$T/unlock.png"
check 'preview-unlock.png создан' test -f "$T/preview-unlock.png"
check 'managed.json знает unlock.png' \
  jq -e '."wallpaper-glass".assets["unlock.png"].hash != ""' "$STATE/managed.json" >/dev/null
check 'managed.json знает preview-unlock.png' \
  jq -e '."wallpaper-glass".assets["preview-unlock.png"].hash != ""' "$STATE/managed.json" >/dev/null
check 'изначальных бэкапов ассетов нет' \
  jq -e '[."wallpaper-glass".assets[] | .backup] | all(. == "")' "$STATE/managed.json" >/dev/null
check 'ошибок установки нет' test ! -e "$STATE/last-error"

# --- смена палитры обязана перегенерировать ассеты ---
# Иначе colors.toml новый, а unlock.png остаётся от прежнего акцента: индикатор
# «применить заново» не гаснет даже после пересборки со старым логотипом.
old_ap=$(jq -r '."wallpaper-glass".asset_palette' "$STATE/managed.json")
$BIN/wallpaper-colors pick 1 >/dev/null
new_ap=$(jq -r '."wallpaper-glass".asset_palette' "$STATE/managed.json")
check 'смена акцента обновляет asset_palette' test "$old_ap" != "$new_ap"
check 'asset_palette совпадает с текущим colors.toml' \
  eq "$new_ap" "$(sha256sum "$T/colors.toml" | cut -d' ' -f1)"
$BIN/wallpaper-colors pick 0 >/dev/null

# --- индикатор устаревших ассетов логина ---
PLY=$TMP/plymouth
mkdir -p "$PLY"
printf 'old\n' >"$PLY/logo.png"
touch -d '2000-01-01 00:00:00' "$PLY/logo.png"
export PLYMOUTH_THEME_DIR="$PLY"
sources_json=$($BIN/wallpaper-colors sources)
check 'sources помечает логин как устаревший' json_has '.login_pending == true' <<<"$sources_json"
check 'BarWidget показывает индикатор' grep -q 'loginPending' "$ROOT/BarWidget.qml"
printf 'new\n' >"$PLY/logo.png"
sources_json=$($BIN/wallpaper-colors sources)
check 'sources снимает флаг после применения' json_has '.login_pending == false' <<<"$sources_json"

# --- смена палитры при сорванной генерации тоже помечает логин ---
before_palette=$(sha256sum "$T/colors.toml" | cut -d' ' -f1)
rm -f "$OMARCHY_ROOT/default/plymouth/logo.png"
$BIN/wallpaper-colors pick 1 >/dev/null 2>"$TMP/pick-assets-fail.err" || true
after_palette=$(sha256sum "$T/colors.toml" | cut -d' ' -f1)
check 'палитра изменилась при сбое ассетов' test "$before_palette" != "$after_palette"
sources_json=$($BIN/wallpaper-colors sources)
check 'индикатор ловит смену палитры при сбое ассетов' json_has '.login_pending == true' <<<"$sources_json"
check 'managed хранит хэш палитры ассетов' \
  json_file_has '."wallpaper-glass".asset_palette | length > 0' "$STATE/managed.json"
printf 'stock logo\n' >"$OMARCHY_ROOT/default/plymouth/logo.png"
$BIN/wallpaper-colors pick 0 >/dev/null

# --- старая запись без asset_palette восстанавливается одним sync ---
jq '."wallpaper-glass".asset_palette = ""' "$STATE/managed.json" >"$TMP/m.no-palette.json"
mv "$TMP/m.no-palette.json" "$STATE/managed.json"
$BIN/wallpaper-colors sync >/dev/null
check 'sync восстанавливает хэш палитры' \
  json_file_has '."wallpaper-glass".asset_palette | length > 0' "$STATE/managed.json"
unset PLYMOUTH_THEME_DIR

# --- повторный sync не переписывает неизменённые ассеты ---
unlock_ino=$(stat -c %i "$T/unlock.png")
preview_ino=$(stat -c %i "$T/preview-unlock.png")
$BIN/wallpaper-colors sync >/dev/null
check 'sync не переписывает unlock.png' eq "$(stat -c %i "$T/unlock.png")" "$unlock_ino"
check 'sync не переписывает preview-unlock.png' eq "$(stat -c %i "$T/preview-unlock.png")" "$preview_ino"

# --- ручная правка ассета уходит в бэкап и перегенерируется ---
printf '# user logo\n' >>"$T/unlock.png"
before=$(find "$STATE/backups" -type f | wc -l)
$BIN/wallpaper-colors sync >/dev/null
after=$(find "$STATE/backups" -type f | wc -l)
check 'ручная правка ассета создаёт бэкап' test "$after" -eq "$((before + 1))"
check 'ручная правка ассета сохранена' grep -Rqs '# user logo' "$STATE/backups"
check 'managed.json запомнил бэкап ассета' \
  jq -e '."wallpaper-glass".assets["unlock.png"].backup != ""' "$STATE/managed.json" >/dev/null

# --- reset возвращает чужие файлы и убирает созданные ---
$BIN/wallpaper-colors reset >/dev/null
check 'reset вернул чужой unlock.png' grep -q '# user logo' "$T/unlock.png"
check 'reset удалил созданный preview-unlock.png' test ! -e "$T/preview-unlock.png"
check 'reset убрал ассеты из managed' \
  jq -e '."wallpaper-glass" == null' "$STATE/managed.json" >/dev/null

# --- следующий pick снова создаёт ассеты ---
$BIN/wallpaper-colors pick 0 >/dev/null
check 'pick после reset создал unlock.png' test -f "$T/unlock.png"
check 'pick после reset создал preview-unlock.png' test -f "$T/preview-unlock.png"

# --- uninstall удаляет созданные ассеты и возвращает чужие ---
"$STATE/uninstall.sh" >/dev/null 2>&1
check 'uninstall вернул правленый unlock.png' grep -q '# user logo' "$T/unlock.png"
check 'uninstall удалил созданный preview-unlock.png' test ! -e "$T/preview-unlock.png"
check 'uninstall вернул colors.toml' grep -q 'original theme palette' "$T/colors.toml"

# --- чужие ассеты до установки восстанавливаются при uninstall ---
printf 'my own unlock\n' >"$T/unlock.png"
printf 'my own preview\n' >"$T/preview-unlock.png"
"$BIN/install" >/dev/null 2>&1
check 'install перекрасил чужие ассеты' eq "$(head -n 1 "$T/unlock.png")" 'stub png'
"$STATE/uninstall.sh" >/dev/null 2>&1
check 'uninstall вернул чужой unlock.png' eq "$(file "$T/unlock.png")" 'my own unlock'
check 'uninstall вернул чужой preview-unlock.png' eq "$(file "$T/preview-unlock.png")" 'my own preview'

# --- без magick палитра работает, ассеты не создаются ---
# PATH только из symlink-фермы без magick: check_dep видит его отсутствие.
NO_MAGICK_BIN=$TMP/nomagick-bin
mkdir -p "$NO_MAGICK_BIN"
for f in /usr/bin/* /bin/*; do
  name=${f##*/}
  [[ $name == magick* || -e $STUBS/$name || ! -f $f || ! -x $f ]] && continue
  ln -sf "$f" "$NO_MAGICK_BIN/$name" 2>/dev/null || true
done
mv "$STUBS/magick" "$STUBS/magick.stub"
rm -f "$STATE/missing-magick"
PATH="$NO_MAGICK_BIN:$STUBS" "$BIN/install" >/dev/null 2>&1 ||
  { echo "install without magick failed"; exit 1; }
check 'без magick палитра установлена' grep -q '^accent' "$T/colors.toml"
check 'без magick чужие ассеты не тронуты' eq "$(file "$T/unlock.png")" 'my own unlock'
check 'без magick предупреждение показано один раз' test -e "$STATE/missing-magick"
mv "$STUBS/magick.stub" "$STUBS/magick"

# --- настоящий magick: пиксельное совпадение со стоковой темой ---
if [[ -n $REAL_MAGICK && -f /usr/share/omarchy/themes/catppuccin/unlock.png ]]; then
  ln -sf "$REAL_MAGICK" "$STUBS/magick"
  REF=$TMP/ref
  mkdir -p "$REF"
  printf 'accent = "#89b4fa"\nbackground = "#1e1e2e"\nforeground = "#cdd6f4"\n' >"$REF/colors.toml"
  OMARCHY_PATH=/usr/share/omarchy "$BIN/login-assets" "$REF/colors.toml" "$REF/out"
  check 'unlock.png пиксельно совпадает со стоковым' \
    eq "$("$REAL_MAGICK" compare -metric AE "$REF/out/unlock.png" \
      /usr/share/omarchy/themes/catppuccin/unlock.png null: 2>&1)" '0 (0)'
  check 'preview-unlock.png пиксельно совпадает со стоковым' \
    eq "$("$REAL_MAGICK" compare -metric AE "$REF/out/preview-unlock.png" \
      /usr/share/omarchy/themes/catppuccin/preview-unlock.png null: 2>&1)" '0 (0)'
fi

# --- сбой генерации ассетов не валит основную палитру ---
rm -f "$OMARCHY_ROOT/default/plymouth/logo.png"
rm -f "$STATE/last-error"
set +e
$BIN/wallpaper-colors sync >/dev/null 2>"$TMP/assets-fail.err"
rc=$?
set -e
check 'сбой ассетов не ломает sync' eq "$rc" 0
check 'палитра осталась применённой' grep -q '^accent' "$T/colors.toml"
check 'сбой ассетов записан в last-error' test -s "$STATE/last-error"
check 'sources доносит ошибку ассетов до панели' \
  bash -c 'jq -e "(.last_error // \"\") | length > 0" <<<"$("$1/wallpaper-colors" sources)" >/dev/null' \
  _ "$BIN"
check 'install не стирает ошибку ассетов' bash -c '
  "$1/install" >/dev/null 2>&1
  test -s "$2/last-error"
' _ "$BIN" "$STATE"

# --- кнопка в панели: только штатный вызов, без своего sudo ---
check 'BarWidget вызывает стоковый set-by-theme' \
  grep -q 'omarchy-plymouth-set-by-theme' "$ROOT/BarWidget.qml"
check 'BarWidget открывает плавающий терминал' \
  grep -q 'omarchy-launch-floating-terminal-with-presentation' "$ROOT/BarWidget.qml"
check 'BarWidget экранирует имя темы' grep -q 'Util.shellQuote' "$ROOT/BarWidget.qml"
check 'BarWidget не трогает sudoers' \
  bash -c '! grep -qiE "NOPASSWD|sudoers" "$1"' _ "$ROOT/BarWidget.qml"
check 'текст кнопки обрезается по ширине' grep -q 'elide: Text.ElideRight' "$ROOT/BarWidget.qml"
check 'переводы кнопки есть' \
  bash -c 'grep -q "\"login\"" "$1" && grep -q "\"login.apply\"" "$1" && grep -q "\"login.confirm\"" "$1"' \
  _ "$ROOT/i18n/en.json"

report
