#!/usr/bin/python3
"""Per-app network usage collector for the Wifi Usage Omarchy plugin.

Service.qml keeps exactly one of these running. It makes no network requests
and needs no privileges:

  * /sys/class/net/<adapter>/statistics gives an adapter's true total.
  * `ss` gives the kernel's byte counters for every TCP connection, and which
    of the user's processes owns it.
  * Whatever the connections don't explain (UDP/QUIC, packet headers, very
    short connections) is stored under the empty app name, shown as "Other".

If the user has set up a private copy of nethogs that may capture packets (see
README), it is used for traffic sent straight over an adapter instead, which
attributes UDP/QUIC as well.

Protocol: one command per line on stdin, one JSON object per line on stdout.
"watch <range>" asks for frequent reports and "details <range>" for the series
behind the graphs as well; "unwatch" ends both. End of input ends the collector.
"""

import bisect
import datetime
import fcntl
import json
import os
import re
import select
import signal
import sqlite3
import subprocess
import sys
import time

PLUGIN_ID = "io.github.omar-ayman-ali.wifi-usage"
OTHER = ""
# Stored as the network name for cables. No SSID can be this long.
WIRED = "ethernet:every-cable-shares-this-one-name"
# The user's own copy, so the system-wide nethogs never needs privileges.
NETHOGS = "/usr/local/bin/wifi-usage-nethogs"
NETHOGS_READ = 1 << 20  # Bytes per tick. A normal refresh is a few KB.
NETHOGS_BUFFER = 1 << 20  # Bytes of a refresh that has not ended yet.
NETHOGS_PROGRAMS = 4096
TICK = 3
SOCKET_MEMORY = 20  # Listings a connection may be missing from.
DETAILS_REFRESH = 30  # Seconds, for ranges longer than a day.
IDLE_REPORT = 60
SSID_REFRESH = 30
BUCKET = 1800
RETENTION_DAYS = 365
RANGES = {"day": 0, "week": 6, "month": 29, "all": None}
NET = "/sys/class/net"

# Programs that run other programs: their own name says nothing about the app.
RUNTIMES = re.compile(r"^(electron\d*|node|bun|deno|java|ruby|perl|php|mono|python[\d.]*|wine(64)?-preloader)$")


# ---------------------------------------------------------------- helpers


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read().strip()
    except OSError:
        return ""


def read_int(path):
    try:
        return int(read(path))
    except ValueError:
        return 0


def run(*argv):
    """A command's output, or None if it failed."""
    try:
        done = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace",
                              timeout=10, env={**os.environ, "LC_ALL": "C"})
    except (OSError, subprocess.SubprocessError):
        return None
    return done.stdout if done.returncode == 0 else None


def grew(now, before):
    """Growth of a counter that may have been reset since the last reading."""
    return now - before if now >= before else now


# ------------------------------------------------------------- app naming


def app_from_cgroup(path):
    """The app or unit a systemd cgroup path belongs to, or None."""
    for part in reversed(path.split("/")):
        name = re.sub(r"\\x([0-9a-f]{2})", lambda m: chr(int(m[1], 16)), part)
        # app-flatpak-org.mozilla.firefox-1234.scope, app-Hyprland-foo-1a2b.scope
        match = re.match(r"^app-(?:flatpak-|[A-Za-z]+-)?(.+?)-[0-9a-f]+\.scope$", name)
        match = match or re.match(r"^app-(?:[A-Za-z]+-)?(.+?)(?:@.*)?\.service$", name)
        match = match or re.match(r"^(.+?)(?:@.*)?\.service$", name)
        if match and match[1] != "user":
            return match[1]
    return None


def app_from_cmdline(argv):
    """The app a runtime such as Electron or Python is running, or None."""
    for arg in argv[1:]:
        if arg.startswith("-"):
            continue
        if not arg or len(arg) > 200 or re.search(r"\s", arg):
            return None  # Inline code (python -c), not a program.
        parts = [p for p in arg.split("/") if p]
        generic = {"app.asar", "app", "resources", "dist", "bin", "lib", "src", "out"}
        while len(parts) > 1 and (parts[-1] in generic or re.match(r"^(main|index|cli|__main__)\.\w+$", parts[-1])):
            parts.pop()
        return re.sub(r"\.(asar|m?js|py|jar|rb|exe)$", "", parts[-1]) if parts else None
    return None


