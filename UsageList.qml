import QtQuick
import QtQuick.Controls
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Apps.js" as Apps
import "Format.js" as Format

// The panel's content: range buttons over one dropdown per network.
PanelKeyCatcher {
  id: root

  required property var host

  readonly property color foreground: Commons.Color.popups.text
  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property string fontFamily: host.bar ? host.bar.fontFamily : Style.font.family
  readonly property var report: host.report
  readonly property var inUse: report ? report.networks.filter(function(n) { return n.current }) : []
  readonly property int networkHeight: Style.space(34)
  readonly property int appHeight: Style.space(30)
  readonly property int amountWidth: Style.space(72)

  readonly property string message: {
    if (host.service && host.service.error !== "") return host.service.error
    if (!report) return "Starting…"
    if (report.networks.length === 0) return "No traffic recorded yet"
    return ""
  }

  // Counted from the rows, since a ListView only estimates its own height.
  readonly property int listHeight: {
    var height = 0
    for (var i = 0; i < host.rows.length; i++)
      height += (host.rows[i].app ? appHeight : networkHeight) + list.spacing
    return Math.max(0, height - list.spacing)
  }

  anchors.fill: parent
  implicitHeight: header.implicitHeight + Style.spacing.panelGap
    + (message !== "" ? notice.implicitHeight + Style.spacing.panelGap : 0) + listHeight
    + Style.spacing.panelGap + detailsButton.height

  onMoveRequested: function(dx, dy) {
    pointerGate.reset()
    host.moveCursor(dx, dy)
    var index = host.rowKeys.indexOf(host.cursorKey)
    if (index >= 0) list.positionViewAtIndex(index, ListView.Contain)
  }
  onActivateRequested: if (host.cursorActive) host.activate(host.cursorKey)
  onCloseRequested: host.close()
  onTextKey: function(text) { if (text === "s" && host.service) host.service.nextOrder() }
  onTabRequested: function(direction) { host.switchPanel(direction) }

  PointerMoveGate {
    id: pointerGate
    referenceItem: list
  }

  component Amount: Text {
    textFormat: Text.PlainText
    width: root.amountWidth
    anchors.verticalCenter: parent.verticalCenter
    horizontalAlignment: Text.AlignRight
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  Column {
    id: header
    width: parent.width
    spacing: Style.spacing.panelGap

    PanelHero {
      width: parent.width
      title: root.inUse.length > 0 ? root.inUse.map(function(n) { return root.host.networkLabel(n) }).join(", ") : "Not connected"
      meta: "Network usage"
      detail: root.report ? Format.bytes(root.report.today.rx + root.report.today.tx) + " today" : ""
      foreground: root.foreground
      fontFamily: root.fontFamily
      iconComponent: Component {
        Text {
          textFormat: Text.PlainText
          text: root.inUse.length > 0 && root.inUse[0].wired ? "\u{f0200}" : "\u{f05a9}"
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.display
        }
      }
    }

    Item {
      width: parent.width
      height: periods.height

      ButtonGroup {
        id: periods
        options: root.host.ranges
        value: root.host.range
        foreground: root.foreground
        background: Commons.Color.popups.background
        fontFamily: root.fontFamily
        focusable: false
        cursorIndex: root.host.cursorActive && root.host.cursorKey === ""
          ? root.host.ranges.findIndex(function(r) { return r.value === root.host.range }) : -1
        onChanged: function(value) { if (root.host.service) root.host.service.setRange(value) }
      }

      Button {
        anchors.right: parent.right
        height: parent.height
        iconText: "\u{f04ba}"
        text: Apps.orders.find(function(o) { return o.value === root.host.order }).label
        tooltipText: "Sort apps by"
        horizontalPadding: Style.spacing.md
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: if (root.host.service) root.host.service.nextOrder()
      }
    }
  }

  Text {
    id: notice
    visible: root.message !== ""
    textFormat: Text.PlainText
    anchors.top: header.bottom
    anchors.topMargin: Style.spacing.panelGap
    width: parent.width
    text: root.message
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    wrapMode: Text.WordWrap
  }

  Button {
    id: detailsButton
    anchors.bottom: parent.bottom
    width: parent.width
    text: "Detailed graphs"
    iconText: "\u{f0128}"
    bordered: true
    foreground: root.foreground
    fontFamily: root.fontFamily
    hasCursor: root.host.cursorActive && root.host.cursorKey === root.host.detailsKey
    onClicked: root.host.openDetails()
  }

  ListView {
    id: list
    anchors.top: notice.visible ? notice.bottom : header.bottom
    anchors.topMargin: Style.spacing.panelGap
    anchors.bottom: detailsButton.top
    anchors.bottomMargin: Style.spacing.panelGap
    width: parent.width
    spacing: Style.spacing.labelGap
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    interactive: contentHeight > height
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    model: ScriptModel { values: root.host.rowKeys }

    WheelHandler {
      acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
      onWheel: pointerGate.reset()
    }

    delegate: CursorSurface {
      id: row

      required property string modelData
      // Gone for a moment while a removed row waits to be dropped.
      readonly property var entry: root.host.rowsByKey[modelData] || null
      readonly property bool isApp: modelData.charAt(0) === "a"
      readonly property string name: entry ? entry.data.name : ""
      readonly property real rx: entry ? entry.data.rx : 0
      readonly property real tx: entry ? entry.data.tx : 0
      readonly property string label: {
        if (!isApp) return entry ? root.host.networkLabel(entry.data) : ""
        if (name === "") return root.report && root.report.attributesUdp ? "Other" : "Other (incl. QUIC/UDP)"
        return icon.label
      }

      width: ListView.view.width
      height: isApp ? root.appHeight : root.networkHeight
      foreground: root.foreground
      bordered: !isApp
      hasCursor: root.host.cursorActive && root.host.cursorKey === modelData

      Item {
        id: mark
        anchors.left: parent.left
        anchors.leftMargin: row.isApp ? Style.spacing.xxl : Style.spacing.controlPaddingX
        anchors.verticalCenter: parent.verticalCenter
        width: Style.font.iconLarge
        height: Style.font.iconLarge

        AppIcon {
          id: icon
          anchors.fill: parent
          visible: row.isApp
          name: row.isApp ? row.name : ""
          fontFamily: root.fontFamily
          foreground: row.name === "" ? root.dim : root.foreground
        }

        Text {
          textFormat: Text.PlainText
          anchors.centerIn: parent
          visible: !row.isApp
          text: "\u{f0140}"
          rotation: row.entry && row.entry.open ? 0 : -90
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.iconLarge
          Behavior on rotation {
            NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
          }
        }
      }

      Text {
        id: title
        textFormat: Text.PlainText
        anchors.left: mark.right
        anchors.leftMargin: Style.spacing.controlGap
        anchors.right: amounts.left
        anchors.rightMargin: Style.spacing.md
        anchors.verticalCenter: parent.verticalCenter
        text: row.label
        color: row.isApp && row.name === "" ? root.dim : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: !row.isApp
        elide: Text.ElideRight
      }

      Row {
        id: amounts
        anchors.right: parent.right
        anchors.rightMargin: Style.spacing.controlPaddingX
        height: parent.height

        Amount { text: "↓ " + Format.bytes(row.rx); color: root.foreground }
        Amount { text: "↑ " + Format.bytes(row.tx); color: root.dim }
      }

      // This app's share, against the network's busiest one.
      Rectangle {
        visible: row.isApp && width >= 1
        anchors.left: title.left
        anchors.bottom: parent.bottom
        height: Style.space(2)
        radius: height / 2
        width: row.entry && row.entry.peak > 0
          ? (amounts.x + amounts.width - title.x) * (row.rx + row.tx) / row.entry.peak : 0
        color: Commons.Color.accent
        opacity: 0.6
      }

      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: row.isApp ? Qt.ArrowCursor : Qt.PointingHandCursor
        onPositionChanged: function(mouse) {
          if (!pointerGate.moved(row, mouse)) return
          root.host.cursorActive = true
          root.host.cursorKey = row.modelData
        }
        onClicked: if (!row.isApp) root.host.activate(row.modelData)
      }
    }
  }
}
