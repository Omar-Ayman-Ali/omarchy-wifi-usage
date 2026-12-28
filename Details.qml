import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Apps.js" as Apps
import "Format.js" as Format
import "Stats.js" as Stats

// The window behind "Detailed graphs": usage over time, and every app's share.
FloatingWindow {
  id: root

  required property var service

  readonly property color foreground: Commons.Color.popups.text
  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property string fontFamily: Style.font.family

  readonly property var ranges: [
    { value: "day", label: "Today" },
    { value: "week", label: "7 days" },
    { value: "month", label: "30 days" },
    { value: "all", label: "All" }
  ]
  readonly property var details: service.details
  readonly property var networks: service.report ? service.report.networks : []

  // What the charts are narrowed down to; null is everything.
  property var network: null
  property var app: null
  property int slot: -1

  readonly property var summary: details ? Stats.summarize(details, network, app) : null
  readonly property real total: summary ? summary.totalRx + summary.totalTx : 0
  readonly property var appKeys: ["*"].concat(summary ? Apps.sorted(summary.apps, service.order, function(name) {
    return Apps.label(DesktopEntries, name)
  }).map(function(a) { return "a:" + a.name }) : [])
  readonly property var appsByKey: {
    var map = ({})
    if (summary) summary.apps.forEach(function(a) { map["a:" + a.name] = a })
    return map
  }
  readonly property string appKey: app === null ? "*" : "a:" + app
  readonly property var labels: details ? details.starts.map(function(s) { return slotLabel(s, false) }) : []

  readonly property string message: {
    if (service.error !== "") return service.error
    if (!details) return "Loading…"
    return total > 0 ? "" : "Nothing recorded for this selection yet"
  }

  // The app shown can drop out when the period or network changes.
  onAppKeysChanged: if (app !== null && appKeys.indexOf("a:" + app) < 0) app = null
  onDetailsChanged: slot = -1

  function slotLabel(start, full) {
    var date = new Date(start * 1000)
    if (details.unit === "hour") {
      if (!full) return Qt.formatTime(date, "HH:mm")
      return Qt.formatTime(date, "HH:mm") + "–" + Qt.formatTime(new Date((start + 3600) * 1000), "HH:mm")
    }
    if (details.unit === "week") return (full ? "Week of " : "") + Qt.formatDate(date, "d MMM")
    if (full) return Qt.formatDate(date, "ddd d MMM")
    return Qt.formatDate(date, details.starts.length <= 7 ? "ddd d" : "d MMM")
  }

  function compared(now, before) {
    if (before === undefined) return ""
    var change = Stats.change(now, before)
    if (change === "") return ""
    var period = { day: "yesterday by now", week: "the 7 days before", month: "the 30 days before" }[details.details]
    return change + (change === "the same" || /much$/.test(change) ? " as " : " than ") + period
  }

  function appLabel(name, known) {
    if (name !== "") return known
    return service.report && service.report.attributesUdp ? "Other" : "Other (incl. QUIC/UDP)"
  }

  function step(list, at, delta) {
    return Math.max(0, Math.min(list.length - 1, at + delta))
  }

  function raise() {
    var windows = ToplevelManager.toplevels.values
    for (var i = 0; i < windows.length; i++)
      if (windows[i].title === root.title) return windows[i].activate()
  }

  title: "Network usage"
  color: Commons.Color.popups.background
  implicitWidth: Style.space(860)
  implicitHeight: Style.space(820)
  minimumSize: Qt.size(Style.space(420), Style.space(360))
  onVisibleChanged: if (!visible) service.closeDetails()

  component Label: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  component Tile: BorderSurface {
    id: tile
    property string label: ""
    property string value: ""
    property string note: ""
    width: (tiles.width - tiles.spacing * (tiles.columns - 1)) / tiles.columns
    height: tileText.implicitHeight + Style.spacing.xxl * 2
    radius: Style.cornerRadius
    color: Style.normalFillFor(root.foreground, Commons.Color.accent, Commons.Color.urgent)

    Column {
      id: tileText
      x: Style.spacing.xxl
      y: Style.spacing.xxl
      width: parent.width - x * 2
      spacing: Style.spacing.labelGap
      Label { width: parent.width; text: tile.label; color: root.dim; font.pixelSize: Style.font.bodySmall }
      Label { width: parent.width; text: tile.value; font.pixelSize: Style.font.heading; font.bold: true }
      Label {
        width: parent.width
        height: Math.ceil(noteMetrics.height * (tile.width < Style.space(230) ? 2 : 1))
        text: tile.note
        color: root.dim
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.WordWrap
        maximumLineCount: 2
      }
    }
  }

  FontMetrics {
    id: noteMetrics
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  PanelKeyCatcher {
    id: keys
    anchors.fill: parent
    Component.onCompleted: forceActiveFocus()

    onCloseRequested: root.service.closeDetails()
    onTextKey: function(text) { if (text === "s") root.service.nextOrder() }
    onMoveRequested: function(dx, dy) {
      if (dx !== 0) {
        var at = root.ranges.findIndex(function(r) { return r.value === root.service.range })
        root.service.setRange(root.ranges[root.step(root.ranges, at, dx)].value)
      } else {
        var next = root.step(root.appKeys, root.appKeys.indexOf(root.appKey), dy)
        root.app = next === 0 ? null : root.appKeys[next].slice(2)
        page.reveal(next)
      }
    }
    onTabRequested: function(direction) {
      var names = [null].concat(root.networks.map(function(n) { return n.name }))
      root.network = names[(names.indexOf(root.network) + direction + names.length) % names.length]
    }

    Flickable {
      id: page
      anchors.fill: parent
      contentHeight: content.height + Style.spacing.panelPadding * 2
      boundsBehavior: Flickable.StopAtBounds
      clip: true
      ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

      function reveal(index) {
        var row = appRows.itemAt(index)
        if (!row) return
        var y = row.mapToItem(contentItem, 0, 0).y
        if (index === 0) contentY = 0
        else if (y < contentY) contentY = y
        else if (y + row.height > contentY + height)
          contentY = Math.min(contentHeight - height, y + row.height + Style.spacing.lg - height)
      }

      Column {
        id: content
        x: Style.spacing.panelPadding
        y: Style.spacing.panelPadding
        width: page.width - x * 2
        spacing: Style.spacing.panelGap

        Flow {
          width: parent.width
          spacing: Style.spacing.lg

          ButtonGroup {
            options: root.ranges
            value: root.service.range
            foreground: root.foreground
            background: Commons.Color.popups.background
            fontFamily: root.fontFamily
            focusable: false
            onChanged: function(value) { root.service.setRange(value) }
          }

          Item { width: Style.spacing.lg; height: 1 }

          Repeater {
            model: ScriptModel {
              objectProp: "key"
              values: [{ key: "all", name: null, label: "All networks" }].concat(root.networks.map(function(n) {
                return { key: "n:" + n.name, name: n.name, label: n.wired ? "Ethernet" : n.name }
              }))
            }

            Button {
              required property var modelData
              text: modelData.label
              bordered: true
              selected: root.network === modelData.name
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.network = modelData.name
            }
          }
        }

        Label {
          visible: root.message !== ""
          width: parent.width
          text: root.message
          color: root.dim
          wrapMode: Text.WordWrap
        }

        Grid {
          id: tiles
          visible: root.message === ""
          width: parent.width
          columns: width >= Style.space(640) ? 4 : 2
          spacing: Style.spacing.lg

          Tile {
            label: "Downloaded"
            value: root.summary ? Format.bytes(root.summary.totalRx) : ""
            note: root.summary ? root.compared(root.summary.totalRx, root.summary.before ? root.summary.before.rx : undefined) : ""
          }
          Tile {
            label: "Uploaded"
            value: root.summary ? Format.bytes(root.summary.totalTx) : ""
            note: root.summary ? root.compared(root.summary.totalTx, root.summary.before ? root.summary.before.tx : undefined) : ""
          }
          Tile {
            readonly property int peak: root.summary ? root.summary.peak : -1
            label: "Busiest " + (root.details ? root.details.unit : "")
            value: peak >= 0 ? root.slotLabel(root.details.starts[peak], true).replace("Week of ", "") : "–"
            note: peak >= 0 ? Format.bytes(root.summary.rx[peak] + root.summary.tx[peak]) + ", "
              + Format.percent(root.summary.rx[peak] + root.summary.tx[peak], root.total) + " of the total" : ""
          }
          Tile {
            readonly property var leader: root.summary && root.summary.apps.length > 0
              ? (root.app !== null ? root.appsByKey[root.appKey] || null : root.summary.apps[0]) : null
            label: root.app !== null ? "Selected app" : "Most active app"
            value: leader ? root.appLabel(leader.name, topIcon.label) : "–"
            note: leader ? Format.percent(leader.rx + leader.tx, root.summary.all) + " of all traffic" : ""

            AppIcon {
              id: topIcon
              visible: parent.leader !== null
              anchors.top: parent.top
              anchors.right: parent.right
              anchors.margins: Style.spacing.xl
              name: parent.leader ? parent.leader.name : ""
              fontFamily: root.fontFamily
            }
          }
        }

        Item {
          id: charts
          visible: root.message === ""
          width: parent.width
          height: download.height + upload.height + Style.spacing.panelGap

          UsageChart {
            id: download
            width: parent.width
            height: Style.space(190)
            title: "↓ Downloads per " + (root.details ? root.details.unit : "")
            values: root.summary ? root.summary.rx : []
            labels: root.labels
            foreground: root.foreground
            fontFamily: root.fontFamily
            current: root.slot
            onPointed: function(slot) { root.slot = slot }
          }

          UsageChart {
            id: upload
            anchors.bottom: parent.bottom
            width: parent.width
            height: Style.space(140)
            title: "↑ Uploads per " + (root.details ? root.details.unit : "")
            values: root.summary ? root.summary.tx : []
            labels: root.labels
            foreground: root.foreground
            fontFamily: root.fontFamily
            current: root.slot
            onPointed: function(slot) { root.slot = slot }
          }

          BorderSurface {
            id: tip
            readonly property bool shown: root.slot >= 0 && root.summary !== null && root.slot < root.summary.rx.length
            readonly property real slotX: Style.space(56) + (root.slot + 0.5) * download.slotWidth
            visible: shown
            // Beside the column, on whichever side has room.
            x: slotX > parent.width / 2 ? slotX - width - Style.space(20) : slotX + Style.space(20)
            y: Style.space(24)
            width: tipText.implicitWidth + Style.spacing.xxl * 2
            height: tipText.implicitHeight + Style.spacing.xl * 2
            radius: Style.cornerRadius
            color: Commons.Color.tooltip.background
            borderSpec: Border.controlSpec("normal", Commons.Color.tooltip.border, Commons.Color.accent)

            Column {
              id: tipText
              anchors.centerIn: parent
              spacing: Style.spacing.labelGap
              Label {
                text: tip.shown ? root.slotLabel(root.details.starts[root.slot], true) : ""
                color: Commons.Color.tooltip.text
                opacity: 0.75
              }
              Label {
                text: tip.shown ? "↓ " + Format.bytes(root.summary.rx[root.slot]) + "   ↑ " + Format.bytes(root.summary.tx[root.slot]) : ""
                color: Commons.Color.tooltip.text
                font.bold: true
              }
              Repeater {
                model: tip.shown && root.app === null ? Stats.topApps(root.summary, root.slot, 3) : []
                Row {
                  id: tipRow
                  required property var modelData
                  spacing: Style.spacing.lg
                  AppIcon {
                    id: tipIcon
                    name: tipRow.modelData.name
                    fontFamily: root.fontFamily
                    foreground: Commons.Color.tooltip.text
                  }
                  Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Format.bytes(tipRow.modelData.bytes) + "  " + tipIcon.label
                    color: Commons.Color.tooltip.text
                  }
                }
              }
            }
          }
        }

        Flow {
          visible: root.message === ""
          width: parent.width
          spacing: Style.spacing.lg

          Label {
            height: orders.height
            verticalAlignment: Text.AlignVCenter
            text: "Apps, sorted by"
            font.bold: true
          }
          ButtonGroup {
            id: orders
            options: Apps.orders
            value: root.service.order
            foreground: root.foreground
            background: Commons.Color.popups.background
            fontFamily: root.fontFamily
            focusable: false
            onChanged: function(value) { root.service.order = value }
          }
        }

        Column {
          visible: root.details !== null
          width: parent.width
          spacing: Style.spacing.labelGap

          Repeater {
            id: appRows
            model: ScriptModel { values: root.appKeys }

            CursorSurface {
              id: row
              required property string modelData
              readonly property bool everything: modelData === "*"
              readonly property var entry: everything ? null : root.appsByKey[modelData] || null
              readonly property real rx: entry ? entry.rx : 0
              readonly property real tx: entry ? entry.tx : 0
              readonly property real share: root.summary && root.summary.all > 0 ? (rx + tx) / root.summary.all : 0

              width: parent.width
              height: Style.space(32)
              foreground: root.foreground
              hasCursor: root.appKey === modelData || pointer.containsMouse

              AppIcon {
                id: icon
                visible: !row.everything
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.xxl
                anchors.verticalCenter: parent.verticalCenter
                name: row.entry ? row.entry.name : ""
                fontFamily: root.fontFamily
                foreground: root.foreground
              }
              Label {
                anchors.left: row.everything ? parent.left : icon.right
                anchors.leftMargin: row.everything ? Style.spacing.xxl : Style.spacing.controlGap
                anchors.right: shareBar.left
                anchors.rightMargin: Style.spacing.lg
                anchors.verticalCenter: parent.verticalCenter
                text: row.everything ? "All apps" : row.entry ? root.appLabel(row.entry.name, icon.label) : ""
                font.bold: root.appKey === row.modelData
              }
              Item {
                id: shareBar
                visible: !row.everything
                anchors.right: numbers.left
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(0, row.width * 0.28)
                height: Style.space(6)
                Rectangle {
                  anchors.fill: parent
                  radius: height / 2
                  color: Qt.alpha(Commons.Color.accent, 0.18)
                }
                Rectangle {
                  height: parent.height
                  width: row.share > 0 ? Math.max(height, parent.width * Math.min(1, row.share)) : 0
                  radius: height / 2
                  color: Commons.Color.accent
                }
              }
              Row {
                id: numbers
                visible: !row.everything
                anchors.right: parent.right
                anchors.rightMargin: Style.spacing.xxl
                anchors.verticalCenter: parent.verticalCenter
                Repeater {
                  model: [Format.percent(row.share, 1), "↓ " + Format.bytes(row.rx), "↑ " + Format.bytes(row.tx)]
                  Label {
                    required property int index
                    required property string modelData
                    width: Style.space(index === 0 ? 48 : 76)
                    horizontalAlignment: Text.AlignRight
                    text: modelData
                    color: index === 2 ? root.dim : root.foreground
                    font.pixelSize: Style.font.bodySmall
                  }
                }
              }
              MouseArea {
                id: pointer
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.app = row.everything || !row.entry || root.app === row.entry.name ? null : row.entry.name
              }
            }
          }
        }

        Label {
          visible: root.message === ""
          width: parent.width
          color: root.dim
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
          text: "Click an app to graph only its traffic. Other is traffic that can't be tied to an app"
            + (root.service.report && root.service.report.attributesUdp ? "." : ", mostly QUIC/UDP such as YouTube in a browser; the README explains how to split it up.")
        }
      }
    }
  }
}
