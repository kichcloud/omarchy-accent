import QtQuick
import Quickshell
import Quickshell.Io

// Omarchy не шлёт событие смены обоев, поэтому сервис следит за каталогом
// current: theme set заменяет в нём theme.name и ссылку background.
// FileView не запускает процесс каждые две секунды, как прежний polling.
Item {
  id: root

  readonly property string bin: decodeURIComponent(String(Qt.resolvedUrl("bin/wallpaper-colors")).replace(/^file:\/\//, ""))
  readonly property string installBin: decodeURIComponent(String(Qt.resolvedUrl("bin/install")).replace(/^file:\/\//, ""))
  readonly property string localUninstall: decodeURIComponent(String(Qt.resolvedUrl("bin/uninstall")).replace(/^file:\/\//, ""))
  readonly property string currentDir: Quickshell.env("HOME") + "/.local/state/omarchy/current"
  readonly property string stateDir: {
    var override = String(Quickshell.env("OMARCHY_ACCENT_STATE_DIR") || "")
    return override !== "" ? override : Quickshell.env("HOME") + "/.local/state/omarchy/io.github.kichcloud.omarchy-accent"
  }
  readonly property string stateUninstall: stateDir + "/uninstall.sh"

  property bool installed: false
  property bool pending: false
  property int retries: 0

  // Сбой apply не должен ждать следующей смены темы или обоев. Повторяем с
  // задержкой, но не бесконечно: сломанный matugen иначе зациклил бы сервис.
  function scheduleRetry() {
    if (root.retries >= 3) return
    root.retries++
    retryTimer.restart()
  }

  Timer {
    id: retryTimer
    interval: 10000
    repeat: false
    onTriggered: {
      if (!root.installed) installProc.running = true
      else if (syncProc.running) root.pending = true
      else root.sync()
    }
  }

  // Omarchy 4.5 не запускает хуки при `omarchy plugin remove`: плагин сначала
  // выключается (сервис уничтожается), затем каталог удаляется. Поэтому
  // очистку делает сам сервис в момент выгрузки. Скрипт берётся из state и
  // переживает удаление каталога; при выходе из сессии он видит, что плагин
  // всё ещё включён, и ничего не меняет.
  Component.onDestruction: {
    Quickshell.execDetached([
      "bash", "-c",
      'u=$1; [[ -f $u ]] || u=$2; [[ -f $u ]] && exec bash "$u" --on-unload',
      "io.github.kichcloud.omarchy-accent-unload", root.stateUninstall, root.localUninstall
    ])
  }

  function sync() {
    if (syncProc.running) { root.pending = true; return }
    syncProc.running = true
  }

  // Полная установка запускается только при первом запуске или после обновления.
  Component.onCompleted: installProc.running = true
  Process {
    id: installProc
    running: false
    command: ["bash", root.installBin, "--ensure"]
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text || "").trim()) console.warn("Omarchy Accent install:", String(text).trim())
    }
    onExited: function(code) {
      if (code !== 0) {
        console.warn("Omarchy Accent install failed with", code)
        root.scheduleRetry()
        return
      }
      root.retries = 0
      root.installed = true
      root.sync()
    }
  }

  Process {
    id: syncProc
    command: [root.bin, "sync"]
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text || "").trim()) console.warn("Omarchy Accent sync:", String(text).trim())
    }
    onExited: function(code) {
      if (code !== 0) root.scheduleRetry()
      else root.retries = 0
      if (!root.pending) return
      root.pending = false
      root.sync()
    }
  }

  // Omarchy не шлёт отдельного события смены обоев. FileView следит за
  // theme.name и ссылкой background: Quickshell дополнительно слушает
  // родительский каталог, поэтому atomic replace ссылки тоже виден.
  // preload: false важен — иначе FileView читает содержимое ссылки, то есть
  // весь файл обоев (до десятков мегабайт) в память shell. Нам нужен только
  // сигнал: сам палитровый скрипт заново читает тему и обои.
  FileView {
    path: root.currentDir + "/theme.name"
    preload: false
    watchChanges: true
    printErrors: false
    // reapply вызывает omarchy theme set, который безусловно переписывает
    // theme.name. Это следствие нашего же sync, а не смена темы: не плодим
    // повторный цикл. Настоящая смена темы меняет ещё и background — он
    // отслеживается ниже и поставит sync в очередь, если тот уже идёт.
    onFileChanged: if (root.installed && !syncProc.running) root.sync()
  }

  FileView {
    path: root.currentDir + "/background"
    preload: false
    watchChanges: true
    printErrors: false
    onFileChanged: if (root.installed) root.sync()
  }
}