def app_for_pid(pid, comm=""):
    base = "/proc/%s" % pid
    try:
        exe = os.path.basename(os.readlink(base + "/exe").removesuffix(" (deleted)"))
    except OSError:
        exe = ""
    name = exe or comm or read(base + "/comm")
    if RUNTIMES.match(name):
        argv = read(base + "/cmdline").split("\0")
        cgroup = read(base + "/cgroup").rpartition("::")[2]
        name = app_from_cmdline(argv) or app_from_cgroup(cgroup) or name
    return re.sub(r"^\.(.+)-wrapped$", r"\1", name) or None


# ---------------------------------------------------------------- sockets


def address(endpoint):
    """The bare address of ss's `address%scope:port`."""
    host = endpoint.rpartition(":")[0].strip("[]").split("%")[0]
    return host.removeprefix("::ffff:")


def parse_ss(text):
    """ss -tinpeHO output as {socket cookie: details}."""
    sockets = {}
    for line in text.splitlines():
        fields = line.split()
        cookie = re.search(r"\ssk:(\w+)", line)
        if len(fields) < 5 or not cookie:
            continue
        rx = re.search(r"\sbytes_received:(\d+)", line)
        tx = re.search(r"\sbytes_sent:(\d+)", line) or re.search(r"\sbytes_acked:(\d+)", line)
        owner = re.search(r'users:\(\("((?:[^"\\]|\\.)*)",pid=(\d+)', line)
        cgroup = re.search(r"\scgroup:(\S+)", line)
        sockets[cookie[1]] = {
            "local": address(fields[3]),
            "peer": address(fields[4]),
            "rx": int(rx[1]) if rx else 0,
            "tx": int(tx[1]) if tx else 0,
            "comm": owner[1] if owner else "",
            "pid": owner[2] if owner else "",
            "cgroup": cgroup[1] if cgroup else "",
        }
    return sockets


class Sockets:
    """Turns per-connection counters into bytes per (local address, app)."""

    def __init__(self):
        self.seen = None

    def step(self):
        """Bytes since the last step as [(local, peer, app, rx, tx)]."""
        output = run("ss", "-tinpeHO", "--cgroup", "state", "connected")
        if output is None:
            return []  # Keep what we know, or every connection would look new.
        current = parse_ss(output)
        first = self.seen is None
        known = self.seen or {}
        deltas = []
        # A listing can miss a live connection. Forgetting it at once would count
        # everything it ever moved again when it is back.
        self.seen = {cookie: {**sock, "missed": sock["missed"] + 1} for cookie, sock in known.items()
                     if cookie not in current and sock["missed"] < SOCKET_MEMORY}
        for cookie, sock in current.items():
            before = known.get(cookie)
            app = before["app"] if before else None
            if app is None:
                app = app_for_pid(sock["pid"], sock["comm"]) if sock["pid"] else app_from_cgroup(sock["cgroup"])
            self.seen[cookie] = {"app": app, "rx": sock["rx"], "tx": sock["tx"], "missed": 0}
            if first:
                continue  # Bytes from before we were running are not ours to count.
            rx = grew(sock["rx"], before["rx"] if before else 0)
            tx = grew(sock["tx"], before["tx"] if before else 0)
            if app and (rx or tx):
                deltas.append((sock["local"], sock["peer"], app, rx, tx))
        return deltas


