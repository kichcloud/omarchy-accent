#!/usr/bin/env bash
# Общие примитивы плагина. Подключается через source, не запускается напрямую.
# Публичный API: bin/install, bin/wallpaper-colors, bin/uninstall.

PLUGIN_STATE_NAME=io.github.kichcloud.omarchy-accent
PLUGIN_ID_MARKER=plugin-id

canonical_path() {
  if command -v realpath >/dev/null 2>&1; then
    realpath -m -- "$1"
  else
    printf '%s\n' "$1"
  fi
}

# Корень состояния Omarchy строим лексически из канонического HOME. Общий
# STATE_DIR игнорируется намеренно: он не принадлежит плагину и может быть
# унаследован от другой программы, в том числе указывать на $HOME.
HOME_ROOT=$(canonical_path "$HOME") || exit 1
EXPECTED_STATE_DIR=$HOME_ROOT/.local/state/omarchy/$PLUGIN_STATE_NAME
STATE_DIR=${OMARCHY_ACCENT_STATE_DIR:-$EXPECTED_STATE_DIR}

# Допускаем только лексический дочерний каталог под корнем Omarchy. Симлинки
# в критических компонентах запрещены: realpath по симлинку превратил бы
# ожидаемый путь в чужой каталог, и uninstall мог бы удалить не своё.
resolve_state_dir() {
  local candidate path component
  candidate=${OMARCHY_ACCENT_STATE_DIR:-$EXPECTED_STATE_DIR}
  # Канонический переданный путь должен совпадать именно с лексическим
  # ожидаемым. Если сам ожидаемый путь — симлинк, каноническое значение
  # уведёт в цель симлинка и совпадения не будет.
  [[ $(canonical_path "$candidate") == "$EXPECTED_STATE_DIR" ]] || return 1

  path=$HOME_ROOT
  for component in .local state omarchy "$PLUGIN_STATE_NAME"; do
    path=$path/$component
    if [[ -L $path ]]; then
      return 1
    fi
  done

  # Для операций используем лексический путь, а не результат realpath.
  STATE_DIR=$EXPECTED_STATE_DIR
}

if ! resolve_state_dir; then
  echo "common: refusing unexpected state directory: $STATE_DIR" >&2
  exit 1
fi

CURRENT_DIR=$HOME/.local/state/omarchy/current
THEMES_DIR=$HOME/.config/omarchy/themes

