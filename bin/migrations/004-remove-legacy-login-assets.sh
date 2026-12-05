#!/usr/bin/env bash
# Старые версии клали unlock.png / preview-unlock.png в оверлей темы.
# Текущая цепочка theme set записывает цвета логина сама, эти файлы никем не
# читаются — убираем их при обновлении.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/bin/common.sh"

# Чистим только темы, которые плагин когда-либо управлял. Если managed.json
# потерян, сохраняем прежнее поведение (чистим все оверлеи), чтобы legacy-
# файлы не остались навсегда.
managed=$STATE_DIR/managed.json
managed_ok=0
if [[ -f $managed && ! -L $managed ]] && command -v jq >/dev/null 2>&1; then
  jq -e 'type == "object"' "$managed" >/dev/null 2>&1 && managed_ok=1
fi

for theme in "$THEMES_DIR"/*; do
  [[ -d $theme && ! -L $theme ]] || continue
  if (( managed_ok )); then
    jq -e --arg t "${theme##*/}" 'has($t)' "$managed" >/dev/null 2>&1 || continue
  fi
  for name in unlock.png preview-unlock.png; do
    if [[ -e $theme/$name || -L $theme/$name ]]; then
      rm -f -- "$theme/$name"
    fi
  done
done
