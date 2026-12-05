#!/usr/bin/env bash
# 2.x писал маркер владения первой строкой colors.toml. Убираем его, чтобы
# файл снова стал обычным colors.toml, а владение хранилось в managed.json.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/bin/common.sh"

OLD_MARKER='# Written by the Wallpaper Colors plugin. Choose Theme default in its bar popup to remove it.'

for theme in "$THEMES_DIR"/*; do
  # Симлинк каталога темы увёл бы mktemp/mv за пределы оверлея — такой же
  # guard, как в миграции 004 и в основном коде плагина.
  [[ -d $theme && ! -L $theme ]] || continue
  file=$theme/colors.toml
  # -f разыменовывает симлинк: чтение ушло бы за пределы оверлея.
  [[ -f $file && ! -L $file ]] || continue
  IFS= read -r first <"$file" || true
  [[ $first == "$OLD_MARKER" ]] || continue
  tmp=$(mktemp "$theme/.colors.migrate.XXXXXX")
  if tail -n +2 "$file" >"$tmp"; then
    mv -f "$tmp" "$file"
  else
    rm -f "$tmp"
    exit 1
  fi
done
