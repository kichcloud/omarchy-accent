#!/usr/bin/env bash
# Регрессионные тесты исправлений, найденных при ревью: потеря state,
# невалидируемые данные и слишком грубый ключ кэша.
set -uo pipefail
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

# --- сбой jq при записи managed.json не должен подменить его пустым ---
# Раньше `jq ... "$managed" | state_write "$managed"` коммитил пустой файл
# при падении jq, после чего uninstall отказывался восстанавливать тему.
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for jq failure failed"; exit 1; }
printf 'stale palette\n' >"$THEMES/wallpaper-glass/colors.toml"
jq_before=$(cat "$STATE/managed.json")
cat >"$STUBS/jq" <<SH
#!/bin/sh
for a in "\$@"; do [ "\$a" = k ] && exit 7; done
exec /usr/bin/jq "\$@"
SH
chmod +x "$STUBS/jq"
set +e
"$BIN/wallpaper-colors" pick 1 >/dev/null 2>"$TMP/jq-fail.err"
rc=$?
set -e
check 'pick при сбое jq завершается ошибкой' test "$rc" -ne 0
check 'pick при сбое jq сохраняет managed.json' eq "$(cat "$STATE/managed.json")" "$jq_before"
check 'pick при сбое jq сохраняет валидный JSON' \
  /usr/bin/jq -e . "$STATE/managed.json" >/dev/null 2>&1
rm -f "$STUBS/jq"
rm -f "$STATE/last-error"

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

# --- отсутствующий хэш целостности тоже должен блокировать uninstall ---
"$BIN/install" >/dev/null 2>&1 || exit 1
mv "$STATE/uninstall.sha256" "$TMP/uninstall.sha256.keep"
set +e
out=$(bash "$STATE/uninstall.sh" 2>&1); rc=$?
set -e
check 'uninstall отказывается без хэша целостности' test "$rc" -ne 0
check 'отказ по хэшу виден' grep -q 'refusing to run' <<<"$out"
mv "$TMP/uninstall.sha256.keep" "$STATE/uninstall.sha256"

# --- state_write не должна писать «поверх» каталога ---
check 'state_write отвергает каталог вместо файла' \
  bash -c 'source "$1/bin/common.sh"; mkdir -p "$2/dir-target"; ! printf x | state_write "$2/dir-target"' \
  _ "$ROOT" "$STATE"