class Nethogs:
    """Optional packet-level accounting, when nethogs may capture unprivileged."""

    def __init__(self):
        self.proc = None
        self.ifaces = ()
        self.retry_at = 0
        self.buffer = b""
        self.totals = None  # None until the first complete refresh.

    @property
    def active(self):
        return self.proc is not None and self.totals is not None

    def ensure(self, ifaces):
        ifaces = tuple(sorted(ifaces))
        if self.proc and (self.proc.poll() is not None or ifaces != self.ifaces):
            worked = self.active
            self.stop()
            self.retry_at = time.monotonic() + (0 if worked else 3600)
        if self.proc or not ifaces or not os.access(NETHOGS, os.X_OK) or time.monotonic() < self.retry_at:
            return
        try:
            os.getxattr(NETHOGS, "security.capability")
        except OSError:
            return  # Not set up for unprivileged use.
        self.ifaces = ifaces
        try:
            self.proc = subprocess.Popen([NETHOGS, "-t", "-C", "-v", "2", "-d", "1", *ifaces],
                                         stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                         stderr=subprocess.DEVNULL)
            os.set_blocking(self.proc.stdout.fileno(), False)
        except OSError:
            self.proc = None
            self.retry_at = time.monotonic() + 3600

    def step(self):
        """Bytes since the last step as {app: [rx, tx]}."""
        out = {}
        if not self.proc:
            return out
        budget = NETHOGS_READ
        chunks = [self.buffer]
        while budget > 0:
            try:
                chunk = os.read(self.proc.stdout.fileno(), min(65536, budget))
            except BlockingIOError:
                break
            if not chunk:
                break
            chunks.append(chunk)
            budget -= len(chunk)
        *blocks, self.buffer = b"".join(chunks).split(b"Refreshing:\n")
        if budget <= 0 or len(self.buffer) > NETHOGS_BUFFER:
            # Not output we can keep up with: do without it for an hour.
            self.stop()
            self.retry_at = time.monotonic() + 3600
            return out
        for block in blocks:
            first = self.totals is None
            totals = dict(self.totals or {})
            for line in block.decode("utf-8", "replace").splitlines():
                parts = line.split("\t")
                ident = parts[0].rsplit("/", 2)
                if len(parts) != 3 or len(ident) != 3:
                    continue
                try:
                    tx, rx = int(float(parts[1])), int(float(parts[2]))
                except ValueError:
                    continue
                program, pid, _uid = ident
                if pid == "0":
                    continue  # Traffic nethogs could not place; ends up in Other.
                old = totals.get(parts[0])
                app = old[2] if old else app_for_pid(pid) or os.path.basename(program)
                totals[parts[0]] = (rx, tx, app)
                if first:
                    continue
                entry = out.setdefault(app, [0, 0])
                entry[0] += grew(rx, old[0] if old else 0)
                entry[1] += grew(tx, old[1] if old else 0)
            self.totals = totals
        if len(self.totals or ()) > NETHOGS_PROGRAMS:
            self.stop()  # Started afresh on the next step, with nothing to remember.
        return out

    def stop(self):
        if self.proc:
            self.proc.stdout.close()
            if self.proc.poll() is None:
                self.proc.terminate()
                try:
                    self.proc.wait(2)
                except subprocess.TimeoutExpired:
                    self.proc.kill()
                    self.proc.wait()
        self.proc = None
        self.totals = None
        self.buffer = b""


# ------------------------------------------------------------- interfaces


def physical_adapters():
    """{name: whether it is wired}, leaving out bridges, tunnels and containers."""
    try:
        names = os.listdir(NET)
    except OSError:
        return {}
    return {n: not (os.path.exists("%s/%s/phy80211" % (NET, n)) or os.path.isdir("%s/%s/wireless" % (NET, n)))
            for n in names if os.path.exists("%s/%s/device" % (NET, n))}


def master_of(name):
    """The bridge or bond an adapter belongs to, which then holds its address."""
    try:
        return os.path.basename(os.readlink("%s/%s/master" % (NET, name)))
    except OSError:
        return None


def is_tunnel(name):
    # ARPHRD_NONE: tun devices, WireGuard and Tailscale.
    return read("%s/%s/type" % (NET, name)) == "65534"


def is_up(name):
    return read("%s/%s/operstate" % (NET, name)) == "up"


def link_signature(name):
    base = "%s/%s/" % (NET, name)
    return read(base + "ifindex"), read(base + "carrier_changes"), read(base + "operstate")


