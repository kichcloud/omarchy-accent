# Maps `matugen image --json hex` onto an Omarchy colors.toml. Args: $mode ("dark" | "light").

def tone(p; t): .palettes[p][t].color;
def mod($n): . - $n * (. / $n | floor);
def clamp($lo; $hi): [[., $lo] | max, $hi] | min;
def rgb: ltrimstr("#") | [range(0; 6; 2) as $i | .[$i:$i + 2] | explode | map(if . >= 97 then . - 87 elif . >= 65 then . - 55 else . - 48 end) | (.[0] * 16 + .[1]) / 255];
def hsl:
  rgb | (max - min) as $d | ((max + min) / 2) as $l | . as [$r, $g, $b]
  | [(if $d == 0 then 0 elif max == $r then ($g - $b) / $d elif max == $g then ($b - $r) / $d + 2 else ($r - $g) / $d + 4 end * 60 | mod(360)),
     (if $d == 0 then 0 else $d / (1 - (2 * $l - 1 | fabs)) end), $l];
def hex:
  . as [$h, $s, $l] | ($s * ([$l, 1 - $l] | min)) as $a
  | [(0, 8, 4) | (. + $h / 30 | mod(12)) as $k | $l - $a * ([$k - 3, 9 - $k, 1] | min | clamp(-1; 1)) | . * 255 | round]
  | "#" + (map("0123456789abcdef" as $x | $x[. / 16 | floor:(. / 16 | floor) + 1] + $x[mod(16):mod(16) + 1]) | join(""));
def luminance: rgb | map(if . <= 0.04045 then . / 12.92 else (. + 0.055) / 1.055 | pow(.; 2.4) end) | .[0] * 0.2126 + .[1] * 0.7152 + .[2] * 0.0722;

# Поднимает светность, пока текст не станет читаемым на этом фоне (WCAG).
# Яркость фона вычисляется один раз: раньше luminance($bg) пересчитывалась
# на каждой итерации range() для каждого из ~16 цветов.
def readable($bg; $ratio):
  ($bg | luminance) as $bl
  | def c($cl): [$cl, $bl] | sort | (.[1] + 0.05) / (.[0] + 0.05);
    if (luminance | c(.)) >= $ratio then . else
      hsl as [$h, $s, $l] | (if $bl > 0.18 then -0.02 else 0.02 end) as $step
      | first(range(1; 50) | [$h, $s, ($l + . * $step | clamp(0; 1))] | hex
              | select((luminance | c(.)) >= $ratio))
        // (if $step < 0 then "#000000" else "#ffffff" end)
    end;

# Поверхности строятся из оттенка обоев, а не из почти ахроматических
# нейтральных тонов matugen 4.x: иначе тёмная тема выглядит просто чёрной.
def tinted($h; $s; $l): [$h, $s, $l] | hex;

. as $m
| ($m.colors.source_color[$mode].color | hsl) as [$sh, $ss]
| ($ss * 0.55 | clamp(0.16; 0.42)) as $sf
| ($sf * 0.35 | clamp(0.05; 0.14)) as $tf
| (if $mode == "light" then {
    background: tinted($sh; $sf * 0.55; 0.93),
    dark_background: tinted($sh; $sf * 0.55; 0.93),
    darker_background: tinted($sh; $sf * 0.60; 0.86),
    lighter_background: tinted($sh; $sf * 0.45; 0.97),
    foreground: tinted($sh; $tf; 0.12),
    light_foreground: tinted($sh; $tf; 0.24),
    bright_foreground: "#000000",
    dark_foreground: tinted($sh; $sf * 0.8; 0.45),
    selection: (tone("primary"; "90") | ascii_downcase),
    muted: tinted($sh; $sf * 0.7; 0.55)
  } else {
    background: tinted($sh; $sf; 0.14),
    dark_background: tinted($sh; $sf; 0.10),
    darker_background: tinted($sh; $sf; 0.06),
    lighter_background: tinted($sh; $sf * 0.9; 0.22),
    foreground: tinted($sh; $tf; 0.92),
    light_foreground: tinted($sh; $tf; 0.96),
    bright_foreground: "#ffffff",
    dark_foreground: tinted($sh; $sf * 0.7; 0.56),
    selection: (tone("primary"; "40") | ascii_downcase),
    muted: tinted($sh; $sf * 0.75; 0.50)
  } end) as $base
| $base.background as $bg

# Канонические ANSI-оттенки слегка сдвинуты к оттенку обоев. Оттенок и
# насыщенность уже вычислены выше как $sh/$ss — второй hsl не нужен.
| $sh as $hue
| ($ss * 0.9 + 0.15 | clamp(0.42; 0.78)) as $sat
| (if $mode == "dark" then [0.70, 0.77, 1.08] else [0.42, 0.34, 1.12] end) as [$lit, $brightlit, $brightsat]
| {red: [2, 1, 1], orange: [28, 1, 1.02], yellow: [48, 1, 1.05], green: [122, 0.92, 1],
   cyan: [186, 0.95, 0.98], blue: [218, 1, 0.98], magenta: [292, 0.95, 1]}
| with_entries(.value as [$h, $s, $l]
    | ($hue - $h + 540 | mod(360) - 180 | . * 0.15 | clamp(-15; 15) | . + $h | mod(360)) as $h
    | [{key, value: [$h, $s * $sat, ($lit * $l | clamp(0.05; 0.95))] | hex | readable($bg; 4.5)},
       {key: "bright_\(.key)", value: [$h, ($s * $sat * $brightsat | clamp(0; 1)), ($brightlit * $l | clamp(0.05; 0.95))] | hex | readable($bg; 4.5)}][])
  as $ansi

| {mode: $mode, accent: ($m.colors.primary[$mode].color | readable($bg; 3) | ascii_downcase)}
  + $base
  + {foreground: ($base.foreground | readable($bg; 7)), dark_foreground: ($base.dark_foreground | readable($bg; 3))}
  + $ansi
# Первой строкой отдаём тот же accent, который реально попадёт в colors.toml:
# raw primary мог быть сильнее изменён readable() ради контраста, и образец
# в панели тогда врал пользователю. Один jq на цвет, как и раньше.
# Вывод matugen — внешние данные. Проверяем ВСЕ значения, а не только первый
# образец: selection берётся из палитры напрямую и без этой проверки мог внести
# в colors.toml произвольные строки (вплоть до новых TOML-ключей).
| if ([to_entries[] | select(.key != "mode") | .value
       | (type == "string" and test("^#[0-9a-fA-F]{6}$"))] | all | not)
  then error("colors.jq: invalid color in palette") else . end
| .accent, (to_entries[] | "\(.key) = \"\(.value)\"")
