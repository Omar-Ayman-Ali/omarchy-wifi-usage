"""Run with: python3 -m unittest discover -s test"""

import datetime
import os
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import collector as c  # noqa: E402

LINE = ('ESTAB 0 0 {local}:34726 {peer}:443 {users} timer:(keepalive,15sec,0) ino:2293 sk:{sk} '
        'cgroup:{cg} <-> ts sack cubic rto:204 bytes_sent:{tx} bytes_acked:9 bytes_received:{rx} segs_out:1\n')


def line(sk="a1", local="192.168.1.5", peer="1.1.1.1", rx=0, tx=0, cg="/",
         users='users:(("firefox",pid=99999999,fd=3))'):
    return LINE.format(sk=sk, local=local, peer=peer, rx=rx, tx=tx, cg=cg, users=users)


class Naming(unittest.TestCase):
    def test_cgroups(self):
        base = "/user.slice/user-1000.slice/user@1000.service/app.slice/"
        for unit, app in {
            "app-graphical.slice/app-Hyprland-org.chromium.Chromium-1a2b3c4d.scope": "org.chromium.Chromium",
            "app-flatpak-org.mozilla.firefox-4411.scope": "org.mozilla.firefox",
            "app-Hyprland-signal\\x2ddesktop-9f.scope": "signal-desktop",
            "app-Hyprland-spotify@51b8.service": "spotify",
            "syncthing.service": "syncthing",
        }.items():
            self.assertEqual(c.app_from_cgroup(base + unit), app)
        self.assertEqual(c.app_from_cgroup("/system.slice/docker.service"), "docker")
        self.assertIsNone(c.app_from_cgroup("/user.slice/user-1000.slice/session-2.scope"))

    def test_command_lines(self):
        for argv, app in (
            (["electron", "/usr/lib/signal-desktop/resources/app.asar"], "signal-desktop"),
            (["python3", "/usr/bin/yt-dlp", "/home/me/secret"], "yt-dlp"),
            (["python3", "sync.py", "/home/me/secret"], "sync"),
            (["node", "/usr/lib/node_modules/foo/dist/index.js"], "foo"),
            (["python3", "-m", "pip"], "pip"),
            (["python3", "-c", "import os; print(1)"], None),
            (["electron", "--type=utility"], None),
        ):
            self.assertEqual(c.app_from_cmdline(argv), app)


class SocketAccounting(unittest.TestCase):
    def steps(self, *outputs):
        sockets = c.Sockets()
        with mock.patch.object(c, "run", side_effect=outputs):
            return [sockets.step() for _ in outputs]

    def test_existing_connections_count_from_now(self):
        first, second = self.steps(line(rx=5000, tx=100), line(rx=5700, tx=150))
        self.assertEqual(first, [])
        self.assertEqual(second, [("192.168.1.5", "1.1.1.1", "firefox", 700, 50)])

    def test_new_connections_count_in_full(self):
        self.assertEqual(self.steps("", line(rx=900, tx=30))[1][0][3:], (900, 30))

    def test_a_failed_read_does_not_recount(self):
        result = self.steps(line(rx=5000), None, line(rx=5001))
        self.assertEqual(result[1], [])
        self.assertEqual(result[2][0][3:], (1, 0))

    def test_a_connection_missing_from_one_listing_is_not_recounted(self):
        sockets = c.Sockets()
        moved = []
        for listing in ("", line(tx=500), "", line(tx=600)):
            with mock.patch.object(c, "run", return_value=listing):
                moved.append(sum(d[4] for d in sockets.step()))
        self.assertEqual(moved, [0, 500, 0, 100])
        with mock.patch.object(c, "run", return_value=""):
            for _ in range(c.SOCKET_MEMORY + 1):
                sockets.step()
        self.assertEqual(sockets.seen, {})

    def test_addresses(self):
        self.assertEqual(c.address("[fe80::1%wlan0]:443"), "fe80::1")
        self.assertEqual(c.address("[::ffff:10.0.0.2]:22"), "10.0.0.2")
        self.assertEqual(c.address("10.0.0.2%wlan0:22"), "10.0.0.2")

    def test_foreign_process_uses_its_unit(self):
        sock = line(rx=10, users="", cg="/system.slice/docker.service")
        self.assertEqual(self.steps("", sock)[1][0][2], "docker")


