// Декодируем только корректные %XX-последовательности: буквальный '%' в каталоге
// установки не должен бросать URIError и выключать сервис/панель.
function localPath(url) {
  var s = String(url).replace(/^file:\/\//, "")
  return s.replace(/%(?:[0-9A-Fa-f]{2})+/g, function(seq) {
    try { return decodeURIComponent(seq) } catch (e) { return seq }
  })
}
