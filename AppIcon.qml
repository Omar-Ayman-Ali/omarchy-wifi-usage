import QtQuick
import Quickshell
import Quickshell.Widgets
import qs.Commons
import qs.Commons as Commons

// An app's icon and proper name, from nothing but its program name. Programs
// without an icon of their own get a symbol for what they do, or their initial.
Item {
  id: root

  property string name: ""
  property string fontFamily: Style.font.family
  property color foreground: Commons.Color.popups.text

  // Programs whose name differs from their desktop entry's.
  readonly property var aliases: ({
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
  })

  readonly property var symbols: [
    { match: /^(networkmanager|nm-.*|systemd-.*|avahi-daemon|dhcpcd|iwd|wpa_supplicant|chronyd|ntpd|geoclue)$/, glyph: "\u{f0317}" },
    { match: /^(curl|wget2?|aria2c|yt-dlp|axel)$/, glyph: "\u{f01da}" },
    { match: /^(pacman|yay|paru|makepkg|flatpak|npm|pnpm|yarn|cargo|pip\d?|uv|mise|fwupd.*|packagekitd?|reflector)$/, glyph: "\u{f03d7}" },
    { match: /^(git|git-.*|gh|lazygit)$/, glyph: "\u{f02a2}" },
    { match: /^(ssh|sshd|ssh-.*|sshd-.*|mosh.*|scp|sftp)$/, glyph: "\u{f08c0}" },
    { match: /^(docker.*|containerd|podman)$/, glyph: "\u{f0868}" },
    { match: /^(tailscaled?|openvpn|wg.*|wireguard.*|mullvad.*|.*vpn.*)$/, glyph: "\u{f0582}" },
    { match: /^(syncthing|rclone|rsync|dropbox|nextcloud.*)$/, glyph: "\u{f04e6}" },
    { match: /^(node|bun|deno)$/, glyph: "\u{f0399}" },
    { match: /^python[\d.]*$/, glyph: "\u{f0320}" },
    { match: /^(claude.*|codex|opencode|ollama|gemini)$/, glyph: "\u{f06a9}" }
  ]

  readonly property var entry: {
    // Named so that this runs again once the desktop entries are read.
    var apps = DesktopEntries.applications.values
    if (name === "" || apps.length === 0) return null
    var known = aliases[name.toLowerCase()]
    var found = known ? DesktopEntries.byId(known) : null
    if (found) return found
    found = DesktopEntries.heuristicLookup(name)
    if (found) return found
    var wanted = name.toLowerCase()
    for (var i = 0; i < apps.length; i++) {
      var program = apps[i].command && apps[i].command.length > 0 ? String(apps[i].command[0]) : ""
      if (program.split("/").pop().toLowerCase() === wanted) return apps[i]
    }
    return null
  }
  readonly property string label: entry && entry.name ? entry.name : name

  readonly property string source: {
    if (name === "") return ""
    var icon = entry ? String(entry.icon || "") : ""
    if (icon.charAt(0) === "/") return "file://" + icon
    return (icon && Quickshell.iconPath(icon, true)) || (symbol ? "" : Quickshell.iconPath(name.toLowerCase(), true))
  }
  readonly property string symbol: {
    if (name === "") return "\u{f01d8}"
    for (var i = 0; i < symbols.length; i++)
      if (symbols[i].match.test(name.toLowerCase())) return symbols[i].glyph
    return ""
  }
  readonly property bool pictured: source !== "" && picture.status !== Image.Error

  implicitWidth: Style.font.iconLarge
  implicitHeight: Style.font.iconLarge

  IconImage {
    id: picture
    anchors.fill: parent
    visible: root.pictured
    source: root.source
  }

  Rectangle {
    anchors.fill: parent
    visible: !root.pictured && root.symbol === ""
    radius: Style.space(4)
    color: Qt.alpha(Commons.Color.accent, 0.25)
  }

  Text {
    textFormat: Text.PlainText
    anchors.centerIn: parent
    visible: !root.pictured
    text: root.symbol !== "" ? root.symbol : root.name.replace(/^[^A-Za-z0-9]+/, "").charAt(0).toUpperCase() || "?"
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: root.symbol !== "" ? Style.font.iconLarge : Style.font.bodySmall
    font.bold: root.symbol === ""
  }
}