class AdapterAccounting(unittest.TestCase):
    def wifi(self):
        wifi = c.Adapter("wlan0")
        wifi.ssid = "Home"
        wifi.counters = [1000, 1000]
        return wifi

    def step(self, wifi, rx, tx, apps):
        with mock.patch.object(c, "read_int", side_effect=[rx, tx]):
            wifi.step(apps)

    def test_remainder_is_other(self):
        wifi = self.wifi()
        self.step(wifi, 2000, 1100, {"a": [600, 40]})
        self.assertEqual(wifi.pending, {"a": [600, 40], "": [400, 60]})

    def test_skew_between_sources_is_not_counted_twice(self):
        wifi = self.wifi()
        self.step(wifi, 1100, 1000, {"a": [600, 0]})   # sockets ran 500 ahead
        self.step(wifi, 2000, 1000, {})                 # adapter catches up
        self.assertEqual(sum(v[0] for v in wifi.pending.values()), 1000)

    def test_counter_reset(self):
        wifi = self.wifi()
        self.step(wifi, 50, 1000, {})
        self.assertEqual(wifi.pending, {"": [50, 0]})

    def test_bytes_wait_until_the_network_is_known(self):
        wifi = self.wifi()
        wifi.ssid = None
        self.step(wifi, 1500, 1000, {})
        self.assertEqual(wifi.take(), (None, {}))
        wifi.ssid = "Cafe"
        with mock.patch.object(c, "is_up", return_value=True):
            self.assertEqual(wifi.take(), ("Cafe", {"": [500, 0]}))

    def test_switching_networks(self):
        wifi = self.wifi()
        states = iter([("3", "1", "up"), ("3", "3", "up"), ("3", "3", "up")])
        with mock.patch.object(c, "link_signature", lambda _: next(states)), \
                mock.patch.object(c, "is_up", return_value=True), \
                mock.patch.object(c, "active_ssid", side_effect=["Home", None, "a:b*c"]):
            wifi.refresh_network()
            self.assertEqual(wifi.ssid, "Home")
            wifi.refresh_network()
            self.assertIsNone(wifi.ssid)
            wifi.refresh_network()
            self.assertEqual(wifi.ssid, "a:b*c")

    def test_ssid_with_colons(self):
        with mock.patch.object(c, "run", return_value=" :Other\n*:my:net\n"):
            self.assertEqual(c.active_ssid("wlan0"), "my:net")