ensure_state() { mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"; }

# Чтение маркеров версии/схемы. Отсутствующий файл — нормальная ситуация
# (первый install), читаем как пустоту. Симлинк, каталог или FIFO — нет:
# записи идут только через state_write с запретом симлинков, а чтение
# по симлинку нарушало бы ту же модель доверия.
state_get() {
  local f=$STATE_DIR/$1
  [[ -e $f || -L $f ]] || return 0
  [[ -f $f && ! -L $f ]] || {
    echo "common: refusing unreadable state file: $f" >&2
    return 1
  }
  cat "$f" 2>/dev/null || true
}

# State-файлы никогда не открываем на запись через симлинк: `>` и `>>`
# разыменовывают цель и могут урезать чужой файл. Все записи идут через
# временный файл рядом с целью + mv: mv заменяет сам путь, а не идёт по ссылке.
state_reject_symlink() {
  [[ -L $1 ]] || return 0
  echo "common: refusing symlinked state file: $1" >&2
  return 1
}

state_write() {
  local path=$1 tmp
  state_reject_symlink "$path" || return 1
  # mv заменяет путь, но если цель — каталог, он положит temp ВНУТРЬ и
  # chmod 600 применится к каталогу. Отвергаем любую необычную цель.
  [[ ! -e $path || -f $path ]] || {
    echo "common: refusing non-regular state file: $path" >&2
    return 1
  }
  tmp=$(mktemp "${path}.XXXXXX") || return 1
  if ! cat >"$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  # chmod применяем к temp ДО mv: после mv путь успели бы подменить symlink'ом,
  # и chmod 600 изменил бы режим чужого файла. rename сохраняет режим temp.
  chmod 600 -- "$tmp" 2>/dev/null || true
  if ! mv -f -- "$tmp" "$path"; then
    rm -f -- "$tmp"
    return 1
  fi
}

# Готовит lock-файл как обычный файл. Вызывающий открывает его через `<>`
# (без усечения): даже если между проверкой и открытием подменят симлинк,
# содержимое цели не пострадает.
ensure_state_file() {
  local path=$1 tmp
  if [[ ! -e $path && ! -L $path ]]; then
    tmp=$(mktemp "${path}.XXXXXX") || return 1
    if ! mv -f -- "$tmp" "$path"; then
      rm -f -- "$tmp"
      return 1
    fi
  fi
  [[ -f $path && ! -L $path ]]
}

# Имя темы используется как имя каталога и как аргумент внешних команд.
# Ведущий '-' запрещён: grep и подкоманды иначе принимают имя за опцию.
valid_theme_name() {
  # Первый символ — не точка: omarchy-theme-set отвергает имена вида `.*`,
  # поэтому оверлей для такого имени всё равно нельзя применить.
  [[ -n $1 && $1 =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ && $1 != . && $1 != .. ]]
}

# Видео-обои: тот же набор расширений, что у Omarchy и карусели обоев.
is_video_path() {
  [[ ${1,,} =~ \.(mp4|m4v|mov|webm|mkv|avi)$ ]]
}

# Путь бэкапа приходит из managed.json — это внешние данные. Разрешаем только
# абсолютный путь без `..` и обычный файл: cp по симлинку/FIFO/устройству мог
# увести чтение за пределы оверлея или заблокироваться.
safe_backup_file() {
  local p=$1 base=$STATE_DIR rel component path
  [[ $p == /* ]] || return 1
  [[ /$p/ == */../* ]] && return 1
  # Путь из managed.json — внешние данные. Читать разрешаем только обычные
  # файлы внутри state/backups: иначе подменённая запись открыла бы чтение
  # произвольного файла пользователя и скопировала бы его в colors.toml.
  [[ -n $base ]] || return 1
  [[ $p == "$base/backups/"* ]] || return 1
  # Проверяем ВСЕ компоненты пути от base до файла, а не только родителя:
  # симлинк на сам каталог backups с вложенным файлом проходил старую проверку.
  # state_dir уже проверен на симлинки в common.sh/uninstall, начинаем с него.
  rel=${p#"$base"/}
  path=$base
  while [[ -n $rel ]]; do
    component=${rel%%/*}
    [[ -n $component ]] || return 1
    path=$path/$component
    [[ ! -L $path ]] || return 1
    if [[ $rel == */* ]]; then rel=${rel#*/}; else rel=; fi
  done
  [[ -f $p && ! -L $p ]]
}

# Общая проверка «корня» из окружения: абсолютный путь без `..` и без
# симлинков в компонентах. Возвращает 1 для чужого/подменённого пути.
safe_root() {
  local p=$1
  [[ $p == /* ]] || return 1
  # `..` отвергается только как компонент пути. Подстрочная проверка
  # отклоняла бы легальные каталоги вроде /srv/my..data/omarchy.
  [[ /$p/ == */../* ]] && return 1
  while [[ $p == /* && $p != / ]]; do
    [[ ! -L $p ]] || return 1
    p=${p%/*}
  done
  return 0
}

# OMARCHY_PATH — стандартная переменная Omarchy, но унаследовать можно что
# угодно. Принимаем только безопасный абсолютный путь, иначе стоковый root.
omarchy_root() {
  local p=${OMARCHY_PATH:-/usr/share/omarchy}
  safe_root "$p" || p=/usr/share/omarchy
  # Несуществующий корень привёл бы к неверной классификации бэкапа как
  # пользовательского и к потере палитры при uninstall.
  [[ -d $p ]] || p=/usr/share/omarchy
  printf '%s\n' "$p"
}

# Каталог для block-lock'а, общего с omarchy-theme-set. Путь имеет значение:
# стоковая команда берёт ровно ${XDG_RUNTIME_DIR:-/tmp}/omarchy-theme-set.lock.
# Невалидное окружение не подменяем молча на /tmp — это разорвёт общий lock.
theme_lock_dir() {
  local p=${XDG_RUNTIME_DIR:-}
  if [[ -z $p ]]; then
    printf '%s\n' /tmp
    return 0
  fi
  if safe_root "$p" && [[ -d $p ]]; then
    printf '%s\n' "$p"
    return 0
  fi
  return 1
}

# Уведомление об отсутствующей зависимости показываем один раз на установку.
check_dep() {
  local cmd=$1 marker
  marker=$STATE_DIR/missing-$cmd
  if command -v "$cmd" >/dev/null; then
    # Зависимость установлена позже: снимаем маркер, чтобы последующий сбой
    # снова показал уведомление, а не игнорировался бы навсегда.
    rm -rf -- "$marker" 2>/dev/null || true
    return 0
  fi
  ensure_state
  # Каталог или симлинк вместо маркера: `-e` на каталоге вечно подавляет
  # уведомление, битой symlink — вечно его повторяет, а ensure_state_file
  # отказывается создавать файл. Убираем нетипичную запись и работаем дальше.
  if [[ -L $marker ]] || { [[ -e $marker ]] && [[ ! -f $marker ]]; }; then
    rm -rf -- "$marker" 2>/dev/null || true
  fi
  [[ -e $marker || -L $marker ]] && return 1
  # Маркер ставим только после УСПЕШНОЙ отправки: если уведомление упало,
  # следующий запуск повторит попылку, а не сочтёт её сделанной. Если
  # уведомлять нечем, маркер всё равно ставим — повторять нечего.
  local notified=0
  if command -v omarchy-notification-send >/dev/null; then
    if timeout --kill-after=5s 5 omarchy-notification-send -u critical \
        "Omarchy Accent: missing dependency" \
        "Install '$cmd' to enable Omarchy Accent" >/dev/null 2>&1; then
      notified=1
    fi
  else
    notified=1
  fi
  if (( notified )); then ensure_state_file "$marker" || true; fi
  return 1
}

require_deps() {
  local missing=0 dep
  for dep in "$@"; do check_dep "$dep" || missing=1; done
  return "$missing"
}

# Сообщения об ошибках идут в last-error (их читает панель) и в stderr. Имя
# темы и пути приходят из внешних файлов: ESC/control-байты меняли бы цвет и
# положение текста в панели. Таб и перевод строки сохраняем.
# (Bash не хранит NUL в переменных, поэтому 0 обрабатывать не нужно.)
sanitize_error_text() {
  LC_ALL=C tr -d '\001-\010\013\014\016-\037\177' <<<"$1"
}

log_error() {
  ensure_state
  # last-error читает панель. Не даём тексту расти бесконечно и не повторяем
  # уже записанное сообщение, даже если оно было не последней строкой.
  local message
  message=$(sanitize_error_text "$*")
  local path=$STATE_DIR/last-error line
  [[ -L $path ]] && return 0
  local -a keep=()
  if [[ -f $path ]]; then
    while IFS= read -r line; do
      [[ ${line#* } == "$message" ]] && return 0
      keep+=("$line")
    done <"$path"
  fi
  ((${#keep[@]} >= 49)) && keep=("${keep[@]: -48}")
  {
    if ((${#keep[@]} > 0)); then printf '%s\n' "${keep[@]}"; fi
    date -Is | tr -d '\n'
    printf ' %s\n' "$message"
  } | state_write "$path" || true
}

clear_error() { rm -f "$STATE_DIR/last-error"; }
