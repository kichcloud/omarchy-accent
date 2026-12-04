# Omarchy Accent

Палитра активной темы Omarchy из текущих обоев. Плагин пишет только
пользовательский оверлей `~/.config/omarchy/themes/<тема>/` и не меняет
стоковые файлы Omarchy.

`preview.png` — стилизованная иллюстрация виджета, не скриншот.

## Происхождение

Плагин — форк [omarchy-wallpaper-colors](https://github.com/adityamiskin/omarchy-wallpaper-colors)
авторства Aditya Miskin (MIT, исходная лицензия сохранена в `LICENSE`).
Корневая git-история апстрима сохранена до коммита `3f78fbe`, а последующие
доработки сжаты в логические коммиты. Все доработки после форка — код, тесты и
документация — выполнялись исключительно ИИ-агентом OpenCode, без ручного
редактирования.

## Возможности

- **Акцент из обоев.** `matugen` извлекает цвета и строит `colors.toml`. Выбор
  запоминается для конкретного файла обоев и восстанавливается при возврате
  к прежним обоям. Видео-обои (`mp4`, `m4v`, `mov`, `webm`, `mkv`, `avi`)
  поддерживаются: плагин извлекает один кадр и передаёт его `matugen`, а
  выбор по-прежнему привязан к самому видеофайлу.
- **Выбор акцента и режима.** Кружки в панели выбирают цвет, «Тема по
  умолчанию» снимает перекраску, `Авто / Тёмная / Светлая` фиксируют палитру.
  Авто определяется по яркости исходных цветов обоев.
- **Экран логина.** При наличии `magick` генерируются `unlock.png` и
  `preview-unlock.png`. Кнопка применяет их стоковой командой
  `omarchy-plymouth-set-by-theme` к Plymouth и SDDM. Точка на кнопке означает,
  что ассеты нужно применить заново.
- **Надёжная работа.** `FileView` для правок файлов и лёгкий опрос отпечатка
  обоев для подмены симлинка (`ln -nsf` не даёт события `FileView`), `flock` для
  состояния, таймауты на внешние команды, ретрай после сбоя, миграции и
  самовосстановление state. Ошибка видна в панели и не стирается при её открытии.
- **Кэш.** Источники и палитры кэшируются по пути, mtime, размеру и inode
  обоев; смена режима и повторный выбор не декодируют обои заново.
- **Локализация.** `en.json` и `ru.json`, для остальных языков — английский
  fallback.

Плагин не управляет курсором, прозрачностью, блюром, OSD, Discord, Steam,
OpenCode или Folio — это остаётся за Omarchy и другими плагинами.

## Установка

```bash
omarchy plugin add https://github.com/kichcloud/omarchy-accent.git --enable
```

ID плагина — `io.github.kichcloud.omarchy-accent`. Если у вас установлена
старая версия с ID `omarchy-accent`, сначала удалите её командой
`omarchy plugin remove omarchy-accent` — она вернёт исходную тему, затем
выполните команду выше.

Нужны `matugen`, `jq`, `flock`, `sha256sum`, `timeout`, `bash`, `stat`
(из `coreutils`). Две опциональные зависимости: `magick` (ImageMagick) —
только для ассетов экрана логина; `ffmpegthumbnailer` (или `ffmpeg` с
`ffprobe`) — только для видео-обоев. Без них основные возможности работают
как раньше, а предупреждение показывается один раз. Python и сборочные
зависимости не нужны.

## Использование

Открой виджет **Omarchy Accent** в баре:

- кружки — доступные акценты, первый соответствует цвету обоев;
- «Тема по умолчанию» — удаляет оверлей и возвращает цвета темы;
- `Авто / Тёмная / Светлая` — режим палитры;
- «Применить акцент» — два нажатия (второе подтверждает пересборку initramfs)
  открывают плавающий терминал со стоковой командой. Пароль запрашивает
  Omarchy: плагин не добавляет своих правил `NOPASSWD`.

Для темы из git-репозитория перекраска отключена. Экран блокировки отдельной
кнопки не требует — он часть Quickshell и получает цвета через IPC.

## Как это работает

`omarchy theme set` сначала применяет стоковую тему, затем накладывает файлы
из `~/.config/omarchy/themes/<slug>/`. Плагин пишет туда `colors.toml`, а при
`magick` — ещё `unlock.png` и `preview-unlock.png`. Сервис следит за
`current/theme.name` через `FileView`, а подмену симлинка
`current/background` ловит опросом `stat -L` (mtime, размер, inode): `FileView`
за симлинком видит разрешённый файл и пропускает `ln -nsf`. Содержимое обоев в
память shell не читается. При смене файла пересобирается кэш, при смене
режима — только палитры. Переприменение темы идёт с
`OMARCHY_THEME_SKIP_BACKGROUND=1`, чтобы не сбрасывать обои пользователя.

Индикатор логина сравнивает хэш палитры, с которой сгенерированы ассеты
(`managed.json: asset_palette`), с текущим `colors.toml`, а затем mtime оверлея
и Plymouth `logo.png`. Пока панель открыта, `FileView` обновляет индикатор без
переоткрытия.

## Удаление

```bash
omarchy plugin remove io.github.kichcloud.omarchy-accent
```

У плагинов Omarchy нет хуков удаления: команда сначала выключает плагин и
выгружает сервис, затем удаляет каталог. При выгрузке сервис запускает
копию `uninstall.sh` из state — она переживает удаление каталога. Скрипт
проверяет через `omarchy-shell shell listPlugins`, что плагин действительно
выключен, и ничего не трогает при выходе из сессии. `omarchy plugin disable`
делает то же, но оставляет каталог плагина.

Если восстановить файл не удалось, состояние сохраняется, причина пишется в
`last-error`. Если плагин установлен копией каталога, а не git-URL, штатная
команда оставляет `~/.config/omarchy/plugins/.<id>.bak.*` — это поведение
самого Omarchy.

## Состояние

`~/.local/state/omarchy/io.github.kichcloud.omarchy-accent/`: `mode`, `off`, `picks.json`,
`sources.json`, `managed.json` (backup, hash, image, `assets`, `asset_palette`),
`backups/`, `install-version`, `schema-version`, `last-error`, `missing-*`.

Путь можно переопределить только переменной `OMARCHY_ACCENT_STATE_DIR`, и только
на этот же каталог: общий `STATE_DIR` из окружения игнорируется, а при любом
неожидаемом пути uninstall отказывается удалять что-либо. Перед удалением
проверяется маркер `install-version`.

## Проверки

```bash
bash tests/test_shell_behavior.sh
bash tests/test_install_uninstall.sh
bash tests/test_login_assets.sh
bash tests/test_video_frames.sh
bash tests/test_hardening.sh
omarchy plugin validate .
```

Тесты используют временный `HOME` и заглушки внешних команд, живые конфиги
не трогаются.

## Что нельзя менять

Контракт плагина с Omarchy и состояние пользователя. Изменение любого пункта
ломает перекраску, обновление или удаление.

- **`manifest.json`: `id`, `kinds`, `entryPoints`.** `id` —
  `io.github.kichcloud.omarchy-accent`; точки входа — `Service.qml` и `BarWidget.qml`.
  По этим именам Omarchy запускает плагин и хранит его настройки.
- **Имена и пути точек входа.** `Service.qml`, `BarWidget.qml`, `bin/install`,
  `bin/wallpaper-colors`, `bin/uninstall`, `bin/login-assets`,
  `bin/colors.jq`, `bin/mode.jq` вызываются по этим путям. При переименовании
  нужно поправить вызовы в QML и скриптах.
- **Формат оверлея темы.** Только
  `~/.config/omarchy/themes/<slug>/{colors.toml,unlock.png,preview-unlock.png}`.
  Нельзя писать в `/usr/share/omarchy/themes`, `current/theme` напрямую или в
  `/usr/share/{plymouth,sddm}/themes/omarchy` — это перезапишется при
  следующем `omarchy theme set`. Все три файла учитываются в `managed.json`.
- **Пути состояния Omarchy.** `theme.name` содержит slug темы, `background` —
  ссылку на существующий файл обоев. Имя темы проверяется перед использованием
  как имя каталога.
- **Каталог состояния и копия `uninstall.sh`.** Она должна оставаться
  самодостаточной и не читать каталог плагина: `omarchy plugin remove`
  удаляет каталог, а очистка идёт уже после. `install` обновляет копию до
  early-exit по версии. При смене формата `sources.json` увеличивайте
  `cache_schema` (сейчас `2`), иначе старый кэш переиспользуется.
- **`managed.json: asset_palette`.** Хэш `colors.toml`, с которого сделаны
  ассеты. Без него индикатор логина не отличит смену акцента от неопубликованных
  ассетов. Поле заполняется при генерации и восстанавливается старыми записями.
- **Очистка при выгрузке.** `Component.onDestruction` в `Service.qml` вызывает
  `uninstall.sh --on-unload`, а скрипт проверяет, что плагин выключен. Без
  проверки выход из сессии сбрасывал бы палитру; без вызова после
  `omarchy plugin remove` остались бы state и оверлеи.
- **Маркер git-темы.** `~/.config/omarchy/themes/<slug>/.git` — сигнал
  «не перекрашивать», в том числе через symlink.
- **CLI `matugen`.** `matugen image --show-source-colors` для цветов и
  `matugen color hex --dry-run --json hex` для палитры; фолбэк —
  `matugen image --source-color-index`. При смене формата вывода правятся
  `bin/wallpaper-colors` и `bin/colors.jq`.
- **Видео-обои.** `matugen` не умеет открывать mp4 (падает в `material-colors`
  при определении формата), поэтому `resolve_matugen_image()` извлекает кадр
  на 10% и кэширует его в `$state/frames` по пути + mtime + размеру + inode
  видео. В `matugen` уходит кадр, а `$image` остаётся видео: кэш палитр,
  `picks.json` и `managed.json` ключуются по видеофайлу. Конвертер —
  `ffmpegthumbnailer` (как в стоковом `omarchy-menu-images`), фолбэк —
  `ffmpeg` + `ffprobe`. Кадр проверяется на симлинки, запись идёт через
  temp + `mv`.
- **Режим переприменения.** `OMARCHY_THEME_SKIP_BACKGROUND=1` обязателен при
  `omarchy theme set` из плагина — иначе сбросится обои пользователя.
- **Логика watcher'ов.** `Service.qml` не должен дёргать sync, пока он уже
  идёт: `reapply` сам переписывает `theme.name`, и это зациклилось бы. Настоящая
  смена темы ловится через `background`. Ретрай после сбоя ограничен тремя
  попытками.
- **Индикатор логина.** `sources` обязан отдавать `login_pending` и
  `last_error`; `BarWidget` следит за `managed.json`, `last-error` и
  `$PLYMOUTH_THEME_DIR/logo.png`. Проверка Plymouth/SDDM идёт только по mtime
  и хэшу палитры, без запроса прав root и без записи в `/usr/share`.
- **Границы привилегий.** Никаких `NOPASSWD`, sudoers, демонов и записи в
  `/usr/share` со стороны плагина: Apply открывает плавающий терминал со
  стоковой командой Omarchy.
