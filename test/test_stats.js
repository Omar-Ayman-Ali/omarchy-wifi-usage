// Run with: node test/test_stats.js
const assert = require("node:assert")
const fs = require("node:fs")
const path = require("node:path")

function load(file, names) {
  const code = fs.readFileSync(path.join(__dirname, "..", file), "utf8").replace(".pragma library", "")
  return new Function(code + "; return {" + names + "}")()
}
const S = load("Stats.js", "summarize, topApps, niceMax, change")
const F = load("Format.js", "bytes, percent")

const details = {
  starts: [0, 10],
  series: [
    { network: "A", app: "x", rx: [100, 50], tx: [1, 2] },
    { network: "B", app: "x", rx: [10, 0], tx: [0, 0] },
    { network: "A", app: "y", rx: [0, 300], tx: [0, 0] },
    { network: "A", app: "", rx: [40, -10], tx: [0, 0] }
  ],
  previous: [{ network: "A", app: "x", rx: 75, tx: 6 }, { network: "B", app: "x", rx: 5, tx: 0 }]
}

let s = S.summarize(details, null, null)
assert.deepEqual([s.rx, s.tx, s.totalRx, s.totalTx, s.peak], [[150, 340], [1, 2], 490, 3, 1])
assert.deepEqual(s.apps.map(a => [a.name, a.rx]), [["y", 300], ["x", 160], ["", 30]])
assert.deepEqual(s.before, { rx: 80, tx: 6 })
assert.deepEqual(S.topApps(s, 0, 3), [{ name: "x", bytes: 111 }])

s = S.summarize(details, "A", "x")
assert.deepEqual([s.rx, s.totalRx, s.all, s.apps.length, s.before.rx], [[100, 50], 150, 483, 3, 75])
assert.equal(S.summarize(details, "A", "").rx[1], 0)
assert.equal(S.summarize({ starts: [0], series: [], previous: null }, null, null).peak, -1)

assert.deepEqual([0, 1, 1.5e9, 4.1e6, 1e9, 9.9].map(S.niceMax), [1000, 1, 1.5e9, 6e6, 1e9, 10])
assert.deepEqual([S.change(120, 100), S.change(80, 100), S.change(100, 100), S.change(5, 0), S.change(2000, 100)],
  ["20% more", "20% less", "the same", "", "20× as much"])
assert.deepEqual([F.percent(1, 1000), F.percent(1, 2), F.percent(0, 0)], ["<1%", "50%", "0%"])
assert.equal(F.bytes(999600), "1.0 MB")
const A = load("Apps.js", "sorted, find, label")
const apps = [{ name: "", rx: 99, tx: 99 }, { name: "zed", rx: 5, tx: 1 }, { name: "x.beta", rx: 1, tx: 8 }, { name: "cat", rx: 4, tx: 1 }]
const order = by => A.sorted(apps, by, n => n === "x.beta" ? "Beta" : n).map(a => a.name)
assert.deepEqual(order("total"), ["x.beta", "zed", "cat", ""])
assert.deepEqual(order("rx"), ["zed", "cat", "x.beta", ""])
assert.deepEqual(order("tx"), ["x.beta", "cat", "zed", ""])
assert.deepEqual(order("name"), ["x.beta", "cat", "zed", ""])
assert.equal(apps[0].name, "")
const desktop = { applications: { values: [{ name: "Foo", command: ["/usr/bin/foo-bin", "%U"] }] }, byId: () => null, heuristicLookup: () => null }
assert.deepEqual([A.label(desktop, "foo-bin"), A.label(desktop, "bar"), A.label(desktop, "")], ["Foo", "bar", ""])
console.log("ok")
