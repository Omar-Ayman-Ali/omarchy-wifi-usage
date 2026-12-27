import QtQuick
import Quickshell.Io

// Owns the one collector process, however many monitors show the widget, and
// holds the latest report for them.
Item {
  id: root

  // Injected by the shell once the service exists.
  property var manifest: null

  property var report: null
  property string range: "day"
  property string error: ""
  property int watchers: 0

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

  function sendWatch() {
    if (watchers > 0 && collector.running) collector.write("watch " + range + "\n")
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
          root.report = JSON.parse(line)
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