def active_ssid(name):
    listing = run("nmcli", "-e", "no", "-g", "IN-USE,SSID", "device", "wifi", "list",
                  "ifname", name, "--rescan", "no") or ""
    for line in listing.splitlines():
        if line.startswith("*:") and line[2:]:
            return line[2:]
    match = re.search(r"^\s*SSID: (.+)$", run("iw", "dev", name, "link") or "", re.M)
    return match[1] if match else None


def addresses():
    """{address: interface} for every address on this machine."""
    try:
        links = json.loads(run("ip", "-j", "addr") or "[]")
    except ValueError:
        return {}
    return {info["local"]: link["ifname"]
            for link in links for info in link.get("addr_info", []) if "local" in info}


def uplink():
    """The interface that carries tunnels: the best non-tunnel default route."""
    best = None
    for line in read("/proc/net/route").splitlines()[1:]:
        fields = line.split()
        if len(fields) > 7 and fields[1] == "00000000" and fields[7] == "00000000" and not is_tunnel(fields[0]):
            if best is None or int(fields[6]) < best[0]:
                best = (int(fields[6]), fields[0])
    return best[1] if best else None


class Adapter:
    """One adapter: its counters and the network it is on."""

    def __init__(self, name, wired=False):
        self.name = name
        self.wired = wired
        self.ssid = None
        self.signature = None
        self.checked = 0
        self.counters = None
        self.pending = {}

    def refresh_network(self):
        signature = link_signature(self.name)
        changed = signature != self.signature
        now = time.monotonic()
        if not is_up(self.name):
            # Keep the name for this step, so the last bytes go where they belong.
            return
        if changed or self.ssid is None or now - self.checked > SSID_REFRESH:
            ssid = WIRED if self.wired else active_ssid(self.name)
            self.checked = now
            if changed or ssid:
                self.ssid = ssid
        self.signature = signature

    def step(self, apps):
        """Add what the adapter moved, given {app: [rx, tx]} already explained."""
        base = "%s/%s/statistics/" % (NET, self.name)
        now = [read_int(base + "rx_bytes"), read_int(base + "tx_bytes")]
        before, self.counters = self.counters, now
        if before is None:
            return
        # Traffic can be attributed a step or two after the adapter counted it.
        # The remainder then goes negative and takes back what was filed under
        # Other too early, so a network's total is always the adapter's.
        other = [grew(now[i], before[i]) - sum(a[i] for a in apps.values()) for i in (0, 1)]
        for app, moved in [*apps.items(), (OTHER, other)]:
            if moved[0] or moved[1]:
                entry = self.pending.setdefault(app, [0, 0])
                entry[0] += moved[0]
                entry[1] += moved[1]

    def take(self):
        """What to store, once it is known which network it belongs to."""
        if self.ssid is None:
            return None, {}
        done, self.pending = self.pending, {}
        ssid = self.ssid
        if not is_up(self.name):
            self.ssid = None
            self.signature = None
        return ssid, done


# ---------------------------------------------------------------- storage


class Store:
    def __init__(self, path):
        self.db = sqlite3.connect(path)
        self.db.executescript(
            "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;"
            "CREATE TABLE IF NOT EXISTS usage("
            " bucket INTEGER NOT NULL, network TEXT NOT NULL, app TEXT NOT NULL,"
            " rx INTEGER NOT NULL, tx INTEGER NOT NULL,"
            " PRIMARY KEY(bucket, network, app)) WITHOUT ROWID;")
        self.pruned = 0

    def add(self, network, apps, now=None):
        now = time.time() if now is None else now
        bucket = int(now) // BUCKET * BUCKET
        with self.db:
            self.db.executemany(
                "INSERT INTO usage VALUES(?,?,?,?,?) ON CONFLICT DO UPDATE"
                " SET rx = rx + excluded.rx, tx = tx + excluded.tx",
                [(bucket, network, app, rx, tx) for app, (rx, tx) in apps.items()])
            if now - self.pruned > 86400:
                self.db.execute("DELETE FROM usage WHERE bucket < ?", (now - RETENTION_DAYS * 86400,))
                self.pruned = now

    def totals(self, since):
        return self.db.execute(
            "SELECT network, app, SUM(rx), SUM(tx) FROM usage WHERE bucket >= ? GROUP BY network, app",
            (since,)).fetchall()

    def rows(self, since, until):
        return self.db.execute(
            "SELECT bucket, network, app, rx, tx FROM usage WHERE bucket >= ? AND bucket < ?",
            (since, until))

    def first(self):
        return self.db.execute("SELECT MIN(bucket) FROM usage").fetchone()[0]


