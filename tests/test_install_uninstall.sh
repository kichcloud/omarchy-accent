#!/usr/bin/env bash
# Полный жизненный цикл: install → повторный install → uninstall.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
setup_home

ORIGINAL_SHELL_JSON=$(file "$HOME_DIR/.config/omarchy/shell.json")
ORIGINAL_SHELL_TOML=$(file "$HOME_DIR/.config/omarchy/shell.toml")
ORIGINAL_HYPR=$(file "$HOME_DIR/.config/hypr/hyprland.lua")

"$BIN/install" >/dev/null 2>&1 || { echo "install failed"; exit 1; }

check 'theme-set хук не нужен' test ! -e "$HOME_DIR/.config/omarchy/hooks/theme-set.d/io.github.kichcloud.omarchy-accent"
check 'uninstall скопирован в state' test -x "$STATE/uninstall.sh"
check 'colors.toml сгенерирован' grep -q '^accent' "$THEMES/wallpaper-glass/colors.toml"
check 'ошибок установки нет' test ! -e "$STATE/last-error"
check 'shell.json не тронут' eq "$(file "$HOME_DIR/.config/omarchy/shell.json")" "$ORIGINAL_SHELL_JSON"
check 'shell.toml не тронут' eq "$(file "$HOME_DIR/.config/omarchy/shell.toml")" "$ORIGINAL_SHELL_TOML"
check 'hyprland.lua не тронут' eq "$(file "$HOME_DIR/.config/hypr/hyprland.lua")" "$ORIGINAL_HYPR"
check 'нет cursor-темы' test ! -e "$HOME_DIR/.local/share/icons/Omarchy-Accent"
check 'нет xsettings-состояния' test ! -e "$STATE/xsettings.pid"
check 'нет Discord/Glass-ассетов' test ! -e "$ROOT/assets"
check 'schema-version записан' eq "$(file "$STATE/schema-version")" 4
check 'маркер plugin-id записан' \
  eq "$(file "$STATE/plugin-id")" 'io.github.kichcloud.omarchy-accent'

"$BIN/install" --ensure >/dev/null 2>&1
check 'install --ensure не создаёт хук' test ! -e "$HOME_DIR/.config/omarchy/hooks/theme-set.d/io.github.kichcloud.omarchy-accent"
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
sha256sum "$STATE/uninstall.sh" | cut -d' ' -f1 >"$STATE/uninstall.sha256"

# --- выгрузка сервиса: гейт по ответу shell, а не только по каталогу ---
# Omarchy не поддерживает хуки удаления. При `remove` каталог исчезает, при
# `disable` остаётся, но shell отвечает и говорит enabled=false; при выходе из
# сессии shell не отвечает. Все три случая должны вести себя по-разному.

# Плагин включён (shell отвечает enabled=true, каталог на месте) → не трогаем.
"$STATE/uninstall.sh" --on-unload
check 'unload при установленном плагине сохраняет тему' grep -q '^accent' "$THEMES/wallpaper-glass/colors.toml"
check 'unload при установленном плагине сохраняет state' test -d "$STATE"

# Сессия завершается, IPC недоступен → тоже ничего не меняем.
OMARCHY_SHELL_DOWN=1 "$STATE/uninstall.sh" --on-unload
check 'unload без оболочки сохраняет state' test -d "$STATE"
check 'unload без оболочки сохраняет тему' grep -q '^accent' "$THEMES/wallpaper-glass/colors.toml"

# Плагин удалён: каталога нет, как после `omarchy plugin remove`.
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
rm -rf "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
out=$("$STATE/uninstall.sh" --on-unload 2>&1)
check 'unload после удаления возвращает тему' grep -q 'original theme palette' "$THEMES/wallpaper-glass/colors.toml"
check 'unload после удаления удаляет state' test ! -d "$STATE"
check 'unload после удаления молчит' eq "$out" ""
mkdir -p "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"

printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall failed"; exit 1; }

# `omarchy plugin disable`: каталог остаётся, но shell уже не считает виджет
# включённым. Раньше палитра оставалась навсегда — теперь сбрасывается.
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
out=$("$STATE/uninstall.sh" --on-unload 2>&1)
check 'unload при disable возвращает тему' grep -q 'original theme palette' "$THEMES/wallpaper-glass/colors.toml"
check 'unload при disable удаляет state' test ! -d "$STATE"
check 'unload при disable молчит' eq "$out" ""
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
mkdir -p "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall after disable failed"; exit 1; }

