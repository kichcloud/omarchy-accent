# Определяет тёмную/светлую тему по средней яркости исходных цветов обоев.
# Вход — строки вида #rrggbb, по одной на строку. Порог совпадает с прежним
# magick-порогом 0.6, но не требует ImageMagick и не зависит от имени файла.

def lum:
  ltrimstr("#") | [range(0; 6; 2) as $i | .[$i:$i + 2] | explode | map(
    if . >= 97 then . - 87 elif . >= 65 then . - 55 else . - 48 end) | (.[0] * 16 + .[1]) / 255]
  | map(if . <= 0.04045 then . / 12.92 else ((. + 0.055) / 1.055) | pow(.; 2.4) end)
  | .[0] * 0.2126 + .[1] * 0.7152 + .[2] * 0.0722;

[split("\n")[] | select(test("^#[0-9a-fA-F]{6}$")) | lum]
| if length == 0 then "dark"
  else (add / length > 0.6) | if . then "light" else "dark" end
  end