class Routing(unittest.TestCase):
    def collect(self, sock, active=False):
        with mock.patch.object(c, "physical_adapters", return_value={"wlan0": False}), \
                mock.patch.object(c, "is_up", return_value=True), \
                mock.patch.object(c, "active_ssid", return_value="Home"), \
                mock.patch.object(c, "link_signature", return_value=("1", "1", "up")), \
                mock.patch.object(c, "addresses", return_value={"192.168.1.5": "wlan0", "10.2.0.1": "wg0",
                                                                "172.17.0.1": "docker0"}), \
                mock.patch.object(c, "is_tunnel", lambda n: n == "wg0"), \
                mock.patch.object(c, "uplink", return_value="wlan0"), \
                mock.patch.object(c, "read_int", side_effect=[0, 0, 10000, 10000]), \
                mock.patch.object(c, "run", side_effect=["", sock]):
            store = c.Store(":memory:")
            collector = c.Collector(store)
            collector.nethogs = mock.Mock(active=active)
            collector.nethogs.step.return_value = {}
            collector.step()
            collector.step()
            return {app: rx for _, app, rx, _ in store.totals(0)}

    def test_direct_vpn_and_local_traffic(self):
        self.assertEqual(self.collect(line(rx=4000)), {"firefox": 4000, "": 6000})
        self.assertEqual(self.collect(line(rx=4000, local="10.2.0.1")), {"firefox": 4000, "": 6000})
        self.assertEqual(self.collect(line(rx=4000, local="172.17.0.1")), {"": 10000})
        self.assertEqual(self.collect(line(rx=4000, peer="192.168.1.5")), {"": 10000})

    def test_cable_and_wifi_together(self):
        for master in (None, "br0"):  # Plain, and with the cable in a bridge.
            holder = master or "eno1"
            counters = {"eno1": [0, 0, 10000, 500], "wlan0": [0, 0, 300, 0]}
            with mock.patch.object(c, "physical_adapters", return_value={"wlan0": False, "eno1": True}), \
                    mock.patch.object(c, "master_of", lambda n: master if n == "eno1" else None), \
                    mock.patch.object(c, "is_up", return_value=True), \
                    mock.patch.object(c, "active_ssid", return_value="Home"), \
                    mock.patch.object(c, "addresses", return_value={"192.168.1.5": holder, "192.168.1.6": "wlan0"}), \
                    mock.patch.object(c, "uplink", return_value=holder), \
                    mock.patch.object(c, "read_int", lambda p: counters[p.split("/")[4]].pop(0)), \
                    mock.patch.object(c, "run", side_effect=["", line(rx=9000)]):
                store = c.Store(":memory:")
                collector = c.Collector(store)
                collector.nethogs = mock.Mock(active=False)
                collector.nethogs.step.return_value = {}
                collector.step()
                collector.step()
            report = c.build_report(store, "day", collector.current(), False, collector.connected())
            cable, home = report["networks"]
            self.assertEqual((cable["wired"], cable["current"], cable["rx"]), (True, True, 10000))
            self.assertEqual([(a["name"], a["rx"]) for a in cable["apps"]], [("firefox", 9000), ("", 1000)])
            self.assertEqual((home["name"], home["current"], home["rx"]), ("Home", False, 300))

    def test_nethogs_replaces_direct_sockets_only(self):
        self.assertEqual(self.collect(line(rx=4000), active=True), {"": 10000})
        self.assertEqual(self.collect(line(rx=4000, local="10.2.0.1"), active=True), {"firefox": 4000, "": 6000})


class NethogsLimits(unittest.TestCase):
    def feed(self, data):
        """A step over what nethogs wrote, without running it."""
        with tempfile.TemporaryFile() as handle:
            handle.write(data)
            handle.seek(0)
            hogs = c.Nethogs()
            hogs.proc = mock.Mock(stdout=handle)
            hogs.proc.poll.return_value = None
            with mock.patch.object(c, "app_for_pid", return_value="firefox"):
                out = hogs.step()
            return hogs, out

    def test_growth_is_counted(self):
        refresh = b"/usr/bin/firefox/12/1000\t%d\t%d\n\nRefreshing:\n"
        hogs, out = self.feed(b"Refreshing:\n" + refresh % (10, 100) + refresh % (15, 400))
        self.assertEqual(out, {"firefox": [400, 15]})
        self.assertTrue(hogs.active)

    def test_endless_output_is_given_up(self):
        for data in (b"Refreshing:\n" * 200000, b"x" * (c.NETHOGS_READ + 5)):
            hogs, out = self.feed(data)
            self.assertEqual((out, hogs.proc, hogs.buffer), ({}, None, b""))
            self.assertGreater(hogs.retry_at, time.monotonic() + 3000)

    def test_an_unfinished_refresh_cannot_grow_forever(self):
        with mock.patch.object(c, "NETHOGS_BUFFER", 1000):
            hogs, _ = self.feed(b"x" * 1001)
        self.assertIsNone(hogs.proc)

    def test_too_many_programs_start_it_afresh(self):
        with mock.patch.object(c, "NETHOGS_PROGRAMS", 1):
            hogs, _ = self.feed(b"a/1/0\t1\t1\nb/2/0\t1\t1\nRefreshing:\n")
        self.assertIsNone(hogs.proc)
        self.assertEqual(hogs.retry_at, 0)


