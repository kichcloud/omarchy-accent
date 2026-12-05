#!/usr/bin/env bash
# Runtime-проверка recovery после исчерпания ретраев install.
# Старый код сбрасывал счётчик по activity, но не перезаводил таймер и к тому же
# проверял root.installed раньше вызова noteActivity — после 6-й неудачи плагин
# оставался мёртвым до перезапуска shell, даже если зависимость доставили.
# Проверяются оба сигнала: смена темы и смена обоев через ln -nsf.
# Таймеры ускоряются только в копии QML, исходники не трогаются.
set -uo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# setup_home() не вызывается, поэтому её trap не установлен — убираем TMP сами,
# в том числе при пропуске теста без установленного quickshell.
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$RUNTIME"

if ! command -v quickshell >/dev/null 2>&1; then
  echo "SKIP: quickshell is not installed; retry recovery test skipped"
  exit 0
fi

run_case() {
  local event=$1 case_dir=$TMP/retry-$1 late=0
  [[ $event == late ]] && late=1
  mkdir -p "$case_dir/bin" "$case_dir/home/.local/state/omarchy/current"
  cp "$ROOT/Service.qml" "$case_dir/Service.qml"
  cp "$ROOT/PathUtil.js" "$case_dir/"

  # Ускоряем только копию: реальные задержки 10–60 с сделали бы тест минутым.
  sed -i \
    -e 's/interval: 10000$/interval: 60/' \
    -e 's/Math.min(60000, 10000 \* Math.pow(2, root.retries - 1))/Math.min(180, 60 * Math.pow(2, root.retries - 1))/' \
    -e 's/retryTimer.interval = 10000/retryTimer.interval = 60/' \
    -e 's/installWatchdog.interval = 2000/installWatchdog.interval = 100/' \
    -e 's/installWatchdog.interval = root.cliBudget \* 1000/installWatchdog.interval = 600/' \
    -e 's/syncWatchdog.interval = 2000/syncWatchdog.interval = 100/' \
    -e 's/syncWatchdog.interval = root.cliBudget \* 1000/syncWatchdog.interval = 600/' \
    -e 's/interval: 150$/interval: 30/' \
    -e 's/interval: 2000$/interval: 200/' \
    "$case_dir/Service.qml"
  check "$event: таймеры ускорены в копии" grep -q 'interval: 60' "$case_dir/Service.qml"

  local cur=$case_dir/home/.local/state/omarchy/current
  # Без applied-theme themeCheckTimer примет стартовую тему за смену
  # пользователем и сбросит backoff — ретрай №7 запустится сам, и тест
  # «восстановления после исчерпания» станет ложноположительным.
  local st=$case_dir/home/.local/state/omarchy/io.github.kichcloud.omarchy-accent
  mkdir -p "$st"
  printf 'wallpaper-glass\n' >"$st/applied-theme"
  printf 'wallpaper-glass\n' >"$cur/theme.name"
  printf 'bg one\n' >"$cur/bg1.jpg"
  printf 'bg two, different size\n' >"$cur/bg2.jpg"
  ln -s "$cur/bg1.jpg" "$cur/background"

  # Семь стартовых вызовов проваливаются (6 ретраев исчерпаны). В обычных
  # кейсах сигнал приходит на 7-м — во время install. В кейсе `late` событие
  # приходит уже после того, как все ретраи исчерпаны и процессов нет: это
  # и есть настоящий recovery, который старый тест не проверял.
  cat >"$case_dir/bin/install" <<SH
#!/bin/bash
n=\$(cat "$case_dir/count" 2>/dev/null || echo 0)
n=\$((n + 1)); echo "\$n" >"$case_dir/count"
echo "INSTALL \$n" >>"$case_dir/log"
if (( n == 7 )) && (( $late == 0 )); then
  if [[ $event == theme ]]; then
    printf 'other-theme\n' >"$cur/theme.name"
  else
    ln -nsf "$cur/bg2.jpg" "$cur/background"
  fi
fi
(( n >= 8 )) && exit 0
exit 1
SH
  cat >"$case_dir/bin/wallpaper-colors" <<SH
#!/bin/bash
echo "SYNC" >>"$case_dir/log"
exit 0
SH
  chmod +x "$case_dir/bin/install" "$case_dir/bin/wallpaper-colors"

  local injector=
  if (( late )); then
    # Все 6 ретраев с ускоренными интервалами укладываются примерно в 1 с.
    # Инъекция на 3-ю секунду гарантированно приходит при остановленном таймере
    # и без процессов в полёте — тогда срабатывает noteActivity().
    ( sleep 3; printf 'other-theme\n' >"$cur/theme.name" ) &
    injector=$!
  fi

  HOME="$case_dir/home" XDG_RUNTIME_DIR="$RUNTIME" QT_QPA_PLATFORM=offscreen timeout 10 \
    quickshell -p "$case_dir/Service.qml" --no-color >"$case_dir/out" 2>&1 || true
  [[ -n $injector ]] && kill "$injector" 2>/dev/null || true
  wait "$injector" 2>/dev/null || true

  local what='install вызван снова после сигнала'
  (( late )) && what='install вызван после исчерпания всех ретраев'
  check "$event: $what" grep -q '^INSTALL 8$' "$case_dir/log"
  check "$event: нет ошибок QML" \
    bash -c '! grep -qE "TypeError|Failed to load|ERROR: @shell" "$1"' _ "$case_dir/out"
}

run_case theme
run_case wallpaper
run_case late
report
