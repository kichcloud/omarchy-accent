import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Кнопка в баре и панель выбора акцента/режима. Поверхности, прозрачность
// и курсор остаются за штатными механизмами Omarchy.
Panel {
  id: root
  moduleName: "io.github.kichcloud.omarchy-accent"
  ipcTarget: "io.github.kichcloud.omarchy-accent"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string bin: decodeURIComponent(String(Qt.resolvedUrl("bin/wallpaper-colors")).replace(/^file:\/\//, ""))
  readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
  // Как и в Service.qml, путь строится только из HOME: env-переопределение
  // не читается, чтобы вотчеры не следили за непроверенным каталогом.
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/io.github.kichcloud.omarchy-accent"

  property var colors: []
  property string theme: ""
  property string mode: "auto"
  property int active: 0
  property bool locked: false
  property bool loading: false
  property bool applying: false
  // Два независимых канала ошибок: повторное чтение sources не должно
  // стирать сообщение о неудачном pick/mode (раньше стирало через 300 мс).
  property string sourceError: ""
  property string applyError: ""
  readonly property string error: root.applyError !== "" ? root.applyError : root.sourceError
  // Ошибка из state/last-error: её пишет sync, а не чтение панели. Отдельное
  // свойство, чтобы stderr Processes и persistent error не перетирали друг друга.
  property string stateError: ""

  readonly property var rows: [{ index: -1, name: strings.t("default"), color: "" }].concat(
    root.colors.map(function(c, i) {
      return { index: i, name: i ? strings.t("color").arg(i + 1) : strings.t("wallpaper"), color: c }
    }))
  readonly property int activeRow: root.active + 1
  readonly property var modes: [
    { id: "auto", name: strings.t("mode.auto") },
    { id: "dark", name: strings.t("mode.dark") },
    { id: "light", name: strings.t("mode.light") }
  ]

  component T: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: root.fontFamily
  }

  function refresh() {
    if (sourcesProc.running) return
    root.loading = !root.colors.length
    sourcesProc.running = true
  }

  // Последняя ошибка и настройки меняются не только при открытии панели:
  // фоновый sync обновляет managed.json/last-error и sources.json.
  // Следим за этими файлами и перечитываем состояние, пока панель открыта.
  // Небольшой дебаунс склеивает несколько событий от одной операции.
  Timer {
    id: statusTimer
    interval: 300
    repeat: false
    onTriggered: root.refresh()
  }
  function watchStatus() {
    if (root.opened) statusTimer.restart()
  }

  FileView {
    path: root.stateDir + "/managed.json"
    preload: false
    watchChanges: true
    printErrors: false
    onFileChanged: root.watchStatus()
  }
  FileView {
    path: root.stateDir + "/last-error"
    preload: false
    watchChanges: true
    printErrors: false
    onFileChanged: root.watchStatus()
  }
  // Фоновая смена обоев пересобирает кэш в sources.json — без этого вотчера
  // образцы и выбранный кружок обновлялись бы только при повторном открытии.
  FileView {
    path: root.stateDir + "/sources.json"
    preload: false
    watchChanges: true
    printErrors: false
    onFileChanged: root.watchStatus()
  }
  function run(proc, args) {
    root.applying = true; root.applyError = ""
    proc.command = [root.bin].concat(args); proc.running = true
  }
  function finish(code, msg, refreshColors) {
    root.applying = false
    if (code === 0) root.applyError = ""
    else if (root.applyError === "") root.applyError = msg
    // Выбор акцента не меняет палитру обоев, поэтому образцы обычно не
    // перестраиваем. Но если в панели висит старая ошибка, успешный
    // pick/mode обязан перечитать sources и убрать её.
    if (code !== 0 || refreshColors !== false || root.sourceError !== "" || root.stateError !== "") root.refresh()
  }
  function pick(i) {
    if (pickProc.running) return
    if (root.locked && i >= 0) return
    root.active = i < 0 ? -1 : i
    run(pickProc, i < 0 ? ["reset"] : ["pick", String(i)])
  }
  function setMode(m) { if (!setModeProc.running && !root.locked && root.mode !== m) run(setModeProc, ["mode", m]) }

  onOpenedChanged: if (opened) refresh()

  Process {
    id: sourcesProc
    command: [root.bin, "sources"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.loading = false
        try {
          let r = JSON.parse(String(text || "").trim())
          root.colors = r.colors; root.theme = r.theme; root.mode = r.mode || "auto"
          root.locked = r.locked; root.active = r.active
          root.sourceError = ""
          root.stateError = String(r.last_error || "")
        } catch (e) { root.sourceError = strings.t("error.colors") }
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: { var s = String(text || "").trim(); if (s) root.sourceError = s }
    }
    onExited: function(code) {
      root.loading = false
      if (code !== 0 && root.sourceError === "") root.sourceError = strings.t("error.colors")
    }
  }
  Process {
    id: pickProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: { var s = String(text || "").trim(); if (s) root.applyError = s }
    }
    onExited: function(code) { root.finish(code, strings.t("error.apply"), false) }
  }
  Process {
    id: setModeProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: { var s = String(text || "").trim(); if (s) root.applyError = s }
    }
    onExited: function(code) { root.finish(code, strings.t("error.mode")) }
  }

  implicitWidth: button.implicitWidth; implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰏘"
    tooltipText: strings.t("tooltip")
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button; owner: root; bar: root.bar; open: root.opened
    contentWidth: panel.fittedContentWidth(Style.space(220))
    contentHeight: panel.fittedContentHeight(col.implicitHeight)
    // Без активного focus target внутри layer-shell Keys.onPressed не срабатывает
    // (см. KeyboardPanel.qml). PanelKeyCatcher — штатный получатель клавиш.
    focusTarget: keyCatcher

    // Один общий индекс на кружки и режимы; RTL и j/k/h/l обрабатывает
    // PanelKeyCatcher. Индекс ограничивается при укорочении списка цветов.
    property int focusIndex: 0
    readonly property int focusCount: root.rows.length + root.modes.length
    onFocusCountChanged: {
      if (focusCount > 0 && focusIndex >= focusCount) focusIndex = focusCount - 1
    }
    function moveFocus(delta) {
      if (panel.focusCount === 0) return
      panel.focusIndex = (panel.focusIndex + delta + panel.focusCount) % panel.focusCount
    }
    function activateFocused() {
      if (panel.focusIndex < 0 || panel.focusIndex >= panel.focusCount) return
      if (panel.focusIndex < root.rows.length) root.pick(root.rows[panel.focusIndex].index)
      else root.setMode(root.modes[panel.focusIndex - root.rows.length].id)
    }

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { panel.moveFocus(dx !== 0 ? dx : dy) }
      onActivateRequested: panel.activateFocused()
      onCloseRequested: root.close()

      Column {
        id: col
        anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top
        spacing: Style.space(8)

        PanelSectionHeader { text: strings.t("accent"); foreground: root.fg; fontFamily: root.fontFamily }

        T {
          visible: root.locked; width: parent.width; wrapMode: Text.Wrap; opacity: .6
          font.pixelSize: Style.font.bodySmall
          text: strings.t("locked").arg(root.theme)
        }

        Flow {
          width: col.width
          spacing: Style.space(10)
          Repeater {
            model: root.rows
            Rectangle {
              required property var modelData
              required property int index
              readonly property bool current: index === root.activeRow
              readonly property bool interactive: !root.locked || modelData.index < 0
              readonly property bool keyFocus: panel.focusIndex === index
              width: Style.space(28); height: width; radius: width / 2
              color: modelData.color || "transparent"
              border.width: keyFocus ? Math.max(2, Style.space(2))
                : current ? Math.max(1, Style.space(2)) : (modelData.color ? 0 : 1)
              border.color: root.fg
              opacity: interactive ? (current ? 1 : .85) : .35
              antialiasing: true
              MouseArea {
                anchors.fill: parent; hoverEnabled: true
                enabled: parent.interactive
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: root.pick(modelData.index)
              }
            }
          }
        }

        PanelSectionHeader { text: strings.t("mode"); foreground: root.fg; fontFamily: root.fontFamily }
        Row {
          width: col.width; spacing: Style.space(6)
          Repeater {
            model: root.modes
            Rectangle {
              required property var modelData
              required property int index
              readonly property bool current: root.mode === modelData.id
              readonly property bool keyFocus: panel.focusIndex === root.rows.length + index
              width: (col.width - Style.space(12)) / 3; height: Style.space(28); radius: Style.cornerRadius
              color: current ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, .14) : "transparent"
              border.width: keyFocus ? 2 : current ? 1 : 0; border.color: root.fg
              opacity: root.locked ? .4 : 1
              T {
                anchors.centerIn: parent; text: modelData.name
                font.pixelSize: Style.font.bodySmall; font.bold: current
              }
              MouseArea {
                anchors.fill: parent; hoverEnabled: true
                enabled: !root.locked
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: root.setMode(modelData.id)
              }
            }
          }
        }

        // Статус ниже органов управления: при его появлении панель растёт
        // вниз, а образцы и кнопки остаются на месте.
        T {
          visible: root.loading || root.applying || root.error !== "" || root.stateError !== ""
          width: parent.width; wrapMode: Text.Wrap
          color: (root.error !== "" || root.stateError !== "") ? Commons.Color.urgent : root.fg
          opacity: (root.error !== "" || root.stateError !== "") ? 1 : .6
          font.pixelSize: Style.font.bodySmall
          text: {
            if (root.error !== "") return root.error
            if (root.stateError !== "") return root.stateError
            return root.applying ? strings.t("applying") : strings.t("loading")
          }
        }
      }
    }
  }
}
