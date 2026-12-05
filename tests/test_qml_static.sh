#!/usr/bin/env bash
# Статические проверки QML, которые работают без установленной Omarchy:
# entry points из манифеста, ключи локализации и PlainText для Text-синок.
set -uo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
trap 'rm -rf "$TMP"' EXIT

# Все объявленные entry points обязаны существовать.
while IFS= read -r entry; do
  [[ -n $entry ]] || continue
  check "entry point $entry существует" test -f "$ROOT/$entry"
done < <(jq -r '.entryPoints[]' "$ROOT/manifest.json")

# Каждый strings.t("key") должен быть в обеих каталогах: иначе в другой
# language панель покажет сам ключ вместо перевода.
while IFS= read -r key; do
  [[ -n $key ]] || continue
  for lang in en ru; do
    check "$lang: ключ $key" \
      jq -e --arg k "$key" 'has($k)' "$ROOT/i18n/$lang.json" >/dev/null
  done
done < <(grep -rhoE 'strings\.t\("[^"]+"' "$ROOT"/*.qml |
  sed 's/strings\.t("//; s/"$//' | sort -u)

# Перевод не должен терять/менять плейсхолдеры: .arg() в QML иначе подставит
# число не туда. Проверяем все %N, а не только %1 (старый grep ловил мутацию
# `%2` только если она встречалась в обеих локалях).
check 'i18n: ключи и плейсхолдеры %N совпадают в en/ru' \
  bash -c '
    diff <(jq -r "to_entries[] | \"\\(.key) \\(.value | [scan(\"%[0-9]\")] | sort | join(\",\"))\"" "$1/i18n/en.json" | sort) \
         <(jq -r "to_entries[] | \"\\(.key) \\(.value | [scan(\"%[0-9]\")] | sort | join(\",\"))\"" "$1/i18n/ru.json" | sort)
  ' _ "$ROOT"
# Мёртвые ключи маскируют опечатку в strings.t(): пока ключ есть в обеих
# локалях, пропущенный вызов не ловится. Каждый ключ обязан использоваться.
check 'i18n: нет мёртвых ключей' \
  bash -c '
    diff <(jq -r "keys[]" "$1/i18n/en.json" | sort) \
         <(grep -rhoE "strings\.t\(\"[^\"]+\"" "$1"/*.qml | sed "s/strings\.t(\"//; s/\"$//" | sort -u)
  ' _ "$ROOT"
# Пути к i18n и CLI сравниваются с реальным расположением: мутация
# `Qt.resolvedUrl("i18n2")` проходила все проверки ключей и разбивала панель.
check 'BarWidget: каталог переводов i18n' \
  grep -Fq 'directory: Qt.resolvedUrl("i18n")' "$ROOT/BarWidget.qml"
check 'BarWidget: путь к CLI bin/wallpaper-colors' \
  grep -Fq 'Qt.resolvedUrl("bin/wallpaper-colors")' "$ROOT/BarWidget.qml"

# Любой новый Text без textFormat должен быть сразу заметен: в плагине
# используется один общий компонент T с PlainText, остальные Text-синки
# недопустимы из-за AutoText.
while IFS= read -r qml; do
  texts=$(grep -c 'Text {' "$qml" || true)
  plain=$(grep -c 'textFormat: Text.PlainText' "$qml" || true)
  check "$(basename "$qml"): все Text с PlainText ($texts/$plain)" \
    bash -c 'test "$1" -eq "$2"' _ "$texts" "$plain"
done < <(find "$ROOT" -maxdepth 1 -name '*.qml' -print | sort)

# pick и mode обязаны идти через одну очередь, иначе последующий finish
# перетирает ошибку/индикатор предыдущей операции. running сбрасывается в
# onExited, пока финализация ещё ждёт stderr — guarding только по running
# допускает вторую операцию, поэтому блокируем по applyCount.
# Проверяем тело busy(), а не весь файл: applyCount > 0 есть и в finish(),
# поэтому старый grep проходил даже при `function busy() { return false }`.
check 'BarWidget: pick/mode сериализованы через applyCount' \
  bash -c '
    grep -q "applyCount > 0" <<<"$(grep "function busy()" "$1")" &&
    test "$(grep -c "root.busy()" "$1")" -ge 2
  ' _ "$ROOT/BarWidget.qml"
check 'BarWidget: повторное чтение при изменении state во время sources' \
  bash -c 'test "$(grep -c "sourcesDirty" "$1")" -ge 4' _ "$ROOT/BarWidget.qml"
# Quickshell не даёт QML-сигнала об ошибке запуска Process: без watchdog
# панель висла бы в «Applying…» / «Reading wallpaper…», если бинарник отсутствует.
check 'BarWidget: есть watchdog apply' \
  grep -q 'applyStartWatchdog' "$ROOT/BarWidget.qml"
check 'BarWidget: watchdog завершения apply считается из CLI-таймаутов' \
  bash -c '
    grep -q "applyDoneWatchdog.interval = root.cliBudget \* 1000" "$1" &&
    grep -q "applyDoneWatchdog.stop()" "$1" &&
    grep -q "OMARCHY_ACCENT_MATUGEN_TIMEOUT" "$1"
  ' _ "$ROOT/BarWidget.qml"
check 'BarWidget: есть watchdog чтения источников' \
  grep -q 'sourcesWatchdog' "$ROOT/BarWidget.qml"
# Короткий watchdog видит только «не стартовало»: Process может стартовать и
# не прислать exited/streamFinished. Без длинного watchdog'а панель висла бы
# в «Reading wallpaper…», а sourcesBusy остался true навсегда.
check 'BarWidget: watchdog завершения источников считается из CLI-таймаутов' \
  bash -c '
    grep -q "sourcesDoneWatchdog.interval = root.cliBudget \* 1000" "$1" &&
    grep -q "sourcesDoneWatchdog.stop()" "$1" &&
    grep -q "id: sourcesDoneWatchdog" "$1"
  ' _ "$ROOT/BarWidget.qml"
check 'BarWidget: watchdog завершения источников снимает running' \
  bash -c '
    s=$(sed -n "/id: sourcesDoneWatchdog/,/^  }/p" "$1")
    grep -q "sourcesProc.running = false" <<<"$s"
  ' _ "$ROOT/BarWidget.qml"
check 'BarWidget:Process отмечают успешный запуск' \
  bash -c 'test "$(grep -c "onStarted:" "$1")" -ge 2' _ "$ROOT/BarWidget.qml"
# Общий хелпер путей используется обеими точками входа.
check 'обе точки входа используют PathUtil.localPath' \
  bash -c 'grep -q "PathUtil.localPath" "$1/BarWidget.qml" && grep -q "PathUtil.localPath" "$1/Service.qml"' \
  _ "$ROOT"

# Quickshell не сигналит об ошибке запуска Process: сервис также нуждается
# в watchdog'ах, иначе running=true блокирует ретраи и синхронизацию.
check 'Service: watchdog запуска installProc' grep -q 'installWatchdog' "$ROOT/Service.qml"
check 'Service: watchdog запуска syncProc' grep -q 'syncWatchdog' "$ROOT/Service.qml"
check 'Service: watchdog перезаводится после старта' \
  bash -c 'test "$(grep -c "Watchdog.interval = " "$1")" -ge 4' _ "$ROOT/Service.qml"
# FileView не обновляет text() сам: без reload()+onLoaded сервис сравнивал бы
# вечно устаревшее имя темы и заметку applied-theme.
check 'Service: FileView перечитывается по fileChanged' \
  bash -c 'test "$(grep -c "onFileChanged:" "$1")" -ge 2 && test "$(grep -c "reload()" "$1")" -ge 2' _ "$ROOT/Service.qml"
check 'Service: имя темы читается в onLoaded' \
  bash -c 'test "$(grep -c "onLoaded:" "$1")" -ge 2' _ "$ROOT/Service.qml"
check 'Service: Process отмечают успешный запуск' \
  bash -c 'test "$(grep -c "onStarted:" "$1")" -ge 2' _ "$ROOT/Service.qml"
check 'Service: ретраи с экспоненциальной задержкой' grep -q 'Math.pow' "$ROOT/Service.qml"
check 'Service: активность сбрасывает лимит ретраев' grep -q 'noteActivity' "$ROOT/Service.qml"
# После исчерпания ретраев счётчик сбрасывается только activity. Если проверка
# installed стоит раньше вызова, смена темы при неустановленном плагине не
# запустит повтор — recovery, обещанный комментарием, не работает.
# noteActivity теперь вызывается после сравнения с applied-theme, в
# themeCheckTimer: собственный reapply плагина не должен сбрасывать backoff.
check 'Service: activity до guard installed' \
  bash -c '
    s=$(sed -n "/id: themeCheckTimer/,/^  }/p" "$1")
    a=$(grep -n "noteActivity()" <<<"$s" | head -1 | cut -d: -f1)
    g=$(grep -n "if (!root.installed) return" <<<"$s" | head -1 | cut -d: -f1)
    test -n "$a" && test -n "$g" && test "$a" -lt "$g"
  ' _ "$ROOT/Service.qml"
# Сравнение с applied-theme не должно зависеть от «гарантированных» 150 мс:
# пока FileView не дочитал перезаписанный файл, решение откладывается.
check 'Service: themeCheck ждёт загрузки applied-theme' \
  bash -c '
    s=$(sed -n "/id: themeCheckTimer/,/^  }/p" "$1")
    grep -qF "appliedViewDirty" <<<"$s" &&
    grep -qF "themeCheckTimer.restart()" <<<"$s"
  ' _ "$ROOT/Service.qml"
check 'Service: activity перезаводит таймер ретраев' \
  bash -c '
    s=$(sed -n "/function noteActivity/,/^  }/p" "$1")
    grep -q "retryTimer.restart()" <<<"$s"
  ' _ "$ROOT/Service.qml"
# Ревью маркетплейса: state-копию uninstall.sh нельзя исполнять до проверки.
check 'Service: unload проверяет state-скрипт до exec' \
  bash -c '
    s=$(sed -n "/Component.onDestruction:/,/^  }/p" "$1")
    v=$(grep -n "sha256sum" <<<"$s" | head -1 | cut -d: -f1)
    e=$(grep -n "exec bash" <<<"$s" | head -1 | cut -d: -f1)
    test -n "$v" && test -n "$e" && test "$v" -lt "$e"
  ' _ "$ROOT/Service.qml"
# Watchdog, короче легитимной работы CLI, убивает процесс и теряет результат.
# Эксперимент: install watchdog 300 мс против install 900 мс -> marker не создан.
# Лимиты должны считаться из тех же env-переменных, что и clamp_timeout в CLI.
check 'Service: watchdog-и считаются из CLI-таймаутов' \
  bash -c '
    test "$(grep -c "Watchdog.interval = root.cliBudget \* 1000" "$1")" -eq 2 &&
    grep -q "OMARCHY_ACCENT_MATUGEN_TIMEOUT" "$1" &&
    grep -q "OMARCHY_ACCENT_THEME_TIMEOUT" "$1" &&
    ! grep -q "interval = 120000" "$1" &&
    ! grep -q "interval = 660000" "$1"
  ' _ "$ROOT/Service.qml"
# Читаем само выражение из Service.qml: старая проверка считала константы
# в тесте и проходила даже при `cliBudget: 5`.
check 'Service: cliBudget строится из CLI-таймаутов с запасом' \
  bash -c '
    e=$(sed -n "/readonly property int cliBudget:/,/cliTimeout(\"OMARCHY_ACCENT_THEME_TIMEOUT\"/p" "$1" | tr "\n" " ")
    grep -Fq "sourceCountBudget: 16" "$1" &&
    grep -Fq "(sourceCountBudget + 4) * cliTimeout(\"OMARCHY_ACCENT_MATUGEN_TIMEOUT\", 20" <<<"$e" &&
    grep -Fq "cliTimeout(\"OMARCHY_ACCENT_THEME_TIMEOUT\", 180" <<<"$e" &&
    grep -Fq "+ 60 + 100" <<<"$e" &&
    # Худший путь: (N+4) matugen-вызовов + theme set + 2 flock по 30 с.
    # Старая формула (16 * matugen + theme + 100) была короче худшего пути.
    test $((16 * 20 + 180 + 100)) -lt $(((16 + 4) * 20 + 180 + 60)) &&
    test $(((16 + 4) * 20 + 180 + 60 + 100)) -ge $(((16 + 4) * 20 + 180 + 60))
  ' _ "$ROOT/Service.qml"
# Обе точки входа считают бюджет одинаково: иначе панель и сервис будут
# прерывать одну и ту же команду в разные моменты.
check 'BarWidget и Service: одинаковая формула cliBudget' \
  bash -c '
    for f in "$1/Service.qml" "$1/BarWidget.qml"; do
      grep -Fq "sourceCountBudget: 16" "$f" || exit 1
      grep -Fq "(sourceCountBudget + 4) * cliTimeout(\"OMARCHY_ACCENT_MATUGEN_TIMEOUT\", 20" "$f" || exit 1
      grep -Fq "+ 60 + 100" "$f" || exit 1
    done
  ' _ "$ROOT"
check 'Service: periodic stat защищён timeout' \
  grep -q "timeout --kill-after=5s 5 stat" "$ROOT/Service.qml"

# BarWidget не должен показывать дробный/запредельный индекс как выбранный.
check 'BarWidget: active ограничен и округлён' \
  grep -q 'Math.floor(Number(r.active))' "$ROOT/BarWidget.qml"

# Регрессия: watchdog завершения обязан убивать зависший процесс. Без
# p.running=false busy() остаётся true и панель навсегда теряет pick/mode,
# хотя сам watchdog уже показал ошибку.
check 'BarWidget: watchdog завершения снимает running' \
  bash -c '
    s=$(sed -n "/id: applyDoneWatchdog/,/^  }/p" "$1")
    grep -q "p.running = false" <<<"$s"
  ' _ "$ROOT/BarWidget.qml"
# Статичный интервал перезаписывается в run() — мёртвый код и источник
# рассинхрона с таймаутами CLI (было 330000 при бюджете 330 с).
check 'BarWidget: нет захардкоженного интервала watchdog' \
  bash -c '! grep -q "interval: 330000" "$1"' _ "$ROOT/BarWidget.qml"
# `Style` используется в панели без префикса и живёт в qs.Commons: удаление
# неалиасированного импорта ломает GUI (ReferenceError: Style is not defined).
check 'BarWidget: импорт qs.Commons для Style на месте' \
  bash -c '
    grep -qx "import qs.Commons" "$1" &&
    grep -qx "import qs.Commons as Commons" "$1" &&
    grep -q "Style\." "$1"
  ' _ "$ROOT/BarWidget.qml"
# Поздний stderr не должен перетирать ошибку, уже показанную watchdog'ом.
check 'BarWidget: stderr не перетирает финализированную ошибку' \
  bash -c '
    grep -q "if (pickProc.finalized) return" "$1" &&
    grep -q "if (setModeProc.finalized) return" "$1"
  ' _ "$ROOT/BarWidget.qml"
# Фокус должен сохранять выбранный режим при изменении числа образцов.
check 'BarWidget: фокус пересчитывается при смене rows' \
  bash -c '
    grep -q "function syncFocusRange" "$1" &&
    grep -q "onRowsWatchChanged" "$1" &&
    grep -q "Accessible.name" "$1"
  ' _ "$ROOT/BarWidget.qml"
# Install не должен запускать второй sync из-за не сброшенного pending.
check 'Service: pending сбрасывается после успешного install' \
  bash -c '
    s=$(sed -n "/function finishInstall/,/^  }/p" "$1")
    grep -q "root.pending = false" <<<"$s"
  ' _ "$ROOT/Service.qml"

# watchdog в QML шлёт лишь SIGTERM: процесс с trap "" TERM остаётся running=true
# и вечно держит панель/ретраи. Команды обёрнуты в timeout --kill-after, а
# гейтинг идёт по своим флагам, а не по Process.running.
check 'обе точки входа: команды обёрнуты в timeout --kill-after' \
  bash -c '
    for f in "$1/Service.qml" "$1/BarWidget.qml"; do
      test "$(grep -c "kill-after=2s" "$f")" -ge 2 || exit 1
    done
  ' _ "$ROOT"
check 'Service: ретраи и sync гейтятся installing/syncing, не running' \
  bash -c '
    grep -q "if (root.installing)" "$1" &&
    grep -q "else if (root.syncing)" "$1" &&
    grep -q "if (root.syncing) { root.pending = true" "$1"
  ' _ "$ROOT/Service.qml"
check 'BarWidget: busy() гейтится applyCount, не running' \
  bash -c '
    grep -q "function busy() { return root.applyCount > 0 }" "$1" &&
    ! grep -q "function busy().*running" "$1"
  ' _ "$ROOT/BarWidget.qml"
# Задержанный stderr/exited от предыдущей операции не должен финализировать
# новую: run() НЕ сбрасывает finalized, это делает только onStarted.
check 'BarWidget: run() не сбрасывает finalized (защита от stale-событий)' \
  bash -c '
    s=$(sed -n "/function run(proc, args)/,/^  }/p" "$1")
    ! grep -q "finalized = false" <<<"$s"
  ' _ "$ROOT/BarWidget.qml"
check 'BarWidget: onStarted сбрасывает finalized' \
  bash -c 'test "$(grep -c "finalized = false" "$1")" -ge 2' _ "$ROOT/BarWidget.qml"
# Фиксированные сообщения хранятся ключами и переводятся в биндинге: иначе
# открытая ошибка остаётся на старом языке после смены локали.
check 'BarWidget: ошибки локализуются через trError' \
  bash -c '
    grep -q "function trError(s)" "$1" &&
    grep -q "readonly property string error: root.trError" "$1" &&
    grep -q "root.sourceError = \"error.colors\"" "$1" &&
    grep -q "root.finish(pickProc.exitCode, \"error.apply\"" "$1" &&
    grep -q "root.finish(setModeProc.exitCode, \"error.mode\"" "$1"
  ' _ "$ROOT/BarWidget.qml"
# Фокус не должен останавливаться на неактивных элементах и съезжать с
# исчезнувшего образца на кнопку режима.
check 'BarWidget: фокус пропускает неинтерактивные элементы' \
  bash -c '
    grep -q "function interactiveAt(i)" "$1" &&
    grep -q "if (panel.interactiveAt(next)) break" "$1" &&
    grep -q "panel.focusIndex = newRows - 1" "$1" &&
    grep -q "function onLockedChanged()" "$1"
  ' _ "$ROOT/BarWidget.qml"
# PanelKeyCatcher.accept'ит Tab сам: без onTabRequested клавиша пропадала и не
# переключала панель, и не уходила во встроенную навигацию.
check 'BarWidget: Tab переключает панель' \
  grep -Fq 'onTabRequested: function(direction) { root.switchPanel(direction) }' "$ROOT/BarWidget.qml"
# Backend sources может быть убит watchdog'ом: задержанные streamFinished/exited
# от старого процесса должны отбрасываться по generation, иначе они закрывают
# уже новое чтение, а его корректное завершение игнорируется.
check 'BarWidget: sources защищён generation от stale-событий' \
  bash -c '
    grep -q "property int generation: 0" "$1" &&
    test "$(grep -c "activeGeneration !== sourcesProc.generation" "$1")" -ge 3 &&
    grep -q "sourcesProc.generation++" "$1" &&
    grep -q "sourcesProc.activeGeneration = sourcesProc.generation" "$1"
  ' _ "$ROOT/BarWidget.qml"
# Таймеры отложенного чтения не должны запускать тяжёлый CLI после закрытия
# панели: watchStatus() гейтит только момент события, а не момент срабатывания.
check 'BarWidget: отложенное чтение гейтится opened' \
  bash -c '
    test "$(grep -c "onTriggered: if (root.opened) root.refresh()" "$1")" -ge 2
  ' _ "$ROOT/BarWidget.qml"

report
