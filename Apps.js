.pragma library

// Programs whose name differs from their desktop entry's.
var aliases = {
  brave: "brave-browser",
  chrome: "google-chrome",
  claude: "com.anthropic.Claude",
  "claude-desktop": "com.anthropic.Claude",
  ghostty: "com.mitchellh.ghostty",
  msedge: "microsoft-edge",
  nautilus: "org.gnome.Nautilus",
  steamwebhelper: "steam",
  telegram: "org.telegram.desktop",
  "telegram-desktop": "org.telegram.desktop",
  "vivaldi-bin": "vivaldi-stable",
  "zen-bin": "zen"
}

// The desktop entry behind a program name, or null. Takes the DesktopEntries
// singleton, so a binding that calls this runs again once entries are read.
function find(desktop, name) {
  var apps = desktop.applications.values
  if (name === "" || apps.length === 0) return null
  var wanted = name.toLowerCase()
  var found = (aliases[wanted] ? desktop.byId(aliases[wanted]) : null) || desktop.heuristicLookup(name)
  if (found) return found
  for (var i = 0; i < apps.length; i++) {
    var program = apps[i].command && apps[i].command.length > 0 ? String(apps[i].command[0]) : ""
    if (program.split("/").pop().toLowerCase() === wanted) return apps[i]
  }
  return null
}

function label(desktop, name) {
  var entry = find(desktop, name)
  return entry && entry.name ? entry.name : name
}

var orders = [
  { value: "total", label: "Total" },
  { value: "rx", label: "Downloads" },
  { value: "tx", label: "Uploads" },
  { value: "name", label: "Name" }
]

// A sorted copy: biggest first, or by the name shown. "Other" is always last.
function sorted(apps, order, labelOf) {
  function size(app) {
    return order === "rx" ? app.rx : order === "tx" ? app.tx : app.rx + app.tx
  }
  return apps
    .map(function(app) { return { app: app, label: labelOf(app.name).toLowerCase() } })
    .sort(function(a, b) {
      return (a.app.name === "") - (b.app.name === "")
        || (order === "name" ? 0 : size(b.app) - size(a.app))
        || (a.label < b.label ? -1 : a.label > b.label ? 1 : 0)
    })
    .map(function(item) { return item.app })
}
