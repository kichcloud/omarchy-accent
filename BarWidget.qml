import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "PathUtil.js" as PathUtil

// Кнопка в баре и панель выбора акцента/режима. Поверхности, прозрачность
// и курсор остаются за штатными механизмами Omarchy.
Panel {
  id: root
  moduleName: "io.github.kichcloud.omarchy-accent"
  ipcTarget: "io.github.kichcloud.omarchy-accent"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string bin: PathUtil.localPath(Qt.resolvedUrl("bin/wallpaper-colors"))
  // barForeground учитывает прозрачность/console-fade и ColorAnimation бара —
  // как у штатных WidgetButton и Panel. Сырой foreground здесь дёргался бы
  // несинхронно с остальными элементами бара.
  readonly property color fg: root.bar ? root.bar.barForeground : Commons.Color.foreground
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
  // Как и в Service.qml: гейтим чтение по своему флагу, а не по
  // Process.running, который watchdog с SIGTERM может не сбросить.
  property bool sourcesBusy: false
  // Изменение state, пришедшее во время уже идущего чтения, не должно
  // теряться: после завершения текущего sources делаем ещё один проход.
  property bool sourcesDirty: false
  // Счётчик apply-операций: pick и mode не должны перетирать статус/ошибку друг друга.
  property int applyCount: 0
  property var activeProc: null
  // Prev-stateError нужен, чтобы отличить появление ошибки от её исчезновения
  // после успешного фонового sync (тогда старую applyError пора убрать).
  property string prevStateError: ""
  // Два независимых канала ошибок: повторное чтение sources не должно
  // стирать сообщение о неудачном pick/mode (раньше стирало через 300 мс).
  property string sourceError: ""
  property string applyError: ""
  // Фиксированные сообщения храним как ключи, а не как готовый перевод:
  // иначе при смене языка открытая ошибка останется на предыдущем языке.
  // Биндинги ниже пересчитаются, а сырой stderr CLI остаётся как есть.
  readonly property string errColors: strings.t("error.colors")
  readonly property string errApply: strings.t("error.apply")
  readonly property string errMode: strings.t("error.mode")
  function trError(s) {
    if (s === "error.colors") return root.errColors
    if (s === "error.apply") return root.errApply
    if (s === "error.mode") return root.errMode
    return s
  }
  readonly property string error: root.trError(
    root.applyError !== "" ? root.applyError : root.sourceError)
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

  // Бюджет завершения повторяет clamp_timeout в wallpaper-colors с запасом на
  // все вызовы (источники, палитры по каждому источнику, видео-кадр, два flock).
  // Watchdog не должен обрывать легитимный pick/mode: иначе теряется результат.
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
  readonly property int cliBudget: (sourceCountBudget + 4) * cliTimeout("OMARCHY_ACCENT_MATUGEN_TIMEOUT", 20, 1, 300)
    + cliTimeout("OMARCHY_ACCENT_THEME_TIMEOUT", 180, 1, 600) + 60 + 100

  component T: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: root.fontFamily
  }

  function refresh() {
    // Вотчеры state могут сработать, пока идёт чтение: помечаем повтор,
    // иначе изменение (новые цвета, ошибка, выбор) останется непрочитанным.
    if (root.sourcesBusy) { root.sourcesDirty = true; return }
    root.sourcesBusy = true
    root.loading = !root.colors.length
    // Поколение читается как у pick/mode: события от убитого watchdog'ом
    // процесса приходят позже (сначала streamFinished, потом exited) и не
    // должны закрывать уже новое чтение. до подтверждённого onStarted events
    // вообще игнорируются — там ещё неизвестно, от какого процесса они.
    sourcesProc.generation++
    // Пока новый процесс не подтвердил старт, события НИ от какого процесса
    // не принимаются: задержанные streamFinished/exited от убитого watchdog'ом
    // чтения приходят позже и иначе закрыли бы ещё не начавшееся новое.
    sourcesProc.activeGeneration = -1
    sourcesProc.awaitingStart = true
    sourcesProc.parseOk = false
    sourcesProc.started = false
    sourcesProc.finalized = false
    sourcesProc.running = true
    sourcesWatchdog.restart()
    sourcesDoneWatchdog.interval = root.cliBudget * 1000
    sourcesDoneWatchdog.restart()
  }

  // Quickshell не шлёт сигналов при неудачном запуске Process: running
  // сбрасывается само, но exited/streamFinished не приходят. Без watchdog'а
  // панель осталась бы в «Reading wallpaper…» навсегда.
  function finishSources(code) {
    if (sourcesProc.finalized) return
    sourcesProc.finalized = true
    // Дальнейшие события этого поколения (в т.ч. отложенный stderr) больше
    // не относятся к валидному чтению и должны отбрасываться.
    sourcesProc.activeGeneration = -1
    sourcesProc.awaitingStart = false
    root.sourcesBusy = false
    sourcesWatchdog.stop()
    sourcesDoneWatchdog.stop()
    root.loading = false
    if (code !== 0 && root.sourceError === "") root.sourceError = "error.colors"
    if (root.sourcesDirty) {
      root.sourcesDirty = false
      sourcesAgainTimer.restart()
    }
  }

  // Повторное чтение после изменения state «на горячую». Небольшая задержка
  // отделяет его от завершения текущего Process и от срабатывания statusTimer.
  Timer {
    id: sourcesAgainTimer
    interval: 50
    repeat: false
    // Панель могла закрыться, пока шло чтение: тяжёлый sources не должен
    // стартовать впустую после закрытия.
    onTriggered: if (root.opened) root.refresh()
  }

  // Последняя ошибка и настройки меняются не только при открытии панели:
  // фоновый sync обновляет managed.json/last-error и sources.json.
  // Следим за этими файлами и перечитываем состояние, пока панель открыта.
  // Небольшой дебаунс склеивает несколько событий от одной операции.
  Timer {
    id: statusTimer
    interval: 300
    repeat: false
    // watchStatus() уже гейтит opened на момент события, но файл мог измениться
    // и за 300 мс дебаунса — после закрытия панели перечитывать не нужно.
    onTriggered: if (root.opened) root.refresh()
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
    root.applyCount++
    root.activeProc = proc
    root.applying = true; root.applyError = ""
    // Финализация ждёт оба события: stderr может прийти после onExited.
    // finalized НЕ сбрасываем здесь: задержанный stderr/exited от предыдущей
    // операции должен быть проигнорирован. Новый onStarted сбросит флаги,
    // когда станет точно известно, что события приходят от новой команды.
    proc.started = false
    proc.exited = false; proc.stderrDone = false; proc.exitCode = 0
    proc.command = ["timeout", "--kill-after=2s", String(root.cliBudget - 5),
      root.bin].concat(args)
    proc.running = true
    applyStartWatchdog.restart()
    applyDoneWatchdog.interval = root.cliBudget * 1000
    applyDoneWatchdog.restart()
  }
  function finish(code, msg, refreshColors) {
    // Другая apply-операция может ещё идти: не гасим индикатор и не перетираем
    // её состояние/ошибку, пока завершатся все команды.
    root.applyCount = Math.max(0, root.applyCount - 1)
    if (root.applyCount > 0) return
    root.activeProc = null
    applyStartWatchdog.stop()
    applyDoneWatchdog.stop()
    root.applying = false
    if (code === 0) root.applyError = ""
    else if (root.applyError === "") root.applyError = msg
    // Выбор акцента не меняет палитру обоев, поэтому образцы обычно не
    // перестраиваем. Но если в панели висит старая ошибка, успешный
    // pick/mode обязан перечитать sources и убрать её.
    if (code !== 0 || refreshColors !== false || root.sourceError !== "" || root.stateError !== "") root.refresh()
  }
  // running сбрасывается уже в onExited, а финализация ещё ждёт stderr.
  // Блокируем по applyCount, иначе второе действие перетёрло бы ошибку первого.
  // Не гейтим по Process.running: TERM-игнорирующий процесс остаётся
  // running=true и заблокировал бы панель навсегда. applyCount снимается
  // finish() в том числе watchdog'ом.
  function busy() { return root.applyCount > 0 }
  function pick(i) {
    if (root.busy()) return
    if (root.locked && i >= 0) return
    root.active = i < 0 ? -1 : i
    run(pickProc, i < 0 ? ["reset"] : ["pick", String(i)])
  }
  function setMode(m) {
    if (root.busy() || root.locked || root.mode === m) return
    run(setModeProc, ["mode", m])
  }

  onOpenedChanged: if (opened) refresh()

  Process {
    id: sourcesProc
    property bool parseOk: false
    property bool started: false
    property bool finalized: false
    // generation растёт на каждом refresh(), activeGeneration выставляется
    // только в onStarted. События от предыдущего запуска отбрасываются.
    property int generation: 0
    property int activeGeneration: -1
    property bool awaitingStart: false
    // Гарантированный SIGKILL: watchdog в QML шлёт лишь SIGTERM, а CLI
    // мог бы зависнуть в неубиваемом poll/ flock.
    command: ["timeout", "--kill-after=2s", String(root.cliBudget - 5),
      root.bin, "sources"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (sourcesProc.activeGeneration !== sourcesProc.generation) return
        root.loading = false
        try {
          let r = JSON.parse(String(text || "").trim())
          // Вывод CLI — внешние данные: не даём невалидному JSON сломать
          // биндинги rows/Repeater и не показываем мусор как цвет/режим.
          if (!Array.isArray(r.colors) || !r.colors.every(function(c) {
            return typeof c === "string" && /^#[0-9a-fA-F]{6}$/.test(c)
          })) throw new Error("invalid colors")
          root.colors = r.colors
          root.theme = String(r.theme || "")
          root.mode = ["auto", "dark", "light"].indexOf(r.mode) >= 0 ? r.mode : "auto"
          root.locked = r.locked === true
          // CLI — внешние данные: индекс обязан быть целым и в диапазоне,
          // иначе ни один кружок не подсветится и activeRow станет дробным.
          var a = Math.floor(Number(r.active))
          root.active = isFinite(a) && a >= -1 && a < root.colors.length ? a : 0
          root.sourceError = ""
          sourcesProc.parseOk = true
          root.stateError = String(r.last_error || "")
          // Успешный фоновый sync стирает last-error — вместе с ним должна
          // исчезнуть и старая ошибка pick/mode, которую он уже исправил.
          if (root.stateError !== "") root.prevStateError = root.stateError
          else if (root.prevStateError !== "") {
            if (root.applyError !== "") root.applyError = ""
            root.prevStateError = ""
          }
        } catch (e) {
          root.colors = []
          root.sourceError = "error.colors"
        }
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      // После успешного разбора output предупреждения в stderr не должны
      // превращаться в ошибку в панели.
      onStreamFinished: {
        if (sourcesProc.activeGeneration !== sourcesProc.generation) return
        var s = String(text || "").trim()
        if (s && !sourcesProc.parseOk) root.sourceError = s
      }
    }
    onStarted: function() {
      // Повторный onStarted того же поколения — задержанный старт старого
      // процесса; он не должен перезаписать флаги уже идущего чтения.
      if (sourcesProc.activeGeneration === sourcesProc.generation) return
      sourcesProc.activeGeneration = sourcesProc.generation
      sourcesProc.awaitingStart = false
      sourcesProc.started = true
      sourcesWatchdog.stop()
    }
    onExited: function(code) {
      if (sourcesProc.activeGeneration !== sourcesProc.generation) return
      root.finishSources(code)
    }
  }
  Timer {
    id: sourcesWatchdog
    interval: 3000
    repeat: false
    onTriggered: {
      if (sourcesProc.started || sourcesProc.finalized) return
      sourcesProc.running = false
      root.finishSources(1)
    }
  }
  // Короткий sourcesWatchdog ловит только «не стартовало». Если onStarted
  // пришёл, а onExited/streamFinished — нет, он уже ничего не видит, и панель
  // навсегда остаётся в «Reading wallpaper…». Длинный watchdog завершения
  // снимает блокировку по тому же бюджету, что и у apply/сервиса. Интервал
  // задаётся в refresh() из cliBudget, чтобы не расходиться с таймаутами CLI.
  Timer {
    id: sourcesDoneWatchdog
    repeat: false
    onTriggered: {
      if (sourcesProc.started === false || sourcesProc.finalized) return
      // Как и в остальных watchdog'ах: сброс running убивает зависший
      // процесс и снимает блокировку busy(), иначе ретраи не пройдут.
      sourcesProc.running = false
      root.finishSources(1)
    }
  }
  Process {
    id: pickProc
    property bool started: false
    property bool exited: false
    property bool stderrDone: false
    property bool finalized: false
    property int exitCode: 0
    function finalize() {
      if (pickProc.finalized || !pickProc.exited || !pickProc.stderrDone) return
      pickProc.finalized = true
      root.finish(pickProc.exitCode, "error.apply", false)
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // watchdog мог финализировать apply раньше, чем закрылся stderr.
        // Поздний (часто безобидный) вывод не должен перетирать уже
        // показанную ошибку и сделанный ею refresh.
        if (pickProc.finalized) return
        var s = String(text || "").trim()
        if (s) root.applyError = s
        pickProc.stderrDone = true
        pickProc.finalize()
      }
    }
    onExited: function(code) {
      // Задержанный exited от предыдущей операции игнорируется.
      if (pickProc.finalized) return
      pickProc.exitCode = code
      pickProc.exited = true
      pickProc.finalize()
    }
    onStarted: function() {
      // Команда реально стартовала: отсюда все события относятся к ней.
      pickProc.started = true
      pickProc.exited = false; pickProc.stderrDone = false
      pickProc.exitCode = 0; pickProc.finalized = false
      applyStartWatchdog.stop()
    }
  }
  Process {
    id: setModeProc
    property bool started: false
    property bool exited: false
    property bool stderrDone: false
    property bool finalized: false
    property int exitCode: 0
    function finalize() {
      if (setModeProc.finalized || !setModeProc.exited || !setModeProc.stderrDone) return
      setModeProc.finalized = true
      root.finish(setModeProc.exitCode, "error.mode")
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // См. pickProc: ошибку watchdog'а нельзя перетирать поздним stderr.
        if (setModeProc.finalized) return
        var s = String(text || "").trim()
        if (s) root.applyError = s
        setModeProc.stderrDone = true
        setModeProc.finalize()
      }
    }
    onExited: function(code) {
      // См. pickProc: stale-событие предыдущей операции не должно
      // финализировать текущую.
      if (setModeProc.finalized) return
      setModeProc.exitCode = code
      setModeProc.exited = true
      setModeProc.finalize()
    }
    onStarted: function() {
      setModeProc.started = true
      setModeProc.exited = false; setModeProc.stderrDone = false
      setModeProc.exitCode = 0; setModeProc.finalized = false
      applyStartWatchdog.stop()
    }
  }

  // Quickshell не выставляет QML-сигнал об ошибке запуска. Если бинарник
  // отсутствует, не приходят ни exited, ни streamFinished — панель висла бы
  // в «Applying…». Короткий watchdog по отсутствию started закрывает этот случай.
  Timer {
    id: applyStartWatchdog
    interval: 3000
    repeat: false
    onTriggered: {
      var p = root.activeProc
      // finalized=true здесь означает «ждём старт новой команды», а не
      // «операция уже закрыта»: сбрасываем его перед финализацией.
      if (p === null || p.started) return
      p.running = false
      p.finalized = false
      p.exitCode = 1
      p.exited = true
      p.stderrDone = true
      p.finalize()
    }
  }

  // Процесс может запуститься и зависнуть (зависший matugen/lock): start-
  // watchdog его уже не видит. Длинный watchdog завершения снимает блокировку
  // панели по истечении того же бюджета, что и у сервиса.
  Timer {
    id: applyDoneWatchdog
    // Интервал задаётся в run() из cliBudget; статичное значение здесь
    // было бы мёртвым кодом и расходилось бы с таймаутами CLI.
    repeat: false
    onTriggered: {
      var p = root.activeProc
      if (p === null || p.started === false || p.finalized) return
      // Как и в остальных watchdog'ах плагина: сброс running убивает
      // зависший процесс и снимает блокировку busy(), иначе панель
      // осталась бы заблокированной до его реального выхода.
      p.running = false
      p.exitCode = 1
      p.exited = true
      p.stderrDone = true
      p.finalize()
    }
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
    // PanelKeyCatcher. При фоновом изменении числа образцов фокус должен
    // оставаться на том же УЗОРЕ/РЕЖИМЕ, а не съезжать на соседний.
    property int focusIndex: 0
    readonly property int focusCount: root.rows.length + root.modes.length
    property int previousRowsLength: 0

    Component.onCompleted: previousRowsLength = root.rows.length

    function syncFocusRange() {
      var oldRows = previousRowsLength
      var newRows = root.rows.length
      var count = panel.focusCount
      if (count <= 0) {
        panel.focusIndex = 0
      } else {
        // Фокус был в области режимов — сохраняем выбранный режим,
        // сдвинув индекс на изменение числа образцов.
        if (oldRows > 0 && panel.focusIndex >= oldRows) {
          var modeIdx = panel.focusIndex - oldRows
          panel.focusIndex = Math.min(count - 1, newRows + modeIdx)
        } else if (newRows > 0 && panel.focusIndex >= newRows) {
          // Фокус был на образце, которого больше нет: старый индекс теперь
          // указывал бы на кнопку режима. Оставляем последний доступный образец.
          panel.focusIndex = newRows - 1
        } else if (newRows === 0) {
          // Образцы исчезли — фокус на первом доступном режиме.
          panel.focusIndex = 0
        }
        if (panel.focusIndex >= count) panel.focusIndex = count - 1
        if (panel.focusIndex < 0) panel.focusIndex = 0
      }
      previousRowsLength = newRows
    }
    onFocusCountChanged: panel.syncFocusRange()
    // Наблюдатель за числом образцов: Connections нельзя положить внутрь
    // KeyboardPanel (его contentItem принимает только QQuickItem).
    property int rowsWatch: root.rows.length
    onRowsWatchChanged: panel.syncFocusRange()

    function interactiveAt(i) {
      if (i < 0 || i >= panel.focusCount) return false
      if (i < root.rows.length) return !root.locked || root.rows[i].index < 0
      return !root.locked
    }
    function moveFocus(delta) {
      if (panel.focusCount === 0) return
      var step = delta > 0 ? 1 : -1
      var n = Math.abs(delta)
      // Пропускаем неинтерактивные элементы: при locked стрелки иначе
      // останавливались бы на недоступных кнопках режимов.
      for (var k = 0; k < n; k++) {
        var next = panel.focusIndex
        for (var guard = 0; guard < panel.focusCount; guard++) {
          next = ((next + step) % panel.focusCount + panel.focusCount) % panel.focusCount
          if (panel.interactiveAt(next)) break
        }
        panel.focusIndex = next
      }
    }
    function activateFocused() {
      if (!panel.interactiveAt(panel.focusIndex)) return
      if (panel.focusIndex < root.rows.length) root.pick(root.rows[panel.focusIndex].index)
      else root.setMode(root.modes[panel.focusIndex - root.rows.length].id)
    }

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { panel.moveFocus(dx !== 0 ? dx : dy) }
      onActivateRequested: panel.activateFocused()
      onCloseRequested: root.close()
      // PanelKeyCatcher уже accept'ит Tab; без обработчика он пропадал бы и не
      // переходил к следующей панели, и не уходил в навигацию по содержимому.
      onTabRequested: function(direction) { root.switchPanel(direction) }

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
              // Раньше name в rows не использовался: подключаем его к
              // доступности, чтобы образцы были подписаны для скринридеров.
              Accessible.name: modelData.name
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

  // При locked неинтерактивны режимы и цветные образцы — доступен только
  // первый ряд («По умолчанию»). Connections нельзя положить внутрь
  // KeyboardPanel (его contentItem принимает только QQuickItem), поэтому
  // следим за root.locked здесь, на уровне Panel.
  Connections {
    target: root
    function onLockedChanged() {
      if (root.locked && !panel.interactiveAt(panel.focusIndex)) panel.focusIndex = 0
    }
  }
}