def range_start(name, now=None):
    days = RANGES[name]
    if days is None:
        return 0
    today = (now or datetime.datetime.now()).date()
    start = datetime.datetime.combine(today - datetime.timedelta(days=days), datetime.time())
    return int(start.timestamp())


def build_report(store, name, current, attributes_udp, connected=()):
    networks = {}
    for network, app, rx, tx in store.totals(range_start(name)):
        entry = networks.setdefault(network, {"name": network, "rx": 0, "tx": 0, "apps": []})
        entry["rx"] += rx
        entry["tx"] += tx
        if rx > 0 or tx > 0:
            entry["apps"].append({"name": app, "rx": max(0, rx), "tx": max(0, tx)})
    for ssid in [*current, *connected]:
        networks.setdefault(ssid, {"name": ssid, "rx": 0, "tx": 0, "apps": []})
    for entry in networks.values():
        entry["rx"], entry["tx"] = max(0, entry["rx"]), max(0, entry["tx"])
        entry["current"] = entry["name"] in current
        entry["wired"] = entry["name"] == WIRED
        # Biggest first, with the unattributed remainder always last.
        entry["apps"].sort(key=lambda a: (a["name"] == OTHER, -(a["rx"] + a["tx"]), a["name"]))
    today = [(rx, tx) for _, _, rx, tx in store.totals(range_start("day"))]
    return {
        "range": name,
        "current": current,
        "attributesUdp": attributes_udp,
        "today": {"rx": max(0, sum(t[0] for t in today)), "tx": max(0, sum(t[1] for t in today))},
        "networks": sorted(networks.values(), key=lambda n: (not n["current"], -(n["rx"] + n["tx"]), n["name"])),
    }


def midnight(date):
    return int(datetime.datetime.combine(date, datetime.time()).timestamp())


def slot_starts(name, first, now):
    """How a range is divided for the graphs: (unit, [start of each slot])."""
    today = now.date()
    day = datetime.timedelta(days=1)
    if RANGES[name] == 0:
        # Real hours, so a day with a clock change has 23 or 25.
        return "hour", list(range(midnight(today), midnight(today + day), 3600))
    if RANGES[name] is not None:
        return "day", [midnight(today - day * back) for back in range(RANGES[name], -1, -1)]
    start = datetime.date.fromtimestamp(first) if first else today
    start = min(start, today)
    if (today - start).days <= 31:
        return "day", [midnight(start + day * n) for n in range((today - start).days + 1)]
    start -= day * start.weekday()
    return "week", [midnight(start + day * n) for n in range(0, (today - start).days + 1, 7)]


def build_details(store, name, now=None):
    """Every app's traffic over time, and the period before it to compare with."""
    now = now or datetime.datetime.now()
    first = store.first()
    unit, starts = slot_starts(name, first, now)
    end = int(now.timestamp()) + 1
    series = {}
    for bucket, network, app, rx, tx in store.rows(starts[0], end):
        entry = series.get((network, app))
        if entry is None:
            entry = series[network, app] = {"network": network, "app": app,
                                            "rx": [0] * len(starts), "tx": [0] * len(starts)}
        slot = bisect.bisect_right(starts, bucket) - 1
        entry["rx"][slot] += rx
        entry["tx"][slot] += tx
    previous = None
    if RANGES[name] is not None:
        span = datetime.timedelta(days=RANGES[name] + 1)
        since = midnight(now.date() - datetime.timedelta(days=RANGES[name]) - span)
        # Only fair if we were already recording back then.
        if first is not None and first < since + BUCKET:
            totals = {}
            for _, network, app, rx, tx in store.rows(since, int((now - span).timestamp())):
                entry = totals.setdefault((network, app), {"network": network, "app": app, "rx": 0, "tx": 0})
                entry["rx"] += rx
                entry["tx"] += tx
            previous = list(totals.values())
    return {"details": name, "unit": unit, "starts": starts, "series": list(series.values()), "previous": previous}


