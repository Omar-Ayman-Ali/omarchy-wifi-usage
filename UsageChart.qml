import QtQuick
import qs.Commons
import qs.Commons as Commons
import "Format.js" as Format
import "Stats.js" as Stats

// Bytes over time, one column per slot.
Item {
  id: root

  property string title: ""
  property var values: []
  property var labels: []
  property color foreground: Commons.Color.foreground
  property color dim: Qt.darker(foreground, 1.4)
  property string fontFamily: Style.font.family
  // The slot being pointed at, shared by both charts.
  property int current: -1

  readonly property real ceiling: Stats.niceMax(values.reduce(function(a, b) { return Math.max(a, b) }, 0))
  readonly property real slotWidth: values.length > 0 ? plot.width / values.length : 0
  readonly property int labelEvery: slotWidth > 0 ? Math.max(1, Math.ceil(Style.space(56) / slotWidth)) : 1

  signal pointed(int slot)

  component Label: Text {
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  Text {
    id: heading
    textFormat: Text.PlainText
    text: root.title
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    font.bold: true
  }

  Item {
    id: plot
    anchors.top: heading.bottom
    anchors.topMargin: Style.spacing.xxl
    anchors.bottom: parent.bottom
    anchors.bottomMargin: Style.space(20)
    anchors.left: parent.left
    anchors.leftMargin: Style.space(56)
    anchors.right: parent.right

    Repeater {
      model: [1, 0.5, 0]

      Item {
        id: line
        required property real modelData
        y: Math.round(plot.height * (1 - modelData))
        width: plot.width

        Rectangle {
          width: parent.width
          height: 1
          color: Qt.alpha(root.foreground, line.modelData === 0 ? 0.3 : 0.12)
        }
        Label {
          anchors.right: parent.left
          anchors.rightMargin: Style.spacing.lg
          anchors.verticalCenter: parent.top
          text: line.modelData === 0 ? "0" : Format.bytes(root.ceiling * line.modelData)
        }
      }
    }

    Repeater {
      model: root.values.length

      Item {
        id: slot
        required property int index
        readonly property real value: root.values[index] || 0
        x: index * root.slotWidth
        width: root.slotWidth
        height: plot.height

        Rectangle {
          anchors.fill: parent
          visible: root.current === slot.index
          color: Qt.alpha(root.foreground, 0.08)
        }

        Rectangle {
          anchors.horizontalCenter: parent.horizontalCenter
          anchors.bottom: parent.bottom
          width: Math.max(1, Math.min(Style.space(24), slot.width - 2))
          // Anything at all stays visible.
          height: slot.value > 0 ? Math.max(2, plot.height * slot.value / root.ceiling) : 0
          topLeftRadius: Math.min(Style.space(4), width / 2, height)
          topRightRadius: topLeftRadius
          color: Commons.Color.accent
          opacity: root.current < 0 || root.current === slot.index ? 1 : 0.55
        }

        Label {
          visible: slot.index % root.labelEvery === 0
          // Kept inside the plot at both ends.
          x: Math.max(-slot.x, Math.min(plot.width - slot.x - width, (slot.width - width) / 2))
          anchors.top: parent.bottom
          anchors.topMargin: Style.spacing.md
          text: root.labels[slot.index] || ""
        }
      }
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      onPositionChanged: function(mouse) {
        root.pointed(Math.max(0, Math.min(root.values.length - 1, Math.floor(mouse.x / root.slotWidth))))
      }
      onExited: root.pointed(-1)
    }
  }
}
