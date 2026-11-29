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
    var override = String(Quickshell.env("STATE_DIR") || "")
    return override !== "" ? override : Quickshell.env("HOME") + "/.local/state/omarchy/wallpaper-colors"
  }
  readonly property string stateUninstall: stateDir + "/uninstall.sh"

  property bool installed: false
  property bool pending: false

  // Omarchy 4.5 не запускает хуки при `omarchy plugin remove`: плагин сначала
  // выключается (сервис уничтожается), затем каталог удаляется. Поэтому
  // очистку делает сам сервис в момент выгрузки. Скрипт берётся из state и
  // переживает удаление каталога; при выходе из сессии он видит, что плагин
  // всё ещё включён, и ничего не меняет.
  Component.onDestruction: {
    Quickshell.execDetached([
      "bash", "-c",
      'u=$1; [[ -f $u ]] || u=$2; [[ -f $u ]] && exec bash "$u" --on-unload',
      "wallpaper-colors-unload", root.stateUninstall, root.localUninstall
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
      onStreamFinished: if (String(text || "").trim()) console.warn("wallpaper-colors install:", String(text).trim())
    }
    onExited: function(code) {
      if (code !== 0) console.warn("wallpaper-colors install failed with", code)
      root.installed = true
      root.sync()
    }
  }

  Process {
    id: syncProc
    command: [root.bin, "sync"]
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text || "").trim()) console.warn("wallpaper-colors sync:", String(text).trim())
    }
    onExited: {
      if (!root.pending) return
      root.pending = false
      root.sync()
    }
  }

  // Omarchy не шлёт отдельного события смены обоев. FileView следит за
  // theme.name и ссылкой background: Quickshell дополнительно слушает
  // родительский каталог, поэтому atomic replace ссылки тоже виден.
  FileView {
    path: root.currentDir + "/theme.name"
    watchChanges: true
    printErrors: false
    onFileChanged: { reload(); if (root.installed) root.sync() }
  }

  FileView {
    path: root.currentDir + "/background"
    watchChanges: true
    printErrors: false
    onFileChanged: if (root.installed) root.sync()
  }
}
