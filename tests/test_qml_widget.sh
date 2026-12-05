#!/usr/bin/env bash
# Runtime-загрузка РЕАЛЬНОГО BarWidget.qml со стабами qs.Commons / qs.Ui.
# qmlformat проверяет только синтаксис: `Style.spce(8)`, несуществующий сигнал
# или плохое property проходят парсер, но падают при загрузке QML. Такой баг
# раньше не ловился CI, потому что omarchy CLI в archlinux:base отсутствует.
set -uo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
trap 'rm -rf "$TMP"' EXIT
# Quickshell пишет логи в XDG_RUNTIME_DIR; без изоляции тест трогал бы
# реальный /run/user/<uid>/quickshell.
mkdir -p "$RUNTIME"

if ! command -v quickshell >/dev/null 2>&1; then
  echo "SKIP: quickshell is not installed; widget runtime test skipped"
  exit 0
fi

MOD=$TMP/mod
mkdir -p "$MOD/qs/Commons" "$MOD/qs/Ui"

cat >"$MOD/qs/Commons/qmldir" <<'EOF'
module qs.Commons
singleton Color 1.0 Color.qml
singleton Style 1.0 Style.qml
Translations 1.0 Translations.qml
EOF
cat >"$MOD/qs/Commons/Color.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
  readonly property color foreground: "#ffffff"
  readonly property color urgent: "#ff5555"
}
EOF
cat >"$MOD/qs/Commons/Style.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
  property int cornerRadius: 4
  component FontTokens: QtObject {
    property string family: "sans"
    property int bodySmall: 10
  }
  readonly property FontTokens font: FontTokens {}
  function space(px) { return px }
}
EOF
cat >"$MOD/qs/Commons/Translations.qml" <<'EOF'
import QtQuick
QtObject {
  property url directory
  function t(key) { return String(key) }
}
EOF

cat >"$MOD/qs/Ui/qmldir" <<'EOF'
module qs.Ui
Panel 1.0 Panel.qml
BarIconButton 1.0 BarIconButton.qml
KeyboardPanel 1.0 KeyboardPanel.qml
PanelSectionHeader 1.0 PanelSectionHeader.qml
PanelKeyCatcher 1.0 PanelKeyCatcher.qml
EOF
cat >"$MOD/qs/Ui/Panel.qml" <<'EOF'
import QtQuick
Item {
  property string moduleName
  property string ipcTarget
  property var bar: null
  property bool opened: false
  property bool open: false
  property var anchorItem
  property var owner
  function toggle() { opened = !opened }
  function close() { opened = false }
  Component.onCompleted: console.log("WIDGET-LOADED")
}
EOF
cat >"$MOD/qs/Ui/BarIconButton.qml" <<'EOF'
import QtQuick
Item {
  property var bar
  property string text
  property string tooltipText
  signal pressed(var b)
  implicitWidth: 20
  implicitHeight: 20
}
EOF
cat >"$MOD/qs/Ui/KeyboardPanel.qml" <<'EOF'
import QtQuick
Item {
  property var anchorItem
  property var owner
  property var bar
  property bool open: false
  property real contentWidth: 0
  property real contentHeight: 0
  property var focusTarget
  function fittedContentWidth(w) { return w }
  function fittedContentHeight(h) { return h }
}
EOF
cat >"$MOD/qs/Ui/PanelSectionHeader.qml" <<'EOF'
import QtQuick
Item {
  property string text
  property color foreground
  property string fontFamily
  implicitHeight: 10
}
EOF
cat >"$MOD/qs/Ui/PanelKeyCatcher.qml" <<'EOF'
import QtQuick
Item {
  signal moveRequested(var dx, var dy)
  signal activateRequested()
  signal closeRequested()
  signal tabRequested(int direction)
}
EOF

out=$TMP/widget.log
# Запускаем именно исходный файл плагина: копии с подправленным импортом не
# защитили бы от ошибки в реальном BarWidget.qml.
QML_IMPORT_PATH="$MOD" HOME="$TMP/home" XDG_RUNTIME_DIR="$RUNTIME" QT_QPA_PLATFORM=offscreen \
  timeout 10 quickshell -p "$ROOT/BarWidget.qml" --no-color >"$out" 2>&1 || true

