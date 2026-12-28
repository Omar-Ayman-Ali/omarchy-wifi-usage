import QtQuick
import Quickshell
import qs.Commons as Commons
import qs.Ui
import "Apps.js" as Apps
import "Format.js" as Format

Panel {
  id: root

  moduleName: "io.github.omar-ayman-ali.wifi-usage"
  ipcTarget: "io.github.omar-ayman-ali.wifi-usage"

  // Set by the bar. Third-party widgets have to ask for underFullscreen.
  property string fixedEdge: "center"
  property bool underFullscreen: false
  readonly property bool acceptsUnderFullscreen: true

  readonly property bool vertical: bar ? bar.vertical : false

  // Services load before or after widgets; this re-evaluates when ours does.
  readonly property var service: bar && bar.shell ? bar.shell.serviceFor(moduleName) : null
  readonly property var report: service ? service.report : null

  readonly property var ranges: [
    { value: "day", label: "Today" },
    { value: "week", label: "7 days" },
    { value: "month", label: "30 days" },
    { value: "all", label: "All" }
  ]
  readonly property string range: service ? service.range : "day"

  readonly property string order: service ? service.order : "total"

  // Networks the user opened or closed by hand. The rest follow the default:
  // the network in use open, the others closed.
  property var toggled: ({})

  // `omarchy bar set` stores a plain "true" as text.
  readonly property bool showTotal: String(setting("showTotal", false)) === "true"

  // The panel's list, one key per visible row, and what each key stands for.
  // Keys keep their rows alive while the numbers under them change.
  readonly property var rows: buildRows(report, toggled, order)
  readonly property var rowKeys: rows.map(function(row) { return row.key })
  readonly property var rowsByKey: {
    var map = ({})
    for (var i = 0; i < rows.length; i++) map[rows[i].key] = rows[i]
    return map
  }

  // Everything the keyboard can stop at below the range buttons.
  readonly property string detailsKey: "details"
  readonly property var stops: rowKeys.concat(detailsKey)

  // The keyboard/mouse cursor: one of the stops, or "" for the range buttons.
  property string cursorKey: ""
  property bool cursorActive: false

  // Nothing repaints on a bar that a fullscreen window covers.
  property string totalText: ""
  readonly property string liveTotalText: report ? Format.bytes(report.today.rx + report.today.tx) : ""
  onLiveTotalTextChanged: syncTotal()
  onUnderFullscreenChanged: syncTotal()
  function syncTotal() {
    if (!underFullscreen) totalText = liveTotalText
  }

  function networkLabel(network) {
    return network.wired ? "Ethernet" : network.name
  }

  function isExpanded(network) {
    return toggled[network.name] === undefined ? network.current : toggled[network.name]
  }

  function buildRows(source, toggled, order) {
    var out = []
    var networks = source ? source.networks : []
    for (var i = 0; i < networks.length; i++) {
      var network = networks[i]
      var open = isExpanded(network)
      out.push({ key: "n:" + network.name, app: false, network: network.name, open: open, data: network, peak: 0 })
      if (!open) continue
      var peak = 0
      for (var j = 0; j < network.apps.length; j++)
        peak = Math.max(peak, network.apps[j].rx + network.apps[j].tx)
      var apps = Apps.sorted(network.apps, order, function(name) { return Apps.label(DesktopEntries, name) })
      for (var k = 0; k < apps.length; k++)
        out.push({ key: "a:" + network.name + "\n" + apps[k].name, app: true, network: network.name,
                   open: false, data: apps[k], peak: peak })
    }
    return out
  }

  function setExpanded(network, open) {
    var next = ({})
    for (var name in toggled) next[name] = toggled[name]
    next[network] = open
    toggled = next
  }

  function moveCursor(dx, dy) {
    if (!cursorActive) {
      cursorActive = true
      return
    }
    var index = stops.indexOf(cursorKey)
    if (dy !== 0) {
      index = Math.max(-1, Math.min(stops.length - 1, index + dy))
      cursorKey = index < 0 ? "" : stops[index]
    } else if (index < 0) {
      stepRange(dx)
    } else if (index < rows.length) {
      setExpanded(rows[index].network, dx > 0)
      if (dx < 0) cursorKey = "n:" + rows[index].network
    }
  }

  function stepRange(delta) {
    if (!service) return
    var at = ranges.findIndex(function(r) { return r.value === root.range })
    service.setRange(ranges[Math.max(0, Math.min(ranges.length - 1, at + delta))].value)
  }

  function openDetails() {
    if (!service) return
    close()
    service.openDetails()
  }

  function activate(key) {
    if (key === detailsKey) return openDetails()
    var row = rowsByKey[key]
    if (!row) return
    cursorKey = "n:" + row.network
    setExpanded(row.network, row.app ? false : !row.open)
  }

  // Tell the service while the panel is open, and only undo what was told.
  property var watched: null
  function syncWatch() {
    var next = opened ? service : null
    if (next === watched) return
    if (watched) watched.unwatch()
    watched = next
    if (watched) watched.watch()
  }
  onServiceChanged: syncWatch()
  onOpenedChanged: {
    syncWatch()
    if (!opened) {
      cursorActive = false
      cursorKey = ""
    }
  }
  Component.onDestruction: if (watched) watched.unwatch()

  implicitWidth: button.implicitWidth + (total.visible ? total.implicitWidth : 0)
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    // The icon holds the edge that stays put; the total grows away from it.
    x: total.visible && root.fixedEdge !== "start" ? total.implicitWidth : 0
    width: root.vertical ? root.width : implicitWidth
    height: root.height
    bar: root.bar
    text: "\u{f04e2}"
    foreground: root.barForeground
    tooltipText: root.liveTotalText !== "" ? "Network today: " + root.liveTotalText : "Network usage"
    onPressed: root.toggle()
  }

  WidgetButton {
    id: total
    visible: !root.vertical && root.showTotal && root.totalText !== ""
    x: root.fixedEdge === "start" ? button.width : 0
    width: implicitWidth
    height: root.height
    bar: root.bar
    horizontalMargin: 4
    text: root.totalText
    foreground: root.barForeground
    tooltipText: button.tooltipText
    onPressed: root.toggle()
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Commons.Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Commons.Style.space(560))

    content: UsageList {
      host: root
    }
  }
}