# Disable, но IPC уже недоступен (например, тяжёлый shell): решение принимаем
# по shell.json, а не по 5-секундному ответу. Каталог ещё на месте.
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
out=$(OMARCHY_SHELL_DOWN=1 "$STATE/uninstall.sh" --on-unload 2>&1)
check 'disable без ответа shell возвращает тему' \
  grep -q 'original theme palette' "$THEMES/wallpaper-glass/colors.toml"
check 'disable без ответа shell удаляет state' test ! -d "$STATE"
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
mkdir -p "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall after silent disable failed"; exit 1; }

# Виджет убран из бара, но запись в plugins[] осталась: сервис всё ещё
# загружен, поэтому при выгрузке тему откатывать нельзя.
printf '{"bar":{"layout":{"right":[]}},"plugins":[{"id":"io.github.kichcloud.omarchy-accent"}]}\n' >"$HOME_DIR/.config/omarchy/shell.json"
"$STATE/uninstall.sh" --on-unload
check 'unload с plugins[] сохраняет тему' grep -q '^accent' "$THEMES/wallpaper-glass/colors.toml"
check 'unload с plugins[] сохраняет state' test -d "$STATE"
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"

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

# Перенос каталога state (смена id плагина): managed.json всё ещё ссылается на
# старый абсолютный путь, но файл лежит в новом state/backups под тем же именем.
cp "$STATE/managed.json" "$TMP/managed.json"
backup_name=$(jq -r '."wallpaper-glass".backup | split("/") | last' "$STATE/managed.json")
jq --arg p "$TMP/old-state/backups/$backup_name" \
  '."wallpaper-glass".backup = $p' "$STATE/managed.json" >"$TMP/managed.moved.json"
mv "$TMP/managed.moved.json" "$STATE/managed.json"
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
rm -rf "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
out=$("$STATE/uninstall.sh" --on-unload 2>&1)
check 'unload после переноса state не падает' eq "$out" ""
check 'unload после переноса возвращает тему' grep -q 'original theme palette' "$THEMES/wallpaper-glass/colors.toml"
check 'unload после переноса удаляет state' test ! -d "$STATE"
printf '%s\n' "$ORIGINAL_SHELL_JSON" >"$HOME_DIR/.config/omarchy/shell.json"
mkdir -p "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall after state move failed"; exit 1; }

