.pragma library

// Decimal units, as data plans are sold in.
function bytes(count) {
  var units = ["B", "KB", "MB", "GB", "TB"]
  var value = Math.max(0, Number(count) || 0)
  var unit = 0
  while (value >= 999.5 && unit < units.length - 1) {
    value /= 1000
    unit++
  }
  return (unit > 0 && value < 9.95 ? value.toFixed(1) : Math.round(value)) + " " + units[unit]
}
