#!/usr/bin/env bash
# Видео-обои: кадр для matugen, кэш, смена видео, отказ от симлинков и ошибки.
# Ни один тест не трогает реальный HOME и системные команды.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
setup_home

"$BIN/install" >/dev/null 2>&1 || { echo "install failed"; exit 1; }

VIDEO=$CUR/clip.mp4
printf 'fake video payload\n' >"$VIDEO"
ln -nsf "$VIDEO" "$CUR/background"

THUMB_LOG=$TMP/thumb.log
: >"$THUMB_LOG"
write_thumb_stub() {
  cat >"$STUBS/ffmpegthumbnailer" <<SH
#!/bin/sh
echo "ffmpegthumbnailer \$*" >>"$THUMB_LOG"
for arg in "\$@"; do
  case "\$arg" in
    *.png) printf 'FRAME' >"\$arg" ;;
  esac
done
SH
  chmod +x "$STUBS/ffmpegthumbnailer"
}
write_thumb_stub

# Кадров может быть несколько (по одному на каждое видео). `find | head -1`
# зависит от порядка записей в каталоге и в CI брал устаревший кадр — отсюда
# нестабильные падения. Берём тот кадр, который реально скормили matugen.
frame_path() {
  grep -F "image $STATE/frames/" "$TMP/matugen.log" 2>/dev/null \
    | tail -1 | awk '{print $2}'
}

sources=$($BIN/wallpaper-colors sources)
check 'видео: sources возвращает палитру' \
  jq -e '(.colors | length) == 2 and .theme == "wallpaper-glass"' <<<"$sources" >/dev/null
check 'видео остаётся ключом кэша и picks' eq "$(jq -r .image <<<"$sources")" "$VIDEO"
check 'кадр извлечён один раз' eq "$(wc -l <"$THUMB_LOG")" 1
frame=$(frame_path)
check 'кадр сохранён в state' test -n "$frame"
check 'matugen получил кадр, а не mp4' grep -qF "image $frame " "$TMP/matugen.log"
check 'ошибок нет' test ! -e "$STATE/last-error"

# --- кэш: кадр и палитры не пересчитываются при каждом опросе ---
: >"$THUMB_LOG"
: >"$TMP/matugen.log"
$BIN/wallpaper-colors sources >/dev/null
check 'повторный sources не вызывает ffmpegthumbnailer' test ! -s "$THUMB_LOG"
check 'повторный sources не вызывает matugen' test ! -s "$TMP/matugen.log"

# --- смена видео (симлинк на другой файл) меняет кадр ---
VIDEO2=$CUR/other.mp4
printf 'second video payload\n' >"$VIDEO2"
ln -nsf "$VIDEO2" "$CUR/background"
: >"$THUMB_LOG"
sources=$($BIN/wallpaper-colors sources)
check 'новое видео: номер кадра сменился' test "$(frame_path)" != "$frame"
check 'новое видео: кадр извлечён заново' eq "$(wc -l <"$THUMB_LOG")" 1
check 'новое видео: sources ключ updated' eq "$(jq -r .image <<<"$sources")" "$VIDEO2"

# --- симлинк вместо кэшированного кадра отклоняется ---
rm -f "$STATE/sources.json"
frame=$(frame_path)
victim=$TMP/victim.png
printf 'victim\n' >"$victim"
rm -f -- "$frame"
ln -s "$victim" "$frame"
: >"$THUMB_LOG"
$BIN/wallpaper-colors sources >/dev/null
check 'симлинк кадра не перезаписал чужой файл' eq "$(cat "$victim")" victim
check 'кадр по симлинку пересоздан как обычный файл' \
  test -f "$frame" -a ! -L "$frame"
check 'пересоздание кадра вызвало конвертер' eq "$(wc -l <"$THUMB_LOG")" 1

# --- расширение проверяется без учёта регистра ---
VIDEO3=$CUR/UPPER.MP4
printf 'upper video\n' >"$VIDEO3"
ln -nsf "$VIDEO3" "$CUR/background"
: >"$THUMB_LOG"
$BIN/wallpaper-colors sources >/dev/null
check '.MP4 тоже считается видео' eq "$(wc -l <"$THUMB_LOG")" 1

# --- обычное изображение не требует конвертера ---
ln -nsf "$CUR/bg.jpg" "$CUR/background"
: >"$THUMB_LOG"
sources=$($BIN/wallpaper-colors sources)
check 'изображение работает без ffmpegthumbnailer' test ! -s "$THUMB_LOG"
check 'изображение: matugen видит сам файл обоев' \
  grep -qF "image $CUR/bg.jpg " "$TMP/matugen.log"

