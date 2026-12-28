import QtQuick
import Quickshell
import Quickshell.Io
import "Apps.js" as Apps

// Owns the one collector process, however many monitors show the widget, and
// holds the latest report for them.
Item {
  id: root

  // Injected by the shell once the service exists.
  property var manifest: null

  property var report: null
  property string range: "day"
  property string error: ""
  // How apps are ordered, in the panel and the graphs alike.
  property string order: "total"
  property int watchers: 0

  // The series behind the graphs, only while their window is open.
  property var details: null
  property bool detailsOpen: false

  readonly property string sourceDir: manifest ? String(manifest.__sourceDir || "") : ""

  // An open panel gets a fresh report every few seconds.
  function watch() {
    watchers++
    sendWatch()
  }

  function unwatch() {
    watchers = Math.max(0, watchers - 1)
    if (watchers === 0 && collector.running) collector.write("unwatch\n")
  }

  function setRange(value) {
    range = value
    sendWatch()
  }

  function nextOrder() {
    var at = Apps.orders.findIndex(function(o) { return o.value === root.order })
    order = Apps.orders[(at + 1) % Apps.orders.length].value
  }

  function sendWatch() {
    if (watchers > 0 && collector.running) collector.write((detailsOpen ? "details " : "watch ") + range + "\n")
  }

  function openDetails() {
    if (!detailsOpen) {
      detailsOpen = true
      watch()
    } else if (detailsWindow.item) {
      detailsWindow.item.raise()
    }
  }

  function closeDetails() {
    if (!detailsOpen) return
    detailsOpen = false
    details = null
    unwatch()
    sendWatch()
  }

  LazyLoader {
    id: detailsWindow
    active: root.detailsOpen
    Details { service: root }
  }

  // Set here rather than bound: a binding could still hold the old path when
  // sourceDir's change handler starts the process.
  function start() {
    if (sourceDir === "" || collector.running) return
    // The system Python, isolated from any version manager on PATH.
    collector.command = ["/usr/bin/python3", "-I", sourceDir + "/collector.py"]
    collector.running = true
  }

  onSourceDirChanged: start()

  Process {
    id: collector

    property string lastError: ""

    stdinEnabled: true

    stdout: SplitParser {
      onRead: function(line) {
        try {
          var data = JSON.parse(line)
          if (!data.details) root.report = data
          else if (root.detailsOpen) root.details = data
          root.error = ""
        } catch (e) {
          console.warn("wifi-usage: unreadable report: " + e)
        }
      }
    }

    stderr: SplitParser {
      onRead: function(line) { if (line.trim() !== "") collector.lastError = line.trim() }
    }

    onStarted: {
      lastError = ""
      root.sendWatch()
    }
    onExited: function(exitCode) {
      root.error = lastError || "The collector stopped (exit code " + exitCode + ")"
      console.warn("wifi-usage: " + root.error)
      restart.start()
    }
  }

  Timer {
    id: restart
    interval: 10000
    onTriggered: root.start()
  }
}