# --- timeout без --kill-after не убивает процесс, игнорирующий SIGTERM ---
# Эксперимент: `timeout 1 stubborn.sh` (trap '' TERM) живёт и через 3 с.
check 'все вызовы timeout имеют --kill-after' \
  bash -c '
    re="(^|[[:space:](])timeout[[:space:]]"
    for f in "$@"; do
      while IFS= read -r line; do
        [[ $line =~ ^[[:space:]]*# ]] && continue
        [[ $line =~ $re ]] || continue
        [[ $line == *"--kill-after"* ]] || {
          echo "no --kill-after: $f: $line" >&2; exit 1; }
      done <"$f"
    done
  ' _ "$ROOT/bin/common.sh" "$ROOT/bin/install" "$ROOT/bin/uninstall" \
     "$ROOT/bin/wallpaper-colors" "$ROOT/bin/migrations/002-remove-4x-cursor.sh"

# --- uninstall самодостаточен: общие примитивы не должны расходиться ---
# uninstall не source-ит common.sh, поэтому функции скопированы. Держим их
# побайтово одинаковыми, иначе правка безопасности в одном месте затеряется.
check 'общие примитивы common.sh и uninstall не разошлись' \
  bash -c '
    extract() { sed -n "/^$2() {/,/^}/p" "$1"; }
    for fn in canonical_path safe_root safe_backup_file valid_theme_name ensure_state_file state_write; do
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

# --- миграция 004 убирает только подтверждённо свои legacy-ассеты ---
# Ревью маркетплейса: вхождение темы в managed.json не доказывает, что файл
# создал плагин. Удаляем только если legacy-запись хранит sha256 и он совпал;
# чужую графику и файлы без доказательства владельца оставляем.
cp "$STATE/managed.json" "$TMP/managed.before-migration"
printf '3\n' >"$STATE/schema-version"
printf 'legacy\n' >"$THEMES/wallpaper-glass/unlock.png"
printf 'legacy\n' >"$THEMES/wallpaper-glass/preview-unlock.png"
h=$(sha256sum "$THEMES/wallpaper-glass/unlock.png" | cut -d' ' -f1)
jq --arg h "$h" '
  ."wallpaper-glass".assets = {
    "unlock.png": {hash:$h, backup:""},
    "preview-unlock.png": {hash:"0000000000000000000000000000000000000000000000000000000000000000", backup:""}
  }
' "$STATE/managed.json" >"$TMP/migration-managed.json"
mv "$TMP/migration-managed.json" "$STATE/managed.json"
"$BIN/install" >/dev/null 2>&1
check 'миграция 004 удалила подтверждённый unlock.png' \
  test ! -e "$THEMES/wallpaper-glass/unlock.png"
check 'миграция 004 сохранила чужой preview-unlock.png' \
  eq "$(cat "$THEMES/wallpaper-glass/preview-unlock.png")" legacy
check 'schema-version обновлён до 4' eq "$(file "$STATE/schema-version")" 4
cp "$TMP/managed.before-migration" "$STATE/managed.json"
rm -f "$THEMES/wallpaper-glass/preview-unlock.png"

# --- ведущий ноль в schema-version не должен пропускать миграции ---
printf '03\n' >"$STATE/schema-version"
printf 'legacy\n' >"$THEMES/wallpaper-glass/unlock.png"
h=$(sha256sum "$THEMES/wallpaper-glass/unlock.png" | cut -d' ' -f1)
jq --arg h "$h" '."wallpaper-glass".assets = {"unlock.png": {hash:$h, backup:""}}' \
  "$STATE/managed.json" >"$TMP/migration-managed.json"
mv "$TMP/migration-managed.json" "$STATE/managed.json"
"$BIN/install" >/dev/null 2>&1
check 'ведущий ноль в schema-version не ломает миграции' \
  eq "$(file "$STATE/schema-version")" 4
check 'миграция 004 сработала при schema=03' \
  test ! -e "$THEMES/wallpaper-glass/unlock.png"
cp "$TMP/managed.before-migration" "$STATE/managed.json"

# --- без managed.json миграция не трогает чужую графику ---
printf '3\n' >"$STATE/schema-version"
printf 'user original\n' >"$THEMES/wallpaper-glass/unlock.png"
mv "$STATE/managed.json" "$TMP/managed.hidden"
"$BIN/install" >/dev/null 2>&1
check 'миграция 004 сохраняет графику без managed.json' \
  eq "$(cat "$THEMES/wallpaper-glass/unlock.png")" 'user original'
mv "$TMP/managed.hidden" "$STATE/managed.json"
rm -f "$THEMES/wallpaper-glass/unlock.png"

# --- чтение state по симлинку: запись запрещена, чтение обязано симметрично ---
# setmode без аргумента печатал режим прямо из $STATE/mode по симлинку,
# обходя state_write-запрет. Возвращаем «auto», а не внешнее значение.
printf 'light\n' >"$TMP/mode-victim"
rm -f "$STATE/mode"; ln -s "$TMP/mode-victim" "$STATE/mode"
check 'mode не читает симлинк' eq "$("$BIN/wallpaper-colors" mode 2>/dev/null)" auto
rm -f "$STATE/mode"; printf 'dark\n' >"$STATE/mode"
# install-version / schema-version аналогально: state_get отвергает симлинк,
# а не читает подложенное значение маркера версии.
printf '%s\n' "$(jq -r .version "$ROOT/manifest.json")" >"$TMP/version-victim"
rm -f "$STATE/install-version"; ln -s "$TMP/version-victim" "$STATE/install-version"
set +e
"$BIN/install" --ensure >/dev/null 2>&1; rc=$?
set -e
check 'install --ensure не доверяет симлинку install-version' test "$rc" -ne 0
check 'install не разыменовал симлинк install-version' test -L "$STATE/install-version"
rm -f "$STATE/install-version"; printf '%s\n' "$(jq -r .version "$ROOT/manifest.json")" >"$STATE/install-version"
rm -f "$STATE/schema-version"; ln -s "$TMP/version-victim" "$STATE/schema-version"
set +e
"$BIN/install" >/dev/null 2>&1; rc=$?
set -e
check 'install не доверяет симлинку schema-version' test "$rc" -ne 0
rm -f "$STATE/schema-version"; printf '4\n' >"$STATE/schema-version"

# --- потеря managed при совпадающей палитре не создаёт сироты и оверлей ---
"$BIN/install" >/dev/null 2>&1 || exit 1
$BIN/wallpaper-colors sync >/dev/null
printf '{}\n' >"$STATE/managed.json"
before=$(find "$STATE/backups" -type f 2>/dev/null | wc -l)
$BIN/wallpaper-colors sync >/dev/null
check 'sync фиксирует managed, даже если палитра уже на месте' \
  grep -q '"wallpaper-glass"' "$STATE/managed.json"
after=$(find "$STATE/backups" -type f 2>/dev/null | wc -l)
check 'сирота-бэкап создаётся один раз' test "$after" -eq "$((before + 1))"
check 'свежий бэкап генерации помечен как stock' \
  eq "$(jq -r '."wallpaper-glass".backup_kind' "$STATE/managed.json")" stock
$BIN/wallpaper-colors sync >/dev/null
check 'повторный sync не создаёт бэкап' \
  eq "$(find "$STATE/backups" -type f 2>/dev/null | wc -l)" "$after"

# Имя с ведущей точкой Omarchy не принимает: плагин обязан отклонять его так же
# раньше, чем создаст нечитаемый оверлей или заблокирует uninstall.
check 'valid_theme_name отвергает ведущую точку' \
  bash -c 'source "$1/bin/common.sh"; ! valid_theme_name ".hidden"' _ "$ROOT"

# --- перевод строки в backup не должен сдвигать поля managed.json ---
"$BIN/install" >/dev/null 2>&1 || exit 1
cp "$STATE/managed.json" "$TMP/managed.nl.save"
nl_kind_before=$(jq -r '."wallpaper-glass".backup_kind' "$STATE/managed.json")
jq --arg b "$(printf '/tmp/fake\nsecond-line')" \
  '."wallpaper-glass".backup = $b' "$STATE/managed.json" >"$TMP/m.json"
mv "$TMP/m.json" "$STATE/managed.json"
$BIN/wallpaper-colors sync >/dev/null 2>&1 || { echo "sync with newline backup failed"; exit 1; }
check 'перевод строки в backup не портит путь' \
  eq "$(jq -r '."wallpaper-glass".backup | @json' "$STATE/managed.json")" '"/tmp/fake\nsecond-line"'
check 'перевод строки в backup не портит backup_kind' \
  eq "$(jq -r '."wallpaper-glass".backup_kind' "$STATE/managed.json")" "$nl_kind_before"
cp "$TMP/managed.nl.save" "$STATE/managed.json"

# --- ведущий ноль в индексе не ломает bash-арифметику ---
printf '{"%s":"01"}\n' "$CUR/bg.jpg" >"$STATE/picks.json"
rm -f "$STATE/sources.json" "$STATE/last-error"
set +e
$BIN/wallpaper-colors sources >/dev/null 2>"$TMP/leading.err"; rc=$?
set -e
check 'ведущий ноль в picks.json не роняет CLI' eq "$rc" 0
check 'ведущий ноль не пишет ошибку арифметики' \
  bash -c '! grep -qiE "value too great|основани" "$1"' _ "$TMP/leading.err"
check 'ведущий ноль нормализуется при чтении кэша' \
  bash -c 'jq -e ".active == 1" "$1" >/dev/null' _ "$STATE/sources.json"
printf '{}\n' >"$STATE/picks.json"
$BIN/wallpaper-colors pick 01 >/dev/null
check 'pick 01 пишет нормализованный индекс' \
  bash -c 'jq -e --arg i "$1" ".[$i] == 1" "$2" >/dev/null' _ "$CUR/bg.jpg" "$STATE/picks.json"

# --- reset: отсутствующий стоковый colors.toml не должен ломать «Тему по умолчанию» ---
"$BIN/install" >/dev/null 2>&1 || exit 1
cp "$THEMES/wallpaper-glass/colors.toml" "$STATE/backups/reset-stock-backup.toml"
jq -n --arg b "$STATE/backups/reset-stock-backup.toml" \
  '{"wallpaper-glass": {backup:$b, hash:"", image:"", backup_kind:"stock"}}' \
  >"$STATE/managed.json"
set +e
out=$("$BIN/wallpaper-colors" reset 2>&1); rc=$?
set -e
check 'reset без стокового файла не падает' eq "$rc" 0
check 'reset без стокового файла возвращает палитру из бэкапа' \
  cmp -s "$THEMES/wallpaper-glass/colors.toml" "$STATE/backups/reset-stock-backup.toml"
check 'reset без стокового файла пишет диагностику' \
  grep -q 'stock colors.toml is missing' <<<"$out"

# --- все state-записи идут через state_write: каталог вместо файла отвергается ---
"$BIN/install" >/dev/null 2>&1 || exit 1
rm -f "$STATE/picks.json"; mkdir -p "$STATE/picks.json"
set +e
$BIN/wallpaper-colors pick 0 >/dev/null 2>&1; rc=$?
set -e
check 'pick отвергает каталог вместо picks.json' test "$rc" -ne 0
check 'pick не пишет внутрь каталога' test -z "$(find "$STATE/picks.json" -mindepth 1 -print -quit)"
rmdir "$STATE/picks.json"

printf '{}\n' >"$STATE/picks.json"
rm -f "$STATE/sources.json"; mkdir -p "$STATE/sources.json"
set +e
$BIN/wallpaper-colors sources >/dev/null 2>&1; rc=$?
set -e
check 'sources отвергает каталог вместо sources.json' test "$rc" -ne 0
check 'sources не пишет внутрь каталога' test -z "$(find "$STATE/sources.json" -mindepth 1 -print -quit)"
rmdir "$STATE/sources.json"

rm -f "$STATE/managed.json"; mkdir -p "$STATE/managed.json"
set +e
$BIN/wallpaper-colors sync >/dev/null 2>&1; rc=$?
set -e
check 'sync отвергает каталог вместо managed.json' test "$rc" -ne 0
check 'sync не пишет внутрь каталога' test -z "$(find "$STATE/managed.json" -mindepth 1 -print -quit)"
rmdir "$STATE/managed.json"

# --- backups не должен быть симлинком в чужой каталог ---
"$BIN/install" >/dev/null 2>&1 || exit 1
rm -rf "$STATE/backups"; mkdir -p "$TMP/fake-backups"; ln -s "$TMP/fake-backups" "$STATE/backups"
set +e
out=$("$BIN/wallpaper-colors" sync 2>&1); rc=$?
set -e
check 'sync отвергает симлинк backups' test "$rc" -ne 0
check 'причина симлинка видна' grep -q 'unsafe backups directory' <<<"$out"
check 'symlink не использован для записи' test -z "$(find "$TMP/fake-backups" -mindepth 1 -print -quit)"
rm -f "$STATE/backups"; mkdir -p "$STATE/backups"

# --- uninstall: симлинк backups + вложенный путь не даёт подменить палитру ---
# safe_backup_file проверял только родителя файла: симлинк на сам backups
# проходил, если backup лежал во вложенном каталоге. Воспроизводим атаку из
# ревью: uninstall копировал произвольный файл в colors.toml активной темы.
"$BIN/install" >/dev/null 2>&1 || exit 1
EVIL_BACKUPS=$TMP/evil-backups
mkdir -p "$EVIL_BACKUPS/nested"
printf 'EVIL-PALETTE\naccent = "#ffff00"\n' >"$EVIL_BACKUPS/nested/evil.toml"
printf 'SAFE-PALETTE\naccent = "#112233"\n' >"$THEMES/wallpaper-glass/colors.toml"
rm -rf "$STATE/backups"; ln -s "$EVIL_BACKUPS" "$STATE/backups"
jq --arg b "$STATE/backups/nested/evil.toml" \
  '."wallpaper-glass" = {backup:$b,hash:"",image:"",backup_kind:"user"}' \
  "$STATE/managed.json" >"$TMP/m.backup-attack.json"
mv "$TMP/m.backup-attack.json" "$STATE/managed.json"
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
rm -rf "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
set +e
out=$("$STATE/uninstall.sh" 2>&1); rc=$?
set -e
check 'uninstall отвергает симлинк backups' test "$rc" -ne 0
check 'uninstall не копирует палитру вне state' \
  bash -c '! grep -q EVIL-PALETTE "$1"' _ "$THEMES/wallpaper-glass/colors.toml"
check 'uninstall сохраняет текущую палитру' \
  grep -q 'SAFE-PALETTE' "$THEMES/wallpaper-glass/colors.toml"
check 'причина отказа видна' grep -q 'unsafe backups' <<<"$out"
# Возвращаем рабочее состояние для следующих тестов.
rm -f "$STATE/backups"; mkdir -p "$STATE/backups"
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
mkdir -p "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
printf '{}\n' >"$STATE/managed.json"

# --- uninstall: симлинк install-version не является маркером принадлежности ---
"$BIN/install" >/dev/null 2>&1 || exit 1
printf '5.7.4\n' >"$TMP/marker-victim"
rm -f "$STATE/install-version"; ln -s "$TMP/marker-victim" "$STATE/install-version"
printf 'MARKER-PALETTE\naccent = "#112233"\n' >"$THEMES/wallpaper-glass/colors.toml"
set +e
out=$("$STATE/uninstall.sh" 2>&1); rc=$?
set -e
check 'uninstall отвергает симлинк install-version' test "$rc" -ne 0
check 'uninstall с симлинком маркера сохраняет палитру' \
  grep -q 'MARKER-PALETTE' "$THEMES/wallpaper-glass/colors.toml"
rm -f "$STATE/install-version"
printf '%s\n' "$(jq -r .version "$ROOT/manifest.json")" >"$STATE/install-version"

# --- backup_kind: первая запись не должна применять старую эвристику ---
STOCK=$TMP/share/omarchy/themes/wallpaper-glass
mkdir -p "$STOCK"
printf 'stock palette\naccent = "#7fbbb3"\n' >"$STOCK/colors.toml"
"$BIN/install" >/dev/null 2>&1 || exit 1
rm -f "$STATE/off"   # предыдущий тест reset оставил тему выключенной
cp "$THEMES/wallpaper-glass/colors.toml" "$TMP/generated.toml"
sed 's/^accent = .*/accent = "#123456"/' "$TMP/generated.toml" >"$TMP/hand-edited.toml"
cp "$TMP/hand-edited.toml" "$THEMES/wallpaper-glass/colors.toml"
printf '{}\n' >"$STATE/managed.json"
rm -f "$STATE/sources.json"
OMARCHY_PATH="$TMP/share/omarchy" "$BIN/wallpaper-colors" sync >/dev/null 2>&1
check 'первая запись: ручная правка accent не помечена stock' \
  eq "$(jq -r '."wallpaper-glass".backup_kind' "$STATE/managed.json")" user

# --- пустой backup с живым оверлеем: отказ вместо тихого сброса на сток ---
"$BIN/install" >/dev/null 2>&1 || exit 1
TARGET=$THEMES/wallpaper-glass/colors.toml
printf 'generated palette\naccent = "#112233"\n' >"$TARGET"
jq -n '{"wallpaper-glass": {backup:"", hash:"", image:"", backup_kind:"user"}}' \
  >"$STATE/managed.json"
set +e
out=$("$BIN/wallpaper-colors" reset 2>&1); rc=$?
set -e
check 'reset при пустом бэкапе не удаляет оверлей' test "$rc" -ne 0
check 'reset при пустом бэкапе сохраняет палитру' grep -q 'generated palette' "$TARGET"
check 'reset при пустом бэкапе объясняет отказ' grep -q 'no backup to restore' <<<"$out"
check 'reset при пустом бэкапе сохраняет managed' \
  jq -e '."wallpaper-glass" != null' "$STATE/managed.json" >/dev/null

# --- uninstall: пустой бэкап не даёт права удалять палитру ---
printf 'generated palette\naccent = "#112233"\n' >"$TARGET"
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
set +e
out=$("$STATE/uninstall.sh" 2>&1); rc=$?
set -e
check 'uninstall при пустом бэкапе возвращает ошибку' test "$rc" -ne 0
check 'uninstall при пустом бэкапе сохраняет палитру' grep -q 'generated palette' "$TARGET"
check 'uninstall при пустом бэкапе сохраняет state' test -d "$STATE"
check 'uninstall при пустом бэкапе объясняет отказ' grep -q 'no backup to restore' <<<"$out"
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"

# --- managed.json не может указать на произвольный файл как на бэкап ---
"$BIN/install" >/dev/null 2>&1 || exit 1
printf 'VICTIM-DATA\n' >"$TMP/outside.toml"
jq --arg b "$TMP/outside.toml" \
  '."wallpaper-glass".backup = $b | ."wallpaper-glass".backup_kind = "user"' \
  "$STATE/managed.json" >"$TMP/managed.outside.json"
mv "$TMP/managed.outside.json" "$STATE/managed.json"
set +e
out=$("$BIN/wallpaper-colors" reset 2>&1); rc=$?
set -e
check 'reset отвергает бэкап вне state/backups' test "$rc" -ne 0
check 'чужой файл не попал в палитру' \
  bash -c '! grep -q VICTIM-DATA "$1"' _ "$TARGET"
check 'причина отказа по бэкапу видна' grep -q 'unsafe backup' <<<"$out"

# --- уведомление об отсутствующей зависимости повторяется после неудачи ---
cat >"$STUBS/omarchy-notification-send" <<'SH'
#!/bin/sh
echo "notify $*" >>"$LOG"
exit 1
SH
chmod +x "$STUBS/omarchy-notification-send"
rm -f "$STATE/missing-imaginary-dep" "$LOG"
bash -c '
  source "$1/bin/common.sh"
  check_dep imaginary-dep >/dev/null 2>&1 || true
  check_dep imaginary-dep >/dev/null 2>&1 || true
' _ "$ROOT"
check 'неудавшееся уведомление повторяется' \
  eq "$(grep -c '^notify ' "$LOG" || true)" 2
cat >"$STUBS/omarchy-notification-send" <<'SH'
#!/bin/sh
echo "notify $*" >>"$LOG"
exit 0
SH
chmod +x "$STUBS/omarchy-notification-send"
rm -f "$STATE/missing-imaginary-dep" "$LOG"
bash -c '
  source "$1/bin/common.sh"
  check_dep imaginary-dep >/dev/null 2>&1 || true
  check_dep imaginary-dep >/dev/null 2>&1 || true
' _ "$ROOT"
check 'успешное уведомление показывается один раз' \
  eq "$(grep -c '^notify ' "$LOG" || true)" 1

# --- индекс pick не должен переполнять bash-арифметику ---
"$BIN/install" >/dev/null 2>&1 || exit 1
printf '{}\n' >"$STATE/picks.json"
set +e
out=$("$BIN/wallpaper-colors" pick 9223372036854775808 2>&1); rc=$?
set -e
check 'pick отвергает индекс ≥ 2^63' test "$rc" -ne 0
check 'pick не портит picks.json при переполнении' \
  eq "$(cat "$STATE/picks.json")" '{}'
check 'причина отказа индекса видна' grep -q 'usage:' <<<"$out"
set +e
out=$("$BIN/wallpaper-colors" pick 18446744073709551617 2>&1); rc=$?
set -e
check 'pick отвергает индекс, переполняющийся в 1' test "$rc" -ne 0
check 'второй отказ тоже не портит picks.json' \
  eq "$(cat "$STATE/picks.json")" '{}'
"$BIN/wallpaper-colors" sync >/dev/null 2>&1
check 'sync работает после отклонённых индексов' \
  eq "$(jq -r 'type' "$STATE/sources.json")" object
# Ведущие нули — легитимная форма индекса и не должны считаться переполнением.
"$BIN/wallpaper-colors" pick 01 >/dev/null 2>&1
check 'pick с ведущим нулем пишет нормализованный индекс' \
  jq -e --arg i "$CUR/bg.jpg" '.[$i] == 1' "$STATE/picks.json" >/dev/null
# Ядовитый picks.json извне тоже отвергается, но не переписывается.
printf '{"%s": 9223372036854775808}\n' "$CUR/bg.jpg" >"$STATE/picks.json"
set +e
"$BIN/wallpaper-colors" sources >/dev/null 2>&1; rc=$?
set -e
check 'sources отвергает огромный индекс в picks.json' test "$rc" -ne 0

# --- миграция 001 не должна писать через симлинк каталога темы ---
VICTIM=$TMP/victim-theme
mkdir -p "$VICTIM"
printf '# Written by the Wallpaper Colors plugin. Choose Theme default in its bar popup to remove it.\naccent = "#000000"\n' \
  >"$VICTIM/colors.toml"
ln -s "$VICTIM" "$THEMES/linked"
bash "$ROOT/bin/migrations/001-remove-v2-marker.sh" >/dev/null 2>&1
check 'миграция 001 не тронула файл по симлинку' \
  grep -q 'Written by the Wallpaper Colors plugin' "$VICTIM/colors.toml"
check 'миграция 001 не оставила temp в чужом каталоге' \
  test -z "$(find "$VICTIM" -maxdepth 1 -name '.colors.migrate.*' -print -quit)"
rm -f "$THEMES/linked"

# --- отказ записи кэша не должен быть молчаливым ---
printf '{}\n' >"$STATE/picks.json"
"$BIN/install" >/dev/null 2>&1 || exit 1
rm -f "$STATE/last-error"
rm -f "$STATE/sources.json"; mkdir -p "$STATE/sources.json"
set +e
out=$("$BIN/wallpaper-colors" sync 2>&1); rc=$?
set -e
check 'sync при отказе записи кэша возвращает ошибку' test "$rc" -ne 0
check 'отказ записи кэша записан в last-error' \
  grep -q 'could not write' "$STATE/last-error"
check 'причина отказа видна в stderr' grep -q 'could not write' <<<"$out"
rmdir "$STATE/sources.json"

# --- reset: флип use_stock из-за отсутствия стока не снимает guard бэкапа ---
"$BIN/install" >/dev/null 2>&1 || exit 1
TARGET=$THEMES/wallpaper-glass/colors.toml
printf 'VICTIM-STOCK-DATA\n' >"$TMP/outside-stock.toml"
mkdir -p "$TMP/nostock/omarchy/themes/wallpaper-glass"
jq --arg b "$TMP/outside-stock.toml" \
  '."wallpaper-glass".backup = $b | ."wallpaper-glass".backup_kind = "stock"' \
  "$STATE/managed.json" >"$TMP/managed.stock.json"
mv "$TMP/managed.stock.json" "$STATE/managed.json"
printf 'CURRENT-THEME-PALETTE\n' >"$TARGET"
set +e
out=$(OMARCHY_PATH="$TMP/nostock/omarchy" "$BIN/wallpaper-colors" reset 2>&1); rc=$?
set -e
check 'reset при backup_kind=stock и отсутствии стока не читает чужой файл' test "$rc" -ne 0
check 'чужой файл не попал в палитру после флипа use_stock' \
  bash -c '! grep -q VICTIM-STOCK-DATA "$1"' _ "$TARGET"
check 'reset объясняет отказ по бэкапу после флипа' grep -q 'unsafe backup' <<<"$out"
check 'reset сохранил текущую палитру' grep -q 'CURRENT-THEME-PALETTE' "$TARGET"

# --- подмена палитры в кэше: невалидный кэш пересобирается, TOML не течёт ---
printf '{}\n' >"$STATE/managed.json"
rm -f "$STATE/off" "$STATE/last-error"
"$BIN/install" >/dev/null 2>&1 || exit 1
rm -f "$STATE/sources.json"
"$BIN/wallpaper-colors" sources >/dev/null 2>&1 || exit 1
jq '.palettes[0] = "mode = \"dark\"\naccent = \"#ffffff\"\nINJECTED = \"yes\""' \
  "$STATE/sources.json" >"$TMP/sources.tampered.json"
mv "$TMP/sources.tampered.json" "$STATE/sources.json"
set +e
out=$("$BIN/wallpaper-colors" sync 2>&1); rc=$?
set -e
check 'sync пересобирает палитру при подменённом кэше' test "$rc" -eq 0
check 'инъекция из кэша не попала в colors.toml' \
  bash -c '! grep -q INJECTED "$1"' _ "$TARGET"
check 'кэш переписан чистой палитрой' \
  bash -c '! jq -e ".\"palettes\"[0] | contains(\"INJECTED\")" "$1" >/dev/null' _ "$STATE/sources.json"

# --- reset: backup_kind=user возвращает именно пользовательскую палитру ---
"$BIN/install" >/dev/null 2>&1 || exit 1
printf 'USER-RESET-PALETTE\n' >"$THEMES/wallpaper-glass/colors.toml"
cp "$THEMES/wallpaper-glass/colors.toml" "$STATE/backups/user-reset.toml"
jq -n --arg b "$STATE/backups/user-reset.toml" \
  '{"wallpaper-glass":{backup:$b,hash:"",image:"",backup_kind:"user"}}' >"$STATE/managed.json"
rm -f "$STATE/off"
"$BIN/wallpaper-colors" reset >/dev/null 2>&1 || true
check 'reset с backup_kind=user возвращает пользовательскую палитру' \
  grep -q 'USER-RESET-PALETTE' "$THEMES/wallpaper-glass/colors.toml"

# --- uninstall: устаревший ответ listPlugins не отменяет решение shell.json ---
"$BIN/install" >/dev/null 2>&1 || exit 1
printf 'STALE-SHELL-PALETTE\n' >"$THEMES/wallpaper-glass/colors.toml"
cp "$THEMES/wallpaper-glass/colors.toml" "$STATE/backups/stale-shell.toml"
jq -n --arg b "$STATE/backups/stale-shell.toml" \
  '{"wallpaper-glass":{backup:$b,hash:"",image:"",backup_kind:"user"}}' >"$STATE/managed.json"
cat >"$STUBS/omarchy-shell" <<'SH'
#!/bin/sh
printf '[{"id":"io.github.kichcloud.omarchy-accent","enabled":true}]\n'
SH
chmod +x "$STUBS/omarchy-shell"
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
"$STATE/uninstall.sh" --on-unload >/dev/null 2>&1 || true
check 'uninstall при устаревшем enabled=true следует shell.json' \
  grep -q 'STALE-SHELL-PALETTE' "$THEMES/wallpaper-glass/colors.toml"
check 'uninstall при устаревшем ответе shell удалил state' test ! -d "$STATE"
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
write_omarchy_shell_stub

# --- uninstall: унаследованный STATE_DIR не подменяет каталог бэкапов ---
# Раньше resolve_backup()/safe_backup_file() брали base из `${STATE_DIR:-$STATE}`,
# поэтому env STATE_DIR позволял подсунуть чужой colors.toml при выгрузке.
"$BIN/install" >/dev/null 2>&1 || exit 1
EVIL=$TMP/evil-state
mkdir -p "$EVIL/backups"
printf 'EVIL-PALETTE\naccent = "#ffff00"\n' >"$EVIL/backups/evil.toml"
jq -n --arg b "$EVIL/backups/evil.toml" \
  '{"wallpaper-glass":{backup:$b,hash:"",image:"",backup_kind:"user"}}' >"$STATE/managed.json"
printf 'SAFE-PALETTE\n' >"$THEMES/wallpaper-glass/colors.toml"
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
rm -rf "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
set +e
STATE_DIR="$EVIL" "$STATE/uninstall.sh" --on-unload >/dev/null 2>&1
rc=$?
set -e
check 'uninstall с подложным STATE_DIR не меняет палитру' \
  grep -q 'SAFE-PALETTE' "$THEMES/wallpaper-glass/colors.toml"
check 'uninstall с подложным STATE_DIR не копирует чужой файл' \
  bash -c '! grep -q EVIL-PALETTE "$1"' _ "$THEMES/wallpaper-glass/colors.toml"
check 'uninstall с подложным STATE_DIR отказывается и сохраняет state' \
  bash -c 'test "$1" -ne 0 && test -d "$2"' _ "$rc" "$STATE"
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
mkdir -p "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"

# --- reset: пустой backup + исчезнувший сток не должен молча оставлять оверлей ---
# До переключения use_stock guard был, после переключения — нет: reset
# возвращал 0, но тема оставалась перекрашенной.
"$BIN/install" >/dev/null 2>&1 || exit 1
mkdir -p "$TMP/empty-omarchy/themes"
printf 'STUCK-PALETTE\naccent = "#00ff00"\n' >"$THEMES/wallpaper-glass/colors.toml"
printf '{"wallpaper-glass":{"backup":"","hash":"","image":"","backup_kind":"stock"}}\n' >"$STATE/managed.json"
rm -f "$STATE/off"
set +e
out=$(OMARCHY_PATH="$TMP/empty-omarchy" "$BIN/wallpaper-colors" reset 2>&1)
rc=$?
set -e
check 'reset с пустым бэкапом и исчезнувшим стоком возвращает ошибку' test "$rc" -ne 0
check 'reset сохраняет перекрашенный оверлей при отсутствии источника' \
  grep -q 'STUCK-PALETTE' "$THEMES/wallpaper-glass/colors.toml"
check 'reset объясняет отказ' grep -q 'no backup to restore' <<<"$out"

check 'uninstall: rm -rf state защищён повторной проверкой пути' \
  bash -c '
    s=$(sed -n "/^# Компонент state-пути/,/^rm -rf/p" "$1")
    grep -q "state_dir_is_ours" <<<"$s"
  ' _ "$BIN/uninstall"

# --- state_write: chmod применяется к temp ДО mv ---
# После mv путь можно подменить symlink'ом (репро: stub mv создаёт ссылку),
# и chmod 600 изменил бы режим чужого файла. Проверяем обе копии примитива —
# побайтовое равенство уже проверено выше.
victim=$TMP/mode-victim.txt
printf 'VICTIM\n' >"$victim"
chmod 644 "$victim"
cat >"$STUBS/mv" <<SH
#!/bin/bash
/usr/bin/mv "\$@"
last=\${!#}
[[ \$last == *state-mode.txt ]] || exit 0
/usr/bin/rm -f -- "\$last"
/bin/ln -s "$victim" "\$last"
SH
chmod +x "$STUBS/mv"
printf 'data\n' | PATH="$STUBS:$PATH" bash -c '
  source "$1"; state_write "$2"
' _ "$ROOT/bin/common.sh" "$STATE/state-mode.txt"
check 'state_write не меняет режим чужого файла после подмены' \
  eq "$(stat -c %a "$victim")" 644
check 'state_write оставил symlink без записи в цель' \
  test -L "$STATE/state-mode.txt"
rm -f "$STUBS/mv"

# --- install: не-object managed.json не должен чистить живые бэкапы ---
# `to_entries[]?` на [] отдаёт пустоту с rc=0: refs пуст, и все старые бэкапы
# удалялись, после чего uninstall отказывался восстанавливать тему.
"$BIN/install" >/dev/null 2>&1 || exit 1
printf '[]\n' >"$STATE/managed.json"
old_backup=$STATE/backups/old-palette.toml
printf 'ORIGINAL-PALETTE\n' >"$old_backup"
touch -d '10 days ago' "$old_backup"
"$BIN/install" --ensure >/dev/null 2>&1 || true
check 'install не чистит бэкапы при не-object managed.json' test -f "$old_backup"
check 'install сохранил managed.json при не-object' \
  eq "$(cat "$STATE/managed.json")" '[]'
# Дальше тестам нужен валидный state: sync намеренно отказывается работать с
# не-object managed.json (jq has() на массиве падает) — это safety-fail, а не
# баг. Возвращаем пустой объект перед продолжением.
printf '{}\n' >"$STATE/managed.json"

# --- install: \n в basename бэкапа не должен удалять живой файл ---
# refs был построчным `jq -r | grep -qxF`. Подменённый managed.json с `\n` в
# имени давал basename из двух строк, grep не находил совпадения, и живой
# (>7 дней) бэкап удалялся — uninstall не смог бы восстановить тему.
"$BIN/install" >/dev/null 2>&1 || exit 1
nl_name=$(printf 'foo\nbar.toml')
nl_file="$STATE/backups/$nl_name"
printf 'LIVE-PALETTE\n' >"$nl_file"
touch -d '10 days ago' "$nl_file"
jq -n --arg b "$STATE/backups/$nl_name" \
  '{"wallpaper-glass":{backup:$b,hash:"",image:"",backup_kind:"user"}}' \
  >"$STATE/managed.json"
"$BIN/install" --ensure >/dev/null 2>&1 || true
check 'install сохраняет живой бэкап с \n в имени' test -f "$nl_file"
check 'install не меняет managed.json с \n' \
  eq "$(jq -r '."wallpaper-glass".backup' "$STATE/managed.json")" \
     "$STATE/backups/$nl_name"
printf '{}\n' >"$STATE/managed.json"
rm -f -- "$nl_file"

# --- uninstall: enabled=false + недоступный shell.json не снимает палитру ---
"$BIN/install" >/dev/null 2>&1 || exit 1
printf 'KEEP-PALETTE\n' >"$THEMES/wallpaper-glass/colors.toml"
cp "$THEMES/wallpaper-glass/colors.toml" "$STATE/backups/keep.toml"
jq -n --arg b "$STATE/backups/keep.toml" \
  '{"wallpaper-glass":{backup:$b,hash:"",image:"",backup_kind:"user"}}' >"$STATE/managed.json"
cat >"$STUBS/omarchy-shell" <<'SH'
#!/bin/sh
printf '[{"id":"io.github.kichcloud.omarchy-accent","enabled":false}]\n'
SH
chmod +x "$STUBS/omarchy-shell"
rm -f "$HOME_DIR/.config/omarchy/shell.json"
set +e
"$STATE/uninstall.sh" --on-unload >/dev/null 2>&1
rc=$?
set -e
check 'uninstall при недоступном shell.json не меняет палитру' \
  grep -q 'KEEP-PALETTE' "$THEMES/wallpaper-glass/colors.toml"
check 'uninstall при недоступном shell.json сохраняет state' \
  bash -c 'test "$1" -eq 0 && test -d "$2"' _ "$rc" "$STATE"
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
write_omarchy_shell_stub

# --- кэш с пустой палитрой invalidation'ится, а не ломает sync ---
"$BIN/install" >/dev/null 2>&1 || exit 1
rm -f "$STATE/sources.json"
"$BIN/wallpaper-colors" sources >/dev/null 2>&1 || exit 1
jq '.palettes[0] = ""' "$STATE/sources.json" >"$TMP/empty-palette.json"
mv "$TMP/empty-palette.json" "$STATE/sources.json"
set +e
"$BIN/wallpaper-colors" sync >/dev/null 2>&1
rc=$?
set -e
check 'sync с пустой палитрой в кэше не падает' test "$rc" -eq 0
check 'пустая палитра пересобрана' \
  jq -e '.palettes[0] | length > 0' "$STATE/sources.json" >/dev/null

# --- потеря managed + смена обоев: старая генерация не становится «user» ---
# Ветка «палитра отличается» ставила origin=2 даже когда colors.toml оставался
# нетронутой генерацией от прошлых обоев. reset/uninstall возвращали её вместо
# стока. Хэш применённой палитры хранится отдельно от managed.json и позволяет
# отличить генерацию от ручной правки (последняя обязана остаться user).
STOCK_DIR=$TMP/share/omarchy/themes/wallpaper-glass
mkdir -p "$STOCK_DIR"
printf 'stock palette\naccent = "#7fbbb3"\n' >"$STOCK_DIR/colors.toml"
OMARCHY_PATH=$TMP/share/omarchy
export OMARCHY_PATH
"$BIN/install" >/dev/null 2>&1 || exit 1
rm -f "$STATE/off"
# Палитра уже на месте: хэш применённой генерации всё равно должен быть
# записан, иначе последующая потеря managed + смена палитры снова дадут user.
"$BIN/wallpaper-colors" sync >/dev/null 2>&1
check 'неизменная палитра фиксирует хэш генерации' \
  test -s "$STATE/applied-palette-hash"
"$BIN/wallpaper-colors" mode dark >/dev/null 2>&1
# colors.toml — нетронутая генерация от предыдущего режима; managed утерян.
# Меняем режим на light: новая палитра отличается от текущего файла, но хэш
# последней применённой палитры совпадает с ним → это генерация, не правка.
printf '{}\n' >"$STATE/managed.json"
"$BIN/wallpaper-colors" mode light >/dev/null 2>&1
check 'потеря managed при смене палитры помечается stock' \
  eq "$(jq -r '."wallpaper-glass".backup_kind' "$STATE/managed.json")" stock
"$BIN/wallpaper-colors" reset >/dev/null 2>&1
check 'reset после потери managed возвращает сток' \
  grep -q 'stock palette' "$THEMES/wallpaper-glass/colors.toml"
# Ручная правка accent после потери managed остаётся пользовательской.
rm -f "$STATE/off"
"$BIN/wallpaper-colors" sync >/dev/null 2>&1
cp "$THEMES/wallpaper-glass/colors.toml" "$TMP/hand-edited.toml"
sed 's/^accent = .*/accent = "#123456"/' "$TMP/hand-edited.toml" \
  >"$THEMES/wallpaper-glass/colors.toml"
printf '{}\n' >"$STATE/managed.json"
"$BIN/wallpaper-colors" sync >/dev/null 2>&1
check 'ручная правка после потери managed остаётся user' \
  eq "$(jq -r '."wallpaper-glass".backup_kind' "$STATE/managed.json")" user
unset OMARCHY_PATH

# --- sources: симлинк last-error не должен утекать в панель ---
"$BIN/install" >/dev/null 2>&1 || exit 1
printf 'harmless\nTOPSECRET-LASTERROR\n' >"$TMP/error-target"
rm -f "$STATE/last-error"; ln -s "$TMP/error-target" "$STATE/last-error"
"$BIN/wallpaper-colors" sources >"$TMP/sources-symlink.json" 2>/dev/null || true
check 'sources не читает last-error по симлинку' \
  bash -c '! grep -q TOPSECRET-LASTERROR "$1"' _ "$TMP/sources-symlink.json"
rm -f "$STATE/last-error"

# --- fail/log_error: ESC из внешнего имени темы не попадает в панель ---
orig_theme_name=$(cat "$CUR/theme.name")
printf 'evil\033[31mtheme\n' >"$CUR/theme.name"
set +e
err=$("$BIN/wallpaper-colors" sync 2>&1 >/dev/null)
rc=$?
set -e
printf '%s\n' "$err" >"$TMP/esc.err"
check 'имя темы с ESC отклоняется' test "$rc" -ne 0
check 'ESC-байты не уходят в stderr' \
  bash -c '! grep -q "$(printf "\033")" "$1"' _ "$TMP/esc.err"
check 'ESC-байты не попадают в last-error' \
  bash -c '! grep -q "$(printf "\033")" "$1"' _ "$STATE/last-error"
printf '%s\n' "$orig_theme_name" >"$CUR/theme.name"

# --- lock-fd: фоновый потомок omarchy не удерживает state-lock ---
# exec 9<> без CLOEXEC передаёт fd в `sleep &` внутри `omarchy theme set`:
# после выхода CLI uninstall висел бы на flock -w 30.
cat >"$STUBS/omarchy" <<SH
#!/bin/sh
if [ "\$1" = theme ] && [ "\$2" = set ]; then
  sleep 60 &
  echo \$! >"$TMP/bg.pid"
  exit 0
fi
exit 0
SH
chmod +x "$STUBS/omarchy"
"$BIN/wallpaper-colors" pick 0 >/dev/null 2>&1 || true
sleep 0.3
check 'state-lock не унаследован фоновым потомком' \
  flock -n "$STATE/lock" -c 'exit 0'
bg=$(cat "$TMP/bg.pid" 2>/dev/null || true)
[[ -n $bg ]] && kill "$bg" 2>/dev/null || true
write_omarchy_shell_stub

report
