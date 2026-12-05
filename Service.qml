import QtQuick
import Quickshell
import Quickshell.Io
import "PathUtil.js" as PathUtil

// Omarchy не шлёт событие смены обоев, поэтому сервис следит за каталогом
// current: theme set заменяет в нём theme.name и ссылку background.
// FileView ловит правки файлов; подмену симлинка ln -nsf приходится проверять
// дешёвым stat раз в две секунды — это не старый polling matugen, процесса
// пересчёта палитры он не запускает.
Item {
  id: root

  readonly property string bin: PathUtil.localPath(Qt.resolvedUrl("bin/wallpaper-colors"))
  readonly property string installBin: PathUtil.localPath(Qt.resolvedUrl("bin/install"))
  readonly property string localUninstall: PathUtil.localPath(Qt.resolvedUrl("bin/uninstall"))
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
  // Логика ретраев/синхронизации опирается на эти флаги, а не на
  // Process.running. Watchdog с `running = false` шлёт только SIGTERM:
  // процесс, игнорирующий TERM, остаётся running=true навсегда, и без флагов
  // ретраи и sync встали бы. Внешний timeout --kill-after гарантирует KILL,
  // флаги же снимают блокировку сразу после финализации.
  property bool installing: false
  property bool syncing: false

  // Watchdog должен быть длиннее ЛЮБОЙ легитимной работы CLI. Иначе он убивает
  // ещё работающий install/sync и выбрасывает результат: при стандартных
  // таймаутах CLI (matugen 20 с на цвет + theme set 180 с) легко набирается
  // ~240 с, а прежний watchdog install имел всего 120 с.
  // Лимиты повторяют clamp_timeout из wallpaper-colors/uninstall: пустые,
  // нечисловые и выходящие из диапазона значения игнорируются.
  function cliTimeout(name, fallback, lo, hi) {
    var raw = Quickshell.env(name) || ""
    if (!/^[0-9]{1,6}$/.test(raw)) return fallback
    var v = parseInt(raw, 10)
    return (v >= lo && v <= hi) ? v : fallback
  }
  // Число источников с запасом: у matugen обычно 4–6, берём 16.
  readonly property int sourceCountBudget: 16
  // Худший путь CLI (каждый matugen-вызов ≤ matugen_timeout, N = число источников):
  //   ffprobe + ffmpeg (извлечение кадра видео)          -> 2
  //   matugen image --show-source-colors                  -> 1
  //   matugen color (неудавшийся, 1-й источник)          -> 1
  //   matugen image (фолбэк, все N источников)           -> N
  //   Итого matugen-вызовов                              -> N + 4
  //   omarchy theme set                                  -> theme_timeout
  //   два flock по 30 с (state + omarchy theme set)      -> 60
  // Watchdog обязан быть НЕ короче этой суммы, иначе он прервёт легитимный
  // install/sync и потеряет результат. Прежняя формула (16 * matugen_timeout)
  // считала только один вызов на источник и не покрывала фолбэк/извлечение.
  readonly property int cliBudget: (sourceCountBudget + 4) * cliTimeout("OMARCHY_ACCENT_MATUGEN_TIMEOUT", 20, 1, 300)
    + cliTimeout("OMARCHY_ACCENT_THEME_TIMEOUT", 180, 1, 600) + 60 + 100

  // Сбой apply не должен ждать следующей смены темы или обоев. Задержка
  // растёт экспоненциально и упирается в 60 с, чтобы сломанный matugen не
  // зациклил сервис. Лимит сбрасывается любой реальной сменой темы/обоев —
  // это путь восстановления, если зависимость поставили после исчерпания
  // ретраев и перезапускать shell не хочется.
  function noteActivity() {
    if (root.retries > 0) {
      root.retries = 0
      // После исчерпания ретраев таймер остановлен: одного сброса счётчика
      // мало, нужно заново завести попытку. Это единственный путь recovery,
      // если зависимость доставили уже после 6-й неудачи.
      retryTimer.interval = 10000
      retryTimer.restart()
    }
  }

  function scheduleRetry() {
    if (root.retries >= 6) return
    root.retries++
    retryTimer.interval = Math.min(60000, 10000 * Math.pow(2, root.retries - 1))
    retryTimer.restart()
  }

  // Quickshell не шлёт сигнал об ошибке запуска Process: при отсутствии
  // бинарника `running` сбрасывается само, но ни onExited, ни
  // streamFinished не приходят. Watchdog нужен, чтобы всё же финализировать
  // операцию; сами ретраи гейтятся флагами installing/syncing, а не running.
  function runInstall() {
    root.installing = true
    installProc.finalized = false
    installWatchdog.interval = 2000
    installWatchdog.restart()
    installProc.running = true
  }
  function finishInstall(code) {
    if (installProc.finalized) return
    installProc.finalized = true
    root.installing = false
    installWatchdog.stop()
    if (code !== 0) {
      console.warn("Omarchy Accent install failed with", code)
      root.scheduleRetry()
      return
    }
    root.retries = 0
    root.installed = true
    // Pending мог быть поставлен retryTimer, пока шёл install. Свежий sync
    // прочитает реальное состояние, поэтому флаг сбрасываем: иначе finishSync
    // запустил бы второй полный пересчёт палитры подряд.
    root.pending = false
    root.sync()
  }

  function runSync() {
    root.syncing = true
    syncProc.finalized = false
    syncWatchdog.interval = 2000
    syncWatchdog.restart()
    syncProc.running = true
  }
  function finishSync(code) {
    if (syncProc.finalized) return
    syncProc.finalized = true
    root.syncing = false
    syncWatchdog.stop()
    if (code !== 0) {
      // pending сохраняем: это реальная смена темы/обоев, пришедшая во время
      // зафейлившегося sync. Backoff обеспечивает retryTimer, а не удаление
      // события — иначе изменение темы терялось бы навсегда.
      root.scheduleRetry()
      return
    }
    root.retries = 0
    if (!root.pending) return
    root.pending = false
    root.sync()
  }

  Timer {
    id: retryTimer
    interval: 10000
    repeat: false
    onTriggered: {
      if (!root.installed) {
        // Не гейтим по installProc.running: TERM-игнорирующий процесс остался
        // бы running=true и съел бы все ретраи. Флаг installing снимается в
        // finishInstall, в том числе watchdog'ом.
        if (root.installing) {
          root.pending = true
          retryTimer.restart()
          return
        }
        root.runInstall()
      }
      else if (root.syncing) root.pending = true
      else root.sync()
    }
  }

  // Omarchy не запускает хуки при `omarchy plugin remove`: плагин сначала
  // выключается (сервис уничтожается), затем каталог удаляется. Поэтому
  // очистку делает сам сервис в момент выгрузки. Первичная копия — state-версия:
  // install держит её синхронной с кодом и записывает её хэш, поэтому только она
  // проходит verify_self(). Локальная копия из каталога плагина — fallback на
  // случай, если state ещё не создан. При выходе из сессии uninstall сам решит,
  // что менять тему не нужно.
  Component.onDestruction: {
    // Ревью маркетплейса: state-копию нельзя запускать до проверки — её
    // самопроверка внутри скрипта происходит уже после старта Bash. bundled-
    // скрипт — часть проверенного кода плагина — используется первым. К state-копии
    // обращаемся только если bundled отсутствует, а plugin-id-маркер вместе с
    // контрольной суммой подтверждены ДО exec. При любом сомнении очистку
    // пропускаем: лучше оставить state, чем выполнить чужой скрипт.
    Quickshell.execDetached([
      "bash", "-c",
      'b=$1; s=$2; d=$3; id=$4; u=$b; ' +
      'if [[ ! -f $u ]]; then ' +
      '  [[ -f $s && ! -L $s ]] || exit 0; ' +
      '  [[ -f $d/plugin-id && ! -L $d/plugin-id ]] || exit 0; ' +
      '  [[ $(cat "$d/plugin-id" 2>/dev/null) == "$id" ]] || exit 0; ' +
      '  [[ -f $d/uninstall.sha256 && ! -L $d/uninstall.sha256 ]] || exit 0; ' +
      '  want=$(cat "$d/uninstall.sha256" 2>/dev/null) || exit 0; ' +
      '  got=$(sha256sum "$s" 2>/dev/null) || exit 0; ' +
      '  [[ ${got%% *} == "$want" ]] || exit 0; ' +
      '  u=$s; ' +
      'fi; ' +
      '[[ -f $u ]] && exec bash "$u" --on-unload',
      "io.github.kichcloud.omarchy-accent-unload",
      root.localUninstall, root.stateUninstall, root.stateDir,
      "io.github.kichcloud.omarchy-accent"
    ])
  }

  function sync() {
    if (root.syncing) { root.pending = true; return }
    root.runSync()
  }

  // Полная установка запускается только при первом запуске или после обновления.
  Component.onCompleted: root.runInstall()
  Process {
    id: installProc
    property bool finalized: false
    running: false
    // Внешний timeout --kill-after гарантирует реальный SIGKILL даже если
    // CLI завис в неубиваемом poll/ flock: QML watchdog шлёт лишь SIGTERM.
    // Длину берём чуть меньше бюджета watchdog'а, чтобы timeout сработал
    // первым и успел сделать TERM -> KILL до финализации из QML.
    command: ["timeout", "--kill-after=2s", String(root.cliBudget - 5),
      "bash", root.installBin, "--ensure"]
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text || "").trim()) console.warn("Omarchy Accent install:", String(text).trim())
    }
    onStarted: function() {
      if (installProc.finalized) return
      // Двухфазный watchdog: 2 с ждём старт, затем cliBudget ждём завершение.
      installWatchdog.interval = root.cliBudget * 1000
      installWatchdog.restart()
    }
    onExited: function(code) { root.finishInstall(code) }
  }
  Timer {
    id: installWatchdog
    interval: 2000
    repeat: false
    onTriggered: {
      if (installProc.finalized) return
      installProc.running = false
      root.finishInstall(1)
    }
  }

  Process {
    id: syncProc
    property bool finalized: false
    command: ["timeout", "--kill-after=2s", String(root.cliBudget - 5),
      root.bin, "sync"]
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text || "").trim()) console.warn("Omarchy Accent sync:", String(text).trim())
    }
    onStarted: function() {
      if (syncProc.finalized) return
      // Watchdog считается из тех же лимитов, что и сам CLI, поэтому не
      // прерывает легитимную сборку палитры и не теряет её результат.
      syncWatchdog.interval = root.cliBudget * 1000
      syncWatchdog.restart()
    }
    onExited: function(code) { root.finishSync(code) }
  }
  Timer {
    id: syncWatchdog
    interval: 2000
    repeat: false
    onTriggered: {
      if (syncProc.finalized) return
      syncProc.running = false
      root.finishSync(1)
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
    // Quickshell не обновляет text() по fileChanged: без reload() и чтения в
    // onLoaded сравнение шло бы по вечно свежему кэшу первого чтения.
    onFileChanged: {
      root.appliedViewDirty = true
      appliedView.reload()
    }
    onLoaded: {
      root.appliedThemeName = String(appliedView.text() || "").trim()
      root.appliedViewDirty = false
    }
    onLoadFailed: {
      root.appliedThemeName = ""
      root.appliedViewDirty = false
    }
  }
  property string appliedThemeName: ""
  // true между записью applied-theme и её фактическим прочтением. Пока чтение
  // идёт, сравнивать со старым именем нельзя: собственный reapply плагина
  // выглядел бы как смена темы пользователем.
  property bool appliedViewDirty: false
  property int themeCheckWaits: 0

  // FileView перезагружает applied-theme асинхронно. Прежние фиксированные
  // 150 мс лишь надеялись, что reload «гарантированно догонит» событие
  // theme.name; под нагрузкой это не так. Ждём факта загрузки (с потолком на
  // случай, если файл так и не прочитался), а не истечения времени.
  property string pendingThemeName: ""
  Timer {
    id: themeCheckTimer
    interval: 150
    repeat: false
    onTriggered: {
      if (root.appliedViewDirty && root.themeCheckWaits < 10) {
        root.themeCheckWaits++
        themeCheckTimer.restart()
        return
      }
      root.themeCheckWaits = 0
      var actual = root.pendingThemeName
      root.pendingThemeName = ""
      // Совпадение с applied-theme — это наш собственный reapply, а не смена
      // темы пользователем. Backoff должен расти, иначе сломанный matugen
      // заставит сервис повторять каждые 10 с вместо 60 с.
      if (actual === "" || actual === root.appliedThemeName) return
      // activity считаем и до завершения install: иначе смена темы не сбросит
      // исчерпанные ретраи, и плагин останется мёртвым до перезапуска shell.
      root.noteActivity()
      if (!root.installed) return
      if (root.syncing) root.pending = true
      else root.sync()
    }
  }

  FileView {
    id: themeNameView
    path: root.currentDir + "/theme.name"
    preload: true
    watchChanges: true
    printErrors: false
    // fileChanged только извещает об изменении; свежее содержимое приходит
    // в onLoaded после reload(). Читать text() прямо в onFileChanged нельзя.
    onFileChanged: themeNameView.reload()
    onLoaded: {
      // Сравнение с applied-theme отложено до themeCheckTimer: Quickshell
      // перезагружает applied-theme асинхронно, и здесь значение ещё может быть
      // старым — раньше это принимало собственный reapply за смену темы.
      var name = String(themeNameView.text() || "").trim()
      if (name === "") return
      root.themeCheckWaits = 0
      root.pendingThemeName = name
      themeCheckTimer.restart()
    }
    onLoadFailed: root.pendingThemeName = ""
  }

  FileView {
    path: root.currentDir + "/background"
    preload: false
    watchChanges: true
    printErrors: false
    onFileChanged: {
      root.noteActivity()
      if (root.installed) root.sync()
    }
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
    // Опрос идёт и до завершения install: смена обоев — такой же сигнал
    // восстановления, как смена темы. Сам stat дешёвый, синхронизацию ниже
    // всё равно блокирует guard root.installed.
    if (bgStampProc.running) return
    bgStampProc.running = true
  }

  Process {
    id: bgStampProc
    // %y (наносекунды) ловит перезапись обоев «на месте» в ту же секунду.
    // Без timeout зависший stat (например, по сети) оставил бы
    // bgStampProc.running=true и навсегда отключил опрос обоев.
    command: ["bash", "-c",
      "timeout --kill-after=5s 5 stat -Lc '%y %s %d:%i' -- \"$1\" 2>/dev/null || true",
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
        root.noteActivity()
        if (root.installed) root.sync()
      }
    }
  }

  Timer {
    interval: 2000
    repeat: true
    running: true
    onTriggered: root.checkBackground()
  }
}
