import importlib.machinery
import importlib.util
import os
import shlex
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("status", os.path.join(HERE, "..", "bin", "wattson-status"))
spec = importlib.util.spec_from_loader("status", loader)
status = importlib.util.module_from_spec(spec)
loader.exec_module(status)

def fixture(name):
    with open(os.path.join(HERE, "fixtures", name)) as f:
        return f.read()


FIXTURE = fixture("powertop-root.csv")
NOPW = fixture("powertop-nopw.csv")
HW = {"screenPct": 100, "keyboardPct": 10, "bluetoothOn": False}


def write_tree(root, files):
    for rel, value in files.items():
        path = os.path.join(root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(value + "\n")


class ParseReport(unittest.TestCase):
    def setUp(self):
        self.r = status.parse_report(FIXTURE)

    def test_discharge_rate(self):
        self.assertEqual(self.r["dischargeWatts"], 14.6)

    def test_consumers_with_watts(self):
        c = self.r["consumers"]
        self.assertEqual(len(c), 5)
        self.assertEqual(c[0]["name"], "chromium")
        self.assertEqual(c[0]["category"], "Process")
        self.assertAlmostEqual(c[0]["watts"], 3.12)
        self.assertAlmostEqual(c[2]["watts"], 0.45)

    def test_markup_is_neutralised(self):
        for c in self.r["consumers"]:
            for v in (c["name"], c["description"]):
                self.assertNotIn("<", v)
                self.assertNotIn(">", v)

    def test_commas_in_description_kept(self):
        self.assertIn("--flag,a,b", self.r["consumers"][2]["description"])

    def test_devices_deduplicated(self):
        names = [d["name"] for d in self.r["devices"]]
        self.assertEqual(names.count("Display backlight"), 1)

    def test_tunables_flag_input_devices(self):
        t = self.r["tunables"]
        self.assertEqual(len(t), 4)
        self.assertFalse(t[0]["risky"])
        self.assertTrue(t[1]["risky"])
        self.assertTrue(t[2]["counterproductive"])

    def test_empty_report_without_root(self):
        r = status.parse_report("# Top 10 Power Consumers\n\nUsage,Events/s,Category,Description\n,,,\n")
        self.assertEqual(r["consumers"], [])
        self.assertIsNone(r["dischargeWatts"])


class QuotedNoEstimates(unittest.TestCase):
    def setUp(self):
        self.r = status.parse_report(NOPW)

    def test_quoted_descriptions_with_commas(self):
        c = self.r["consumers"]
        self.assertEqual(c[2]["name"], "node")
        self.assertIn("--title=a,b", c[2]["description"])
        self.assertNotIn('"', c[6]["description"])
        self.assertIn("=,Arch Linux", c[6]["description"])
        self.assertEqual(c[2]["cpu"], 9.5)
        self.assertIsNone(c[2]["watts"])

    def test_kernel_threads_are_not_processes(self):
        c = self.r["consumers"][3]
        self.assertTrue(c["kernel"])
        self.assertEqual(c["name"], "irq/149-bce_dma")

    def test_advice_ranks_by_cpu_and_groups_browser_processes(self):
        titles = [a["title"] for a in status.advise({"watts": 13.4, "onBattery": True}, self.r, HW, 12)]
        self.assertTrue(titles[0].startswith("Draining fast"))
        self.assertTrue(titles[1].startswith("Screen brightness is 100%"))
        self.assertIn("node is busy (10% CPU, 36 wakeups/s)", titles)
        self.assertIn("chromium is busy (1% CPU, 84 wakeups/s)", titles)
        self.assertFalse(any("bce_dma" in t for t in titles))
        self.assertTrue(any(t.startswith("Graphics is busy") for t in titles))
        self.assertIn("1 power setting not tuned", titles)

    def test_apps_group_processes_and_skip_kernel(self):
        apps = self.r["apps"]
        self.assertEqual([a["name"] for a in apps], ["node", "chromium"])
        self.assertEqual(apps[1]["events"], 84)

    def test_services_get_gentle_advice(self):
        self.assertTrue(status.is_service("[PID 1339] /usr/sbin/tailscaled --state=x"))
        self.assertTrue(status.is_service("[PID 9] /usr/lib/systemd/systemd-journald"))
        self.assertFalse(status.is_service("[PID 7] /usr/lib/chromium/chromium --type=gpu"))
        self.assertFalse(status.is_service("[PID 8] /usr/bin/node app.js"))
        tip = status.process_tip({"name": "tailscaled", "cpu": 0.2, "events": 114, "watts": None, "service": True})
        self.assertEqual(tip["level"], "low")
        self.assertNotIn("Quit", tip["detail"])

    def test_sudo_sh_quotes_safely(self):
        self.assertEqual(status.sudo_sh("echo '1' > '/x';"), "sudo sh -c \"echo '1' > '/x';\"")
        cmd = status.sudo_sh("for i in /a*; do echo 'x' > $i; done;")
        self.assertEqual(shlex.split(cmd)[3], "for i in /a*; do echo 'x' > $i; done;")

    def test_cpu_usage_units(self):
        self.assertEqual(status.cpu_pct("21.8 ms/s"), 2.18)
        self.assertAlmostEqual(status.cpu_pct("149.4 us/s"), 0.01494)
        self.assertEqual(status.cpu_pct(" 2.2%"), 2.2)


class Advice(unittest.TestCase):
    def advice(self, watts=14.6, hw=HW):
        battery = {"watts": watts, "hoursLeft": 2.5, "onBattery": True}
        return status.advise(battery, status.parse_report(FIXTURE), hw, 12)

    def test_headline_and_culprits(self):
        titles = [a["title"] for a in self.advice()]
        self.assertTrue(titles[0].startswith("Draining fast"))
        self.assertTrue(any(t.startswith("chromium is busy (~3.1 W)") for t in titles))
        self.assertTrue(any(t.startswith("Screen brightness") for t in titles))
        self.assertTrue(any(t.startswith("Graphics is busy") for t in titles))

    def test_charging_is_not_drain(self):
        battery = {"watts": 39.0, "onBattery": False, "status": "Charging"}
        a = status.advise(battery, status.parse_report(NOPW), {"screenPct": 30}, 12)
        self.assertFalse(any(x["title"].startswith(("Draining", "Nothing stands out")) for x in a))

    def test_quiet_system(self):
        quiet = {"consumers": [], "devices": [], "tunables": [], "dischargeWatts": 5}
        a = status.advise({"watts": 5, "onBattery": True}, quiet, {"screenPct": 30}, 12)
        self.assertEqual([x["title"] for x in a], ["Nothing stands out"])

    def test_no_headline_below_threshold(self):
        self.assertFalse(any(a["title"].startswith("Draining") for a in self.advice(watts=6)))

    def test_tuning_command_skips_risky_and_is_quoted(self):
        tune = next(a for a in self.advice() if "not tuned" in a["title"])
        self.assertTrue(tune["title"].startswith("2 power settings"))
        self.assertNotIn("5-5", tune["command"])
        self.assertNotIn("min_perf_pct", tune["command"])
        self.assertTrue(tune["command"].startswith('sudo sh -c "'), tune["command"])
        argv = shlex.split(tune["command"])
        self.assertEqual(argv[:3], ["sudo", "sh", "-c"])
        self.assertIn("dirty_ratio", argv[3])


class Duration(unittest.TestCase):
    def test_snaps_to_allowed_lengths(self):
        self.assertEqual(status.parse_duration("30"), 30)
        self.assertEqual(status.parse_duration("45"), 30)
        self.assertEqual(status.parse_duration("1000"), 60)
        self.assertEqual(status.parse_duration("1"), 10)
        self.assertEqual(status.parse_duration("; rm -rf /"), 20)

    def test_helper_rejects_other_lengths_before_running_powertop(self):
        import subprocess
        helper = os.path.join(HERE, "..", "bin", "powertop-report")
        for args in (["15"], ["20; id"], ["--time=999"], ["20", "30"]):
            p = subprocess.run(["sh", helper] + args, capture_output=True)
            self.assertEqual(p.returncode, 2, args)


class HelperState(unittest.TestCase):
    def test_missing_helper_needs_setup(self):
        old = status.HELPER
        status.HELPER = "/nonexistent/wattson/powertop-report"
        try:
            self.assertEqual(status.helper_state(), "not-installed")
            self.assertEqual(status.run_helper(20)[0], "not-installed")
        finally:
            status.HELPER = old


class Hardware(unittest.TestCase):
    def test_backlights_and_bluetooth(self):
        with tempfile.TemporaryDirectory() as d:
            write_tree(d, {
                "backlight/appletb_backlight/brightness": "2", "backlight/appletb_backlight/max_brightness": "2",
                "backlight/intel_backlight/brightness": "8888", "backlight/intel_backlight/max_brightness": "17777",
                "leds/:white:kbd_backlight/brightness": "1466", "leds/:white:kbd_backlight/max_brightness": "14660",
                "rfkill/rfkill0/type": "bluetooth", "rfkill/rfkill0/soft": "1", "rfkill/rfkill0/hard": "0",
            })
            self.assertEqual(status.read_hardware(d), {"screenPct": 50, "keyboardPct": 10, "bluetoothOn": False})


class Battery(unittest.TestCase):
    def test_current_times_voltage(self):
        with tempfile.TemporaryDirectory() as d:
            b = os.path.join(d, "BAT0")
            os.mkdir(b)
            for k, v in {"type": "Battery", "present": "1", "status": "Discharging", "capacity": "51",
                         "current_now": "1238000", "voltage_now": "11332000", "charge_now": "2563000"}.items():
                with open(os.path.join(b, k), "w") as f:
                    f.write(v + "\n")
            r = status.read_battery(d)
            self.assertTrue(r["onBattery"])
            self.assertAlmostEqual(r["watts"], 14.03, places=2)
            self.assertAlmostEqual(r["hoursLeft"], 2.07, places=2)

    def test_no_battery(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(status.read_battery(d), {"present": False, "onBattery": False})


if __name__ == "__main__":
    unittest.main()