# -------------------------------------------------------------- main loop


class Collector:
    def __init__(self, store):
        self.store = store
        self.sockets = Sockets()
        self.nethogs = Nethogs()
        self.adapters = {}
        self.carrier = None

    def step(self):
        names = physical_adapters()
        self.adapters = {n: self.adapters.get(n) or Adapter(n, wired) for n, wired in names.items()}
        for adapter in self.adapters.values():
            adapter.refresh_network()
        # What a bridge or bond holds belongs to the adapter under it.
        members = {master: n for n in names if (master := master_of(n))}
        self.nethogs.ensure([n for n in names if is_up(n)])

        packets = self.nethogs.step()
        local = addresses()
        carrier = uplink()
        carrier = self.carrier = members.get(carrier, carrier)
        apps = {n: {} for n in names}

        def credit(name, app, rx, tx):
            entry = apps[name].setdefault(app, [0, 0])
            entry[0] += rx
            entry[1] += tx

        for here, peer, app, rx, tx in self.sockets.step():
            name = local.get(here)
            if name is None or peer in local:
                continue  # Gone, or this machine talking to itself.
            name = members.get(name, name)
            if name in apps:
                if not self.nethogs.active:
                    credit(name, app, rx, tx)
            elif carrier in apps and is_tunnel(name):
                credit(carrier, app, rx, tx)
        for app, (rx, tx) in packets.items():
            # nethogs doesn't say which adapter it saw the traffic on.
            target = carrier if carrier in apps else next(iter(apps), None)
            if target:
                credit(target, app, rx, tx)

        for name, adapter in self.adapters.items():
            adapter.step(apps[name])
            ssid, done = adapter.take()
            if ssid and done:
                self.store.add(ssid, done)

    def connected(self):
        return sorted({a.ssid for a in self.adapters.values() if a.ssid})

    def current(self):
        """The network in use: with several connected, the default route's."""
        used = self.adapters.get(self.carrier)
        return [used.ssid] if used and used.ssid else self.connected()


def lock_state(folder):
    """Wait out a predecessor (a plugin reload), so nothing is counted twice."""
    handle = open(os.path.join(folder, "lock"), "w")
    while True:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return handle
        except BlockingIOError:
            if select.select([0], [], [], 0.5)[0] and not os.read(0, 4096):
                sys.exit(0)


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    os.umask(0o077)
    state = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
    folder = os.path.join(state, PLUGIN_ID)
    os.makedirs(folder, mode=0o700, exist_ok=True)
    os.chmod(folder, 0o700)
    _lock = lock_state(folder)
    collector = Collector(Store(os.path.join(folder, "usage.db")))

    selected = "day"
    watching = False
    detailed = False
    detailed_at = 0
    reported = None
    due = 0
    pending = b""
    try:
        while True:
            force = False
            if select.select([0], [], [], max(0, due - time.monotonic()))[0]:
                data = os.read(0, 4096)
                if not data:
                    return
                *lines, pending = (pending + data).split(b"\n")
                for line in lines:
                    words = line.decode("utf-8", "replace").split()
                    if len(words) == 2 and words[0] in ("watch", "details") and words[1] in RANGES:
                        selected, watching, force = words[1], True, True
                        detailed = words[0] == "details"
                    elif words == ["unwatch"]:
                        watching = detailed = False
            now = time.monotonic()
            ticked = now >= due
            if ticked:
                collector.step()
                due = now + TICK
            if force or (watching and ticked) or reported is None or now - reported >= IDLE_REPORT:
                report = build_report(collector.store, selected, collector.current(),
                                      collector.nethogs.active, collector.connected())
                print(json.dumps(report), flush=True)
                reported = now
            if detailed and (force or ticked and (selected == "day" or now - detailed_at >= DETAILS_REFRESH)):
                print(json.dumps(build_details(collector.store, selected)), flush=True)
                detailed_at = now
    except BrokenPipeError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), 1)
    finally:
        collector.nethogs.stop()


if __name__ == "__main__":
    main()
