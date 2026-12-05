import QtQuick
import Quickshell
import Quickshell.Io

// Omarchy не шлёт событие смены обоев, поэтому сервис следит за каталогом
// current: theme set заменяет в нём theme.name и ссылку background.
// FileView ловит правки файлов; подмену симлинка ln -nsf приходится проверять
// дешёвым stat раз в две секунды — это не старый polling matugen, процесса
// пересчёта палитры он не запускает.
Item {
  id: root

  readonly property string bin: decodeURIComponent(String(Qt.resolvedUrl("bin/wallpaper-colors")).replace(/^file:\/\//, ""))
  readonly property string installBin: decodeURIComponent(String(Qt.resolvedUrl("bin/install")).replace(/^file:\/\//, ""))
  readonly property string localUninstall: decodeURIComponent(String(Qt.resolvedUrl("bin/uninstall")).replace(/^file:\/\//, ""))
  readonly property string currentDir: Quickshell.env("HOME") + "/.local/state/omarchy/current"
  // Путь вычисляется только из HOME — ровно так же, как в common.sh.
  // OMARCHY_ACCENT_STATE_DIR намеренно не читается: QML не может проверить
  // его, а onDestruction запускает uninstall.sh именно отсюда. Подсунутый
  // через env путь привёл бы к выполнению чужого uninstall.sh.
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/io.github.kichcloud.omarchy-accent"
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
  // очистку делает сам сервис в момент выгрузки. В обычном случае каталог ещё
  // есть — берём локальную копию из каталога плагина: исполняемая копия в state
  // доступна для записи и не является доверенной. Копия нужна только как
  // fallback, если каталог уже удалён. При выходе из сессии каталог на месте,
  // и скрипт ничего не меняет.
  Component.onDestruction: {
    Quickshell.execDetached([
      "bash", "-c",
      'u=$1; [[ -f $u ]] || u=$2; [[ -f $u ]] && exec bash "$u" --on-unload',
      "io.github.kichcloud.omarchy-accent-unload", root.localUninstall, root.stateUninstall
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
  // theme.name и за background (правки файла «на месте»). Замену самой
  // симлинка через ln -nsf Quickshell не видит — её ловит опрос отпечатка
  // ниже. preload: false на background важен — иначе FileView читает содержимое
  // ссылки, то есть весь файл обоев (до десятков мегабайт), в память shell.
  // theme.name и applied-theme — крошечные текстовые файлы, их читаем.
  //
  // Раньше событие theme.name просто выбрасывалось, пока шёл sync: чтобы не
  // зациклиться на своём reapply. Из-за этого смена темы во время синхронизации
  // терялась (особенно с OMARCHY_THEME_SKIP_BACKGROUND=1, когда background не
  // меняется). Теперь CLI пишет applied-theme ДО reapply, и мы сравниваем:
  // совпало — это наш вызов, не совпало — настоящая смена, ставим в очередь.
  FileView {
    id: appliedView
    path: root.stateDir + "/applied-theme"
    preload: true
    watchChanges: true
    printErrors: false
  }
  function appliedTheme() { return String(appliedView.text() || "").trim() }

  FileView {
    id: themeNameView
    path: root.currentDir + "/theme.name"
    preload: true
    watchChanges: true
    printErrors: false
    onFileChanged: {
      if (!root.installed) return
      var actual = String(themeNameView.text() || "").trim()
      if (actual === "" || actual === root.appliedTheme()) return
      if (syncProc.running) root.pending = true
      else root.sync()
    }
  }

  FileView {
    path: root.currentDir + "/background"
    preload: false
    watchChanges: true
    printErrors: false
    onFileChanged: if (root.installed) root.sync()
  }

  // FileView за симлинком следит за разрешённым файлом, а не за самой ссылкой:
  // `omarchy-theme-bg-set` (в том числе из Wallpaper Carousel) меняет обои
  // через `ln -nsf`, и это событие Quickshell не видит. Поэтому дополнительно
  // сравниваем отпечаток цели: mtime, размер и dev:inode ловят и подмену
  // симлинка, и перезапись того же файла. Проверка дешёвая — sync по кэшу не
  // декодирует обои заново.
  property string bgStamp: ""
  property bool bgStampReady: false

  function checkBackground() {
    if (!root.installed || bgStampProc.running) return
    bgStampProc.running = true
  }

  Process {
    id: bgStampProc
    // %y (наносекунды) ловит перезапись обоев «на месте» в ту же секунду.
    command: ["bash", "-c", "stat -Lc '%y %s %d:%i' -- \"$1\" 2>/dev/null || true",
      "omarchy-accent-bg-check", root.currentDir + "/background"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var stamp = String(text || "").trim()
        if (!root.bgStampReady) {
          root.bgStamp = stamp
          root.bgStampReady = true
          return
        }
        // Пустой отпечаток — это тоже изменение: обои удалили или симлинк
        // стал битым. Раньше такой случай молча игнорировался.
        if (stamp === root.bgStamp) return
        root.bgStamp = stamp
        root.sync()
      }
    }
  }

  Timer {
    interval: 2000
    repeat: true
    running: root.installed
    onTriggered: root.checkBackground()
  }
}
