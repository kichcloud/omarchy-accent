#!/usr/bin/env bash
# Runtime-проверка семантики Quickshell, от которой зависит Service.qml:
# FileView.text() НЕ обновляется по fileChanged — нужен reload(), а свежее
# значение приходит только в onLoaded. Статический grep это не ловит.
set -uo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# setup_home() не вызывается, поэтому её trap не установлен — убираем TMP сами,
# в том числе при пропуске теста без установленного quickshell.
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$RUNTIME"

if ! command -v quickshell >/dev/null 2>&1; then
  echo "SKIP: quickshell is not installed; FileView runtime test skipped"
  exit 0
fi

CASE=$TMP/fileview
mkdir -p "$CASE"
printf 'A\n' >"$CASE/watch.txt"
cat >"$CASE/write.sh" <<SH
#!/bin/bash
printf 'B\n' >"$CASE/watch.txt"
SH
chmod +x "$CASE/write.sh"

cat >"$CASE/shell.qml" <<QML
import QtQuick
import Quickshell
import Quickshell.Io

Item {
  id: root
  property string p: "$CASE/watch.txt"

  FileView {
    id: fv
    path: root.p
    preload: true
    watchChanges: true
    printErrors: false
    onLoaded: console.log("FRESH:", JSON.stringify(String(text())))
    onFileChanged: fv.reload()
  }

  Process {
    id: writer
    command: ["bash", "$CASE/write.sh"]
  }

  Timer {
    interval: 600
    running: true
    repeat: false
    onTriggered: writer.running = true
  }
}
QML

out=$TMP/quickshell.log
# quickshell работает непрерывно, поэтому timeout корректно завершает его с
# кодом 124. Нас интересуют только логи: сам запуск не должен падать с ошибкой
# загрузки QML (код 1) — это ловим отдельной проверкой ниже.
HOME="$TMP/home" XDG_RUNTIME_DIR="$RUNTIME" QT_QPA_PLATFORM=offscreen timeout 10 \
  quickshell -p "$CASE/shell.qml" --no-color >"$out" 2>&1 || true

# JSON.stringify экранирует перевод строки как «\n» — используем -F, чтобы
# grep не трактовал обратный слеш как escape-последовательность.
check 'FileView: начальное значение прочитано' grep -Fq 'FRESH: "A\n"' "$out"
check 'FileView: после reload прочитано свежее значение' grep -Fq 'FRESH: "B\n"' "$out"
check 'нет ошибок QML' \
  bash -c '! grep -qE "TypeError|Failed to load|ERROR: @shell" "$1"' _ "$out"
report
