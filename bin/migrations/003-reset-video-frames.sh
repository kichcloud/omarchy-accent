#!/usr/bin/env bash
# 5.7.0 кэшировал кадр видеообоев по секундному mtime (%Y) и мог выдать
# устаревший кадр после перезаписи файла в ту же секунду. Ключ теперь использует
# наносекунды (%y), поэтому старые файлы больше не нужны — удаляем их, чтобы
# не тащить мусор в state. sources.json инвалидируется bump'ом cache_schema.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/bin/common.sh"

frames=$STATE_DIR/frames
[[ -d $frames && ! -L $frames ]] || exit 0
for frame in "$frames"/*.png; do
  [[ -f $frame && ! -L $frame ]] || continue
  rm -f -- "$frame"
done