check 'BarWidget.qml: реальный виджет загружен' grep -q 'WIDGET-LOADED' "$out"
check 'BarWidget.qml: нет ошибок загрузки/свойств' \
  bash -c '! grep -qE "ReferenceError|TypeError|Cannot assign|Failed to load|is not defined" "$1"' _ "$out"

# --- sources стартовал, но не прислал exited ---
# Проверяем именно watchdog завершения: короткий sourcesWatchdog в этом случае
# уже stop()-нут в onStarted и не поможет. Подменяем только интервал watchdog'а
# и команду sources в КОПИИ виджета (иначе бюджет CLI ≥ 117 с не уложить в
# тест), остальная логика — та же, что в реальном BarWidget.qml.
MOD2=$TMP/mod2
cp -r "$MOD" "$MOD2"
cat >"$MOD2/qs/Ui/Panel.qml" <<'EOF'
import QtQuick
Item {
  property string moduleName
  property string ipcTarget
  property var bar: null
  property bool opened: false
  property bool open: false
  property var anchorItem
  property var owner
  function toggle() { opened = !opened }
  function close() { opened = false }
  Component.onCompleted: console.log("WIDGET-LOADED")
  Timer {
    interval: 100
    running: true
    repeat: false
    onTriggered: parent.opened = true
  }
}
EOF
HANG=$TMP/hang.sh
printf '#!/bin/bash\nsleep 30\n' >"$HANG"; chmod +x "$HANG"
WD=$TMP/watchdog
mkdir -p "$WD"
# Относительные импорты (PathUtil.js, i18n) resolvятся от каталога копии.
cp "$ROOT/PathUtil.js" "$WD/PathUtil.js"
cp -r "$ROOT/i18n" "$WD/i18n"
sed \
  -e 's|sourcesDoneWatchdog.interval = root.cliBudget \* 1000|sourcesDoneWatchdog.interval = 1500|' \
  -e 's|root.bin, "sources"|"bash", "'"$HANG"'"|' \
  -e 's|  property string sourceError: ""|  property string sourceError: ""\n  onSourceErrorChanged: console.log("SOURCES-ERROR:", root.sourceError)|' \
  -e '/id: sourcesDoneWatchdog/,/^  }/ s|    onTriggered: {|    onTriggered: { console.log("WD-FIRED")|' \
  -e '/id: sourcesDoneWatchdog/,/^  }/ s|      root.finishSources(1)|      root.finishSources(1); console.log("WD-STATE:", root.sourcesBusy)|' \
  "$ROOT/BarWidget.qml" >"$WD/BarWidget.qml"
out2=$TMP/watchdog.log
QML_IMPORT_PATH="$MOD2" HOME="$TMP/home" XDG_RUNTIME_DIR="$RUNTIME" QT_QPA_PLATFORM=offscreen \
  timeout 10 quickshell -p "$WD/BarWidget.qml" --no-color >"$out2" 2>&1 || true
# Метки обязательны: без WD-STATE тест проходил и при отключённых watchdog'ах —
# ошибку ставил catch пустого stdout после timeout 10, а не сам watchdog.
check 'BarWidget: watchdog снимает зависшее чтение источников' \
  bash -c '
    f=$(grep -n "WD-FIRED" "$1" | head -1 | cut -d: -f1)
    s=$(grep -n "WD-STATE: false" "$1" | head -1 | cut -d: -f1)
    e=$(grep -n "SOURCES-ERROR: error.colors" "$1" | head -1 | cut -d: -f1)
    [[ -n $f && -n $s && -n $e && $f -lt $e ]]
  ' _ "$out2"
check 'BarWidget: нет ошибок QML в сценарии зависших источников' \
  bash -c '! grep -qE "ReferenceError|TypeError|Cannot assign|Failed to load|is not defined" "$1"' _ "$out2"
report
