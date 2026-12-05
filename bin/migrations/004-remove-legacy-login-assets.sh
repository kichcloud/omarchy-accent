#!/usr/bin/env bash
# Старые версии клали unlock.png / preview-unlock.png в оверлей темы.
# Текущая цепочка theme set записывает цвета логина сама, эти файлы никем не
# читаются — убираем их при обновлении.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/bin/common.sh"

for theme in "$THEMES_DIR"/*; do
  [[ -d $theme && ! -L $theme ]] || continue
  for name in unlock.png preview-unlock.png; do
    if [[ -e $theme/$name || -L $theme/$name ]]; then
      rm -f -- "$theme/$name"
    fi
  done
done
