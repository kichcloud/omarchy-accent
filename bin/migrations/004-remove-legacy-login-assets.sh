#!/usr/bin/env bash
# Старые версии клали unlock.png / preview-unlock.png в оверлей темы.
# Текущая цепочка theme set записывает цвета логина сама, эти файлы никем не
# читаются — убираем их при обновлении.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/bin/common.sh"

# Чистим только файлы, принадлежность которых доказана: старый managed.json
# хранил sha256 сгенерированного ассета в [<тема>].assets[<имя>].hash.
# Простое вхождение темы в managed.json ничего не доказывает — под таким
# именем могла лежать оригинальная графика пользователя. Если запись
# потеряна, файлы остаются: они больше никем не читаются и удалять их
# без доказательства владельца небезопасно.
managed=$STATE_DIR/managed.json
managed_ok=0
if [[ -f $managed && ! -L $managed ]] && command -v jq >/dev/null 2>&1 &&
   command -v sha256sum >/dev/null 2>&1; then
  jq -e 'type == "object"' "$managed" >/dev/null 2>&1 && managed_ok=1
fi
(( managed_ok )) || exit 0

for theme in "$THEMES_DIR"/*; do
  [[ -d $theme && ! -L $theme ]] || continue
  theme_name=${theme##*/}
  jq -e --arg t "$theme_name" 'has($t)' "$managed" >/dev/null 2>&1 || continue
  for name in unlock.png preview-unlock.png; do
    target=$theme/$name
    [[ -e $target || -L $target ]] || continue
    recorded=$(jq -r --arg t "$theme_name" --arg n "$name" \
      '.[$t].assets[$n].hash // ""' "$managed" 2>/dev/null) || continue
    [[ -n $recorded ]] || continue
    actual=$(sha256sum -- "$target" 2>/dev/null) || continue
    [[ ${actual%% *} == "$recorded" ]] || continue
    rm -f -- "$target"
  done
done