# Запись о теме без исходного colors.toml: пустой backup не должен сдвигать
# поля при разборе managed.json (таб — пробельный символ IFS).
jq '."empty-theme" = {backup: "", hash: "", image: ""}' "$STATE/managed.json" >"$TMP/managed.empty.json"
mv "$TMP/managed.empty.json" "$STATE/managed.json"
set +e
out=$("$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall не падает на записи без бэкапа' eq "$rc" 0
check 'uninstall не ищет несуществующий бэкап' eq "$(grep -c 'backup.*missing' <<<"$out" || true)" 0

check 'хук не появился после uninstall' test ! -e "$HOME_DIR/.config/omarchy/hooks/theme-set.d/io.github.kichcloud.omarchy-accent"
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

# --- безопасность: каталог состояния не должен прийти из окружения ---
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for safety test failed"; exit 1; }
printf 'do-not-delete\n' >"$HOME_DIR/.sentinel"
set +e
out=$(STATE_DIR="$HOME_DIR" OMARCHY_ACCENT_STATE_DIR="$HOME_DIR" \
  "$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall отказывается от чужого каталога' test "$rc" -ne 0
check 'чужой каталог не удалён' test -f "$HOME_DIR/.sentinel"
check 'state сохранён при отказе' test -d "$STATE"
check 'отказ виден в сообщении' grep -q 'unexpected state directory' <<<"$out"

mv "$STATE/install-version" "$TMP/install-version.keep"
set +e
out=$("$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall отказывается без маркера' test "$rc" -ne 0
check 'state без маркера сохранён' test -d "$STATE"
check 'причина записана в last-error' grep -q 'marker' "$STATE/last-error"
mv "$TMP/install-version.keep" "$STATE/install-version"

out=$(OMARCHY_ACCENT_STATE_DIR="$STATE" "$STATE/uninstall.sh" 2>&1)
check 'свой каталог через переменную очищается' test ! -d "$STATE"
check 'свой каталог через переменную не пишет ошибку' \
  bash -c '! grep -qiE "refusing|marker|missing" <<<"$1"' _ "$out"
rm -f "$HOME_DIR/.sentinel"

# --- возврат к стоковой теме ---
# Бэкап от предыдущей генерации: та же палитра, но зелёный accent. Такой
# бэкап — не оригинальная тема: при uninstall берём стоковую тему и логин.
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for stock test failed"; exit 1; }
STOCK=$TMP/share/omarchy/themes/wallpaper-glass
mkdir -p "$STOCK"
printf 'stock palette\naccent = "#7fbbb3"\n' >"$STOCK/colors.toml"

dirty=$(mktemp "$STATE/backups/wallpaper-glass.dirty.XXXXXX.toml")
grep -v '^[[:space:]]*accent[[:space:]]*=' "$THEMES/wallpaper-glass/colors.toml" >"$dirty"
printf 'accent = "#00FF00"\n' >>"$dirty"
jq --arg b "$dirty" '."wallpaper-glass".backup = $b | ."wallpaper-glass".backup_kind = "stock"' \
  "$STATE/managed.json" >"$TMP/managed.dirty.json"
mv "$TMP/managed.dirty.json" "$STATE/managed.json"

printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
rm -rf "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
: >"$LOG"
OMARCHY_PATH="$TMP/share/omarchy" "$STATE/uninstall.sh" --on-unload >/dev/null 2>&1
check 'uninstall вернул стоковую палитру' grep -q 'stock palette' "$THEMES/wallpaper-glass/colors.toml"
check 'uninstall убрал зелёный акцент' eq "$(grep -c '#00FF00' "$THEMES/wallpaper-glass/colors.toml" || true)" 0
check 'uninstall применил тему' grep -q 'omarchy theme set wallpaper-glass' "$LOG"
check 'uninstall не запускает пересборку логина' \
  bash -c '! grep -q "floating-terminal" "$1"' _ "$LOG"

# --- безопасность: ожидаемый state — симлинк на каталог другого плагина ---
# Старый код каноникализовал и ожидаемый, и переданный пути через realpath -m,
# после чего канонический путь становился STATE. Симлинк на чей-то state со
# своим install-version проходил проверку, и rm -rf удалял чужой каталог.
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for symlink test failed"; exit 1; }
VICTIM=$HOME_DIR/.local/state/omarchy/other-plugin
mkdir -p "$VICTIM"
printf 'victim sentinel\n' >"$VICTIM/sentinel"
printf '5.5.0\n' >"$VICTIM/install-version"
printf 'io.github.kichcloud.omarchy-accent\n' >"$VICTIM/plugin-id"
cp "$STATE/uninstall.sh" "$VICTIM/uninstall.sh"
rm -rf "$STATE"
ln -s "$VICTIM" "$STATE"
set +e
out=$(bash "$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall отвергает симлинк на чужой state' test "$rc" -ne 0
check 'каталог по симлинку не удалён' test -f "$VICTIM/sentinel"
check 'отказ по симлинку виден' grep -q 'unexpected state directory' <<<"$out"
rm -f "$STATE"
rm -rf "$VICTIM"

# --- безопасность: маркер обязан идентифицировать именно этот плагин ---
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for marker test failed"; exit 1; }
for component in .local state omarchy io.github.kichcloud.omarchy-accent; do
  check "компонент $component не симлинк" test ! -L "$HOME_DIR/$component"
done
printf 'io.github.other.plugin\n' >"$STATE/plugin-id"
set +e
out=$("$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall отвергает маркер другого плагина' test "$rc" -ne 0
check 'state сохранён при чужом маркере' test -d "$STATE"
check 'причина чужого маркера видна' grep -q 'does not belong' <<<"$out"

# Маркер-симлинк на файл с верным содержимым тоже не принимается.
rm -f "$STATE/plugin-id"
printf 'io.github.kichcloud.omarchy-accent\n' >"$TMP/good-marker"
ln -s "$TMP/good-marker" "$STATE/plugin-id"
set +e
out=$("$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall отвергает маркер-симлинк' test "$rc" -ne 0
check 'state сохранён при маркере-симлинке' test -d "$STATE"

rm -f "$STATE/plugin-id"
printf 'io.github.kichcloud.omarchy-accent\n' >"$STATE/plugin-id"
out=$("$STATE/uninstall.sh" 2>&1)
check 'верный маркер позволяет очистку' test ! -d "$STATE"
check 'верный маркер не пишет отказ' \
  bash -c '! grep -qiE "refusing|does not belong" <<<"$1"' _ "$out"

# --- безопасность: симлинки внутри state и валидация имени темы ---
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for state-symlink test failed"; exit 1; }
printf 'uninstall-lock-target\n' >"$TMP/uninstall-lock-target"
rm -f "$STATE/lock"; ln -s "$TMP/uninstall-lock-target" "$STATE/lock"
set +e
out=$(bash "$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall отвергает lock-симлинк' test "$rc" -ne 0
check 'цель lock-симлинка не урезана' grep -q 'uninstall-lock-target' "$TMP/uninstall-lock-target"
rm -f "$STATE/lock"

printf 'uninstall-error-sentinel\n' >"$TMP/uninstall-error-sentinel"
rm -f "$STATE/last-error"; ln -s "$TMP/uninstall-error-sentinel" "$STATE/last-error"
mv "$STATE/install-version" "$TMP/iv.keep"
set +e
out=$(bash "$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall отказывается без маркера' test "$rc" -ne 0
check 'цель last-error при отказе не урезана' grep -q 'uninstall-error-sentinel' "$TMP/uninstall-error-sentinel"
mv "$TMP/iv.keep" "$STATE/install-version"
rm -f "$STATE/last-error"

jq -n '{"bad theme": {backup:"", hash:"", image:""}}' \
  >"$STATE/managed.json"
set +e
out=$(bash "$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall отвергает имя темы с пробелом' test "$rc" -ne 0
check 'отказ по имени темы виден' grep -q 'invalid theme name' <<<"$out"
printf '{}\n' >"$STATE/managed.json"

# Пользовательский оверлей, отличающийся от стока только accent, должен
# вернуться из бэкапа. Старая эвристика считала такой бэкап «мусором плагина»
# и безвозвратно ставила стоковую палитру.
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for backup_kind failed"; exit 1; }
STOCK2=$TMP/share/omarchy/themes/wallpaper-glass
mkdir -p "$STOCK2"
printf 'stock palette\naccent = "#7fbbb3"\n' >"$STOCK2/colors.toml"
userpal=$STATE/backups/user-palette.toml
printf 'user palette\naccent = "#123456"\n' >"$userpal"
cp "$userpal" "$THEMES/wallpaper-glass/colors.toml"
jq --arg b "$userpal" \
  '."wallpaper-glass".backup = $b | ."wallpaper-glass".backup_kind = "user"' \
  "$STATE/managed.json" >"$TMP/managed.kind.json"
mv "$TMP/managed.kind.json" "$STATE/managed.json"
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
rm -rf "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
OMARCHY_PATH="$TMP/share/omarchy" "$STATE/uninstall.sh" --on-unload >/dev/null 2>&1
check 'uninstall сохраняет пользовательскую палитру с другим accent' \
  grep -q 'user palette' "$THEMES/wallpaper-glass/colors.toml"

# --- backup_kind=stock, но стоковый файл исчез: откат к реальному бэкапу ---
mkdir -p "$HOME_DIR/.config/omarchy/plugins/io.github.kichcloud.omarchy-accent"
"$BIN/install" >/dev/null 2>&1 || { echo "reinstall for stock-missing test failed"; exit 1; }
cp "$THEMES/wallpaper-glass/colors.toml" "$STATE/backups/fallback.toml"
# uninstall удаляет state вместе с бэкапом: держим копию для сравнения вне state.
cp "$STATE/backups/fallback.toml" "$TMP/fallback.toml"
rm -rf "$TMP/share/omarchy/themes/wallpaper-glass"
jq --arg b "$STATE/backups/fallback.toml" \
  '."wallpaper-glass" = {backup:$b, hash:"", image:"", backup_kind:"stock"}' \
  "$STATE/managed.json" >"$TMP/managed.stock.json"
mv "$TMP/managed.stock.json" "$STATE/managed.json"
printf '{"bar":{"layout":{"right":[]}}}\n' >"$HOME_DIR/.config/omarchy/shell.json"
set +e
out=$("$STATE/uninstall.sh" 2>&1)
rc=$?
set -e
check 'uninstall при отсутствии стока откатывается к бэкапу' test "$rc" -eq 0
check 'причина отката видна' grep -q 'stock colors.toml is missing' <<<"$out"
check 'colors.toml восстановлен из бэкапа' cmp -s "$THEMES/wallpaper-glass/colors.toml" "$TMP/fallback.toml"
check 'state удалён после отката' test ! -d "$STATE"

report
