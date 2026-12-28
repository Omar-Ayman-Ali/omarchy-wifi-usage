# Wifi Usage (`io.github.omar-ayman-ali.wifi-usage`)

Omarchy bar widget that records how much each app downloads and uploads, separately for every Wi-Fi network you join and for Ethernet.

![Wifi Usage preview](preview.png)

Works with Omarchy 4.5 and 4.6+.

## Install

```bash
omarchy plugin add https://github.com/Omar-Ayman-Ali/omarchy-wifi-usage.git --enable
```

Or copy this folder to `~/.config/omarchy/plugins/io.github.omar-ayman-ali.wifi-usage/`, then:

```bash
omarchy-shell shell rescanPlugins
omarchy plugin enable io.github.omar-ayman-ali.wifi-usage
```

Recording starts when the plugin is enabled. Earlier traffic can't be recovered.

## Usage

Click the up/down arrows on the bar. Each network has its own dropdown button that opens its list of apps; the one you are using starts open. Pick **Today**, **7 days**, **30 days** or **All** at the top. The button beside them changes how apps are sorted: by total, downloads, uploads or name.

| Key | Action |
|-----|--------|
| `j` / `k`, up / down | Move |
| `h` / `l`, left / right | Change the period, or close / open a network |
| `Enter`, `Space` | Open or close a network, or press the button |
| `s` | Sort apps by total, downloads, uploads or name |
| `Tab` | Next panel |
| `Esc` | Close |

### Detailed graphs

The **Detailed graphs** button at the end of the panel opens a window with downloads and uploads over time (per hour, day or week), the busiest moment, a comparison with the period before, and every app's share. Pick a network at the top, and click an app to see only its traffic. Point at a bar for its numbers. In the window, left / right changes the period, `Tab` the network, up / down the app, `s` the sorting, and `Esc` closes it.

### Key binding and bar total

To open the panel from a key binding:

```bash
omarchy-shell io.github.omar-ayman-ali.wifi-usage toggle
```

To show today's total beside the icon (horizontal bars only):

```bash
omarchy bar set io.github.omar-ayman-ali.wifi-usage showTotal true
```

## What is counted

- **A network's total** is what the network adapter itself reports.
- **An app's numbers** come from the kernel's counters for its TCP connections, read every 3 seconds. No root is needed.
- **Other** is the rest: UDP, packet headers, connections too short to be seen, and containers or virtual machines. Browsers use QUIC, which is UDP, for sites such as YouTube, so **Other can be large** unless you set up nethogs below.
- Traffic through a VPN counts toward the app that made it, under the connection the VPN runs over.
- Web apps opened in Chromium share its connections, so they appear as Chromium. A command run in a terminal appears under its own name.
- **Ethernet** covers every wired adapter. With a cable and Wi-Fi both connected, Linux normally uses the cable, so apps appear there. The top of the panel shows which connection is in use.

### Optional: per-app QUIC and UDP

With [nethogs](https://github.com/raboof/nethogs) allowed to capture packets, QUIC/UDP goes to the right app. The plugin never sets this up itself, and it only uses a separate copy that **your account alone** can run; the system's own nethogs stays unprivileged.

```bash
sudo pacman -S nethogs
```

Make the copy, readable by root only:

```bash
sudo install -m 0700 /usr/bin/nethogs /usr/local/bin/wifi-usage-nethogs
```

Let your account, and no other, run it:

```bash
sudo setfacl -m "u:$(id -un):rx" /usr/local/bin/wifi-usage-nethogs
```

Then let it capture packets:

```bash
sudo setcap cap_net_admin,cap_net_raw+ep /usr/local/bin/wifi-usage-nethogs
```

Know what this allows: any program running as you can then use this copy to watch the computer's network traffic without a password. It can't look into other users' processes, so their traffic stays in **Other**. So does part of a transfer too fast for nethogs to keep up with, at several gigabits per second. The plugin picks it up within a few seconds. After a nethogs update, repeat the last three commands to update the copy too. To undo it all:

```bash
sudo rm /usr/local/bin/wifi-usage-nethogs
```

Version 1.1 and older asked you to give `/usr/bin/nethogs` itself these permissions. If you did, take them back, since every user could use them:

```bash
sudo setcap -r /usr/bin/nethogs
```

## Dependencies

All of these come with Omarchy: `/usr/bin/python3` (standard library only), `iproute2` (`ss` and `ip`), and NetworkManager (`nmcli`) for the network name. `nethogs` is optional.

## Privacy

Everything stays on your computer, and the plugin makes no network requests. Network names, app names and byte counts, in half-hour steps, are kept for a year in `~/.local/state/io.github.omar-ayman-ali.wifi-usage/`, which only your user can read. Sites and addresses are never stored.

## Remove

```bash
omarchy plugin remove io.github.omar-ayman-ali.wifi-usage
```

This keeps the recorded history. To delete that too:

```bash
rm -r ~/.local/state/io.github.omar-ayman-ali.wifi-usage
```

## Development

```bash
python3 -m unittest discover -s test && node test/test_stats.js
```

## License

[MIT](LICENSE)
