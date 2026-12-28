.pragma library

// Turns the collector's details into what the graphs show. `network` and `app`
// narrow it down; null means all of them. (An empty app name is "Other".)
function summarize(details, network, app) {
  var slots = details.starts.length
  var out = { rx: zeros(slots), tx: zeros(slots), totalRx: 0, totalTx: 0, all: 0, apps: [], peak: -1, before: null }
  var apps = ({})
  for (var i = 0; i < details.series.length; i++) {
    var series = details.series[i]
    if (network !== null && series.network !== network) continue
    var key = "a:" + series.app
    if (!apps[key]) apps[key] = { name: series.app, rx: 0, tx: 0, rxs: zeros(slots), txs: zeros(slots) }
    for (var s = 0; s < slots; s++) {
      apps[key].rxs[s] += series.rx[s]
      apps[key].txs[s] += series.tx[s]
      apps[key].rx += series.rx[s]
      apps[key].tx += series.tx[s]
      if (app !== null && series.app !== app) continue
      out.rx[s] += series.rx[s]
      out.tx[s] += series.tx[s]
    }
  }
  var raw = 0
  for (var name in apps) {
    var entry = apps[name]
    raw += entry.rx + entry.tx
    // "Other" can be negative for a moment, as a correction.
    entry.rx = Math.max(0, entry.rx)
    entry.tx = Math.max(0, entry.tx)
    if (entry.rx + entry.tx > 0) out.apps.push(entry)
  }
  out.all = Math.max(0, raw)
  out.apps.sort(function(a, b) {
    return (a.name === "") - (b.name === "") || (b.rx + b.tx) - (a.rx + a.tx) || (a.name < b.name ? -1 : 1)
  })
  out.totalRx = Math.max(0, sum(out.rx))
  out.totalTx = Math.max(0, sum(out.tx))
  for (var n = 0; n < slots; n++) {
    out.rx[n] = Math.max(0, out.rx[n])
    out.tx[n] = Math.max(0, out.tx[n])
    if (out.rx[n] + out.tx[n] > (out.peak < 0 ? 0 : out.rx[out.peak] + out.tx[out.peak])) out.peak = n
  }
  if (details.previous) {
    out.before = { rx: 0, tx: 0 }
    for (var p = 0; p < details.previous.length; p++) {
      var past = details.previous[p]
      if (network !== null && past.network !== network || app !== null && past.app !== app) continue
      out.before.rx += past.rx
      out.before.tx += past.tx
    }
  }
  return out
}

// The apps that moved the most in one slot, named ones only.
function topApps(summary, slot, count) {
  return summary.apps
    .map(function(a) { return { name: a.name, bytes: a.rxs[slot] + a.txs[slot] } })
    .filter(function(a) { return a.name !== "" && a.bytes > 0 })
    .sort(function(a, b) { return b.bytes - a.bytes })
    .slice(0, count)
}

// The next round number up, so that it and its half make good axis labels.
function niceMax(value) {
  if (!(value > 0)) return 1000
  var base = Math.pow(10, Math.floor(Math.log(value) / Math.LN10 + 1e-9))
  var steps = [1, 1.5, 2, 3, 4, 6, 8, 10]
  for (var i = 0; i < steps.length; i++)
    if (value <= steps[i] * base * (1 + 1e-9)) return steps[i] * base
  return 10 * base
}

// "20% more" than before, or "" when there is nothing to compare.
function change(now, before) {
  if (!(before > 0)) return ""
  var ratio = now / before
  if (ratio >= 10) return Math.round(ratio) + "× as much"
  var percent = Math.round(Math.abs(ratio - 1) * 100)
  return percent === 0 ? "the same" : percent + "% " + (ratio > 1 ? "more" : "less")
}

function zeros(count) {
  var out = []
  for (var i = 0; i < count; i++) out.push(0)
  return out
}

function sum(values) {
  return values.reduce(function(a, b) { return a + b }, 0)
}