# --- смена режима при кэше источников и старом matugen без `color` ---
ln -nsf "$VIDEO" "$CUR/background"
rm -f "$STATE/sources.json" "$STATE/mode"
export MATUGEN_FAIL_COLOR=1
$BIN/wallpaper-colors sources >/dev/null
: >"$TMP/matugen.log"
$BIN/wallpaper-colors mode dark >/dev/null
no_empty_image() { ! grep -qE '^image +--' "$TMP/matugen.log"; }
check 'фолбэку matugen передан кадр, а не пустой путь' no_empty_image
unset MATUGEN_FAIL_COLOR
rm -f "$STATE/mode"

# --- рабочий matugen color при кэше источников не требует конвертера ---
ln -nsf "$VIDEO" "$CUR/background"
rm -f "$STATE/sources.json" "$STATE/mode" "$STATE/frames"/*.png
$BIN/wallpaper-colors sources >/dev/null
rm -f "$STATE/frames"/*.png
cat >"$STUBS/ffmpegthumbnailer" <<'SH'
#!/bin/sh
exit 1
SH
chmod +x "$STUBS/ffmpegthumbnailer"
rc=0
$BIN/wallpaper-colors mode dark >/dev/null 2>&1 || rc=$?
check 'смена режима не требует кадр при рабочем matugen color' eq "$rc" 0
rm -f "$STATE/mode"
write_thumb_stub

# --- отсутствие конвертера: понятная ошибка без спама в last-error ---
ln -nsf "$VIDEO" "$CUR/background"
rm -f "$STATE/sources.json" "$STATE/last-error" "$STATE/frames"/*.png
cat >"$STUBS/ffmpegthumbnailer" <<'SH'
#!/bin/sh
exit 1
SH
cat >"$STUBS/ffmpeg" <<'SH'
#!/bin/sh
exit 1
SH
chmod +x "$STUBS/ffmpegthumbnailer" "$STUBS/ffmpeg"
rc=0
"$BIN/wallpaper-colors" sources >/dev/null 2>&1 || rc=$?
check 'без конвертера команда падает' eq "$rc" 1
check 'причина ошибки записана' \
  grep -qF 'could not extract a frame from the video wallpaper' "$STATE/last-error"
before=$(wc -l <"$STATE/last-error")
"$BIN/wallpaper-colors" sources >/dev/null 2>&1 || true
check 'одинаковая ошибка не дублируется' eq "$(wc -l <"$STATE/last-error")" "$before"

write_thumb_stub
rm -f "$STUBS/ffmpeg"

# --- перезапись видео в ту же секунду: кадр не должен остаться старым ---
ln -nsf "$VIDEO" "$CUR/background"
rm -f "$STATE/sources.json" "$STATE/frames"/*.png
printf 'AAAAAAAAAA\n' >"$VIDEO"
touch -d '@1577836800.111111111' "$VIDEO"
cat >"$STUBS/ffmpegthumbnailer" <<'SH'
#!/bin/sh
while [ $# -gt 0 ]; do
  case "$1" in
    -i) video=$2; shift 2 ;;
    -o) out=$2; shift 2 ;;
    *) shift ;;
  esac
done
printf 'FRAME:%s\n' "$(head -c1 "$video")" >"$out"
SH
chmod +x "$STUBS/ffmpegthumbnailer"
$BIN/wallpaper-colors sources >/dev/null
printf 'BBBBBBBBBB\n' >"$VIDEO"
touch -d '@1577836800.222222222' "$VIDEO"   # тот же %Y, другой %y
: >"$TMP/matugen.log"
$BIN/wallpaper-colors sources >/dev/null
used=$(grep -o "image $STATE/frames/[^ ]*png" "$TMP/matugen.log" | head -1 | cut -d' ' -f2)
check 'перезапись видео в ту же секунду меняет кадр' \
  bash -c 'test -n "$1" && grep -q "FRAME:B" "$1"' _ "$used"

write_thumb_stub
rm -f "$STUBS/ffmpeg"

# --- кэш кадров не растёт бесконечно при смене видеообоев ---
ln -nsf "$VIDEO" "$CUR/background"
rm -f "$STATE/sources.json" "$STATE/frames"/*.png
for i in $(seq 1 12); do
  printf 'V%s payload\n' "$i" >"$VIDEO"
  touch -d "@1577836${i}00.123456789" "$VIDEO"
  rm -f "$STATE/sources.json"
  "$BIN/wallpaper-colors" sources >/dev/null 2>&1 || true
done
count=$(find "$STATE/frames" -maxdepth 1 -type f -name '*.png' | wc -l)
check 'кэш кадров ограничен 8 файлами' test "$count" -le 8
check 'последний кадр на месте' \
  bash -c 'test "$(find "$1" -maxdepth 1 -type f -name "*.png" | wc -l)" -gt 0' \
  _ "$STATE/frames"

report