class Details(unittest.TestCase):
    now = datetime.datetime(2026, 5, 20, 14, 40)  # A Wednesday.

    def at(self, **back):
        return (self.now - datetime.timedelta(**back)).timestamp()

    def test_slots(self):
        for name, unit, count in (("day", "hour", 24), ("week", "day", 7), ("month", "day", 30)):
            got, starts = c.slot_starts(name, None, self.now)
            self.assertEqual((got, len(starts)), (unit, count))
            self.assertEqual(starts, sorted(starts))
        self.assertEqual(c.slot_starts("all", None, self.now)[1], [c.midnight(self.now.date())])
        self.assertEqual(len(c.slot_starts("all", self.at(days=31), self.now)[1]), 32)
        unit, starts = c.slot_starts("all", self.at(days=40), self.now)
        self.assertEqual((unit, len(starts)), ("week", 7))
        self.assertLessEqual(starts[0], self.at(days=40))
        self.assertEqual({datetime.date.fromtimestamp(s).weekday() for s in starts}, {0})

    def test_every_byte_lands_in_one_slot(self):
        store = c.Store(":memory:")
        for back in range(400):
            store.add("Home", {"firefox": (10, 1)}, self.at(hours=back * 5))
        for name in c.RANGES:
            details = c.build_details(store, name, self.now)
            start = details["starts"][0]
            expected = sum(rx for _, _, rx, _ in store.totals(start))
            self.assertEqual(sum(sum(s["rx"]) for s in details["series"]), expected)

    def test_comparison_covers_the_same_part_of_the_period_before(self):
        store = c.Store(":memory:")
        store.add("Home", {"old": (1, 1)}, self.at(days=3))
        store.add("Home", {"firefox": (100, 10)}, self.at(days=1, hours=2))
        store.add("Home", {"firefox": (999, 999)}, self.at(days=1, hours=-2))  # Later than now, yesterday.
        self.assertEqual(c.build_details(store, "day", self.now)["previous"],
                         [{"network": "Home", "app": "firefox", "rx": 100, "tx": 10}])
        self.assertIsNone(c.build_details(store, "week", self.now)["previous"])  # Not recording yet.
        self.assertIsNone(c.build_details(store, "all", self.now)["previous"])


class Reports(unittest.TestCase):
    def test_ranges(self):
        now = datetime.datetime(2026, 3, 10, 15, 30)
        self.assertEqual(datetime.datetime.fromtimestamp(c.range_start("day", now)), datetime.datetime(2026, 3, 10))
        self.assertEqual(datetime.datetime.fromtimestamp(c.range_start("week", now)), datetime.datetime(2026, 3, 4))
        self.assertEqual(c.range_start("all", now), 0)

    def test_report(self):
        store = c.Store(":memory:")
        store.add("Home", {"a": [10, 1], "b": [50, 5], "": [900, 9]})
        store.add("Home", {"a": [10, 1]})
        store.add("Cafe", {"a": [5000, 0]})
        store.add("Cafe", {"a": [7, 7]}, now=86400 * 400)
        report = c.build_report(store, "day", ["Home"], False)
        home, cafe = report["networks"]
        self.assertEqual((home["name"], home["current"], home["rx"], home["tx"]), ("Home", True, 970, 16))
        self.assertEqual([a["name"] for a in home["apps"]], ["b", "a", ""])
        self.assertEqual(home["apps"][1]["rx"], 20)
        self.assertEqual(cafe["rx"], 5000)
        self.assertEqual(report["today"]["rx"], 5970)

    def test_a_negative_remainder_corrects_the_total_but_is_not_shown(self):
        store = c.Store(":memory:")
        store.add("Home", {"a": [600, 5], "": [-100, 0]})
        home = c.build_report(store, "day", [], False)["networks"][0]
        self.assertEqual((home["rx"], [a["name"] for a in home["apps"]]), (500, ["a"]))

    def test_old_rows_are_pruned(self):
        store = c.Store(":memory:")
        store.add("Home", {"a": [1, 1]}, now=1000)
        store.add("Home", {"a": [2, 2]}, now=1000 + 400 * 86400)
        self.assertEqual(store.totals(0), [("Home", "a", 2, 2)])


if __name__ == "__main__":
    unittest.main()
