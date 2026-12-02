#!/usr/bin/env python3
"""Unit tests for heat's cooling policy, against fake sensors and fake pmset."""
import json
import os
import re
import select
import subprocess
import sys
import tempfile
import time

TESTS = os.path.dirname(os.path.realpath(__file__))
HEAT = os.path.join(os.path.dirname(TESTS), "heat")


class Run:
    def __init__(self, tmp):
        self.t = 1_000_000
        self.lp_file = os.path.join(tmp, "lp")
        self.state = os.path.join(tmp, "state.json")
        self.log = os.path.join(tmp, "log.csv")
        self.ps_calls = os.path.join(tmp, "ps_calls")
        with open(self.lp_file, "w") as fh:
            fh.write("0")

    def env(self, cpu):
        payload = "none" if cpu is None else json.dumps(
            {"cpu": cpu, "max": cpu + 10, "cluster": 60, "hotspot": cpu + 10,
             "core_n": 33, "cluster_n": 16, "valid_n": 100})
        return dict(os.environ,
                    HEAT_SMC=os.path.join(TESTS, "fake_sensors.sh"),
                    HEAT_PMSET=os.path.join(TESTS, "fake_pmset.sh"),
                    HEAT_SUDO=os.path.join(TESTS, "fake_sudo.sh"),
                    HEAT_PS=os.path.join(TESTS, "fake_ps.sh"),
                    HEAT_FAKE_PS_COUNT=self.ps_calls,
                    HEAT_FAKE_STATE=self.lp_file,
                    HEAT_FAKE_JSON=payload,
                    HEAT_STATE=self.state,
                    HEAT_LOG=self.log,
                    HEAT_NOW=str(self.t))

    def aw(self, *args, cpu=70):
        return subprocess.run([HEAT] + list(args), capture_output=True, text=True,
                              env=self.env(cpu), timeout=20)

    def ps_count(self):
        try:
            with open(self.ps_calls) as fh:
                return len(fh.read().splitlines())
        except OSError:
            return 0

    def read(self):
        d = {}
        with open(self.lp_file) as fh:
            d["lp"] = int(fh.read().strip() or 0)
        d["slept"] = os.path.exists(self.lp_file + ".slept")
        try:
            with open(self.state) as fh:
                d.update(json.load(fh))
        except OSError:
            pass
        return d


results = []


def check(name, cond):
    results.append((name, bool(cond)))


def case_hot(tmp):
    r = Run(tmp)
    out = r.aw("guard", cpu=90)
    d = r.read()
    check("hot_promotes", d["lp"] == 1 and d["lp_owned"] is True)
    check("hot_logged", "low power mode on" in out.stdout)
    row = open(r.log).read().strip().splitlines()[-1].split(",")
    check("csv_written", float(row[1]) == 90 and row[-2] == "1" and row[-1] == "1")


def case_cooling_hold(tmp):
    r = Run(tmp)
    r.aw("guard", cpu=90)
    r.t += 1
    r.aw("guard", cpu=60)
    check("cooling_countdown_starts", r.read()["lp"] == 1 and r.read()["cool_since"] is not None)
    r.t += 601
    out = r.aw("guard", cpu=60)
    d = r.read()
    check("cooling_restores", d["lp"] == 0 and d["lp_owned"] is False)
    check("cooling_logged", "restored" in out.stdout)


def case_warm_reset(tmp):
    r = Run(tmp)
    r.aw("guard", cpu=90)
    r.t += 1
    r.aw("guard", cpu=60)
    r.t += 10
    r.aw("guard", cpu=70)
    d = r.read()
    check("warm_resets_hold", d["lp"] == 1 and d["cool_since"] is None)


def case_preexisting_lpm(tmp):
    r = Run(tmp)
    with open(r.lp_file, "w") as fh:
        fh.write("1")
    out = r.aw("guard", cpu=95)
    d = r.read()
    check("preexisting_lpm_untouched", d["lp"] == 1)
    check("preexisting_not_owned", d["lp_owned"] is False)
    check("preexisting_note", "already on" in out.stdout)
    r.aw("guard", cpu=60)
    check("preexisting_never_cleared", r.read()["lp"] == 1)


def case_user_override(tmp):
    r = Run(tmp)
    r.aw("guard", cpu=90)
    with open(r.lp_file, "w") as fh:
        fh.write("0")
    out = r.aw("guard", cpu=60)
    d = r.read()
    check("override_drops_ownership", d["lp_owned"] is False)
    check("override_not_rewritten", d["lp"] == 0)
    check("override_logged", "externally" in out.stdout)


def case_safety_sleep(tmp):
    r = Run(tmp)
    r.aw("guard", cpu=93)
    d = r.read()
    check("safety_needs_streak", d["slept"] is False and d["hot_streak"] == 1)
    r.aw("guard", cpu=94)
    d = r.read()
    check("safety_sleeps", d["slept"] and d["lp"] == 0 and d["lp_owned"] is False)


def case_sensor_lost(tmp):
    r = Run(tmp)
    r.aw("guard", cpu=90)
    r.aw("guard", cpu=None)
    d = r.read()
    check("sensor_lost_restores", d["lp"] == 0 and d["lp_owned"] is False)


def case_no_sensor_idle(tmp):
    r = Run(tmp)
    out = r.aw("guard", cpu=None)
    check("no_sensor_no_write", r.read()["lp"] == 0)
    check("no_sensor_logged", "nothing to do" in out.stdout)


def case_agent_defer(tmp):
    r = Run(tmp)
    os.environ["HEAT_FAKE_AGENT"] = "omp"
    try:
        r.aw("guard", cpu=93)
        r.aw("guard", cpu=95)
        d = r.read()
        check("agent_defers_sleep", d["slept"] is False and d["lp"] == 1 and d["lp_owned"] is True)
        check("agent_resets_streak", d["hot_streak"] == 0)
        r.aw("guard", cpu=95)
        r.aw("guard", cpu=96)
        check("agent_keeps_deferring", r.read()["slept"] is False)
    finally:
        del os.environ["HEAT_FAKE_AGENT"]


def case_status(tmp):
    r = Run(tmp)
    out = r.aw("status", cpu=71)
    check("status_reports_cpu", "71.0" in out.stdout)
    check("status_reports_lp", "low power mode" in out.stdout)


def case_status_json(tmp):
    r = Run(tmp)
    out = r.aw("status", "--json", cpu=64)
    d = json.loads(out.stdout)
    check("status_json_cpu", d["cpu"] == 64 and d["max"] == 74)
    check("status_json_agents", isinstance(d["agents"], list))
    check("status_json_no_ts", "ts" not in d)
    check("status_json_exit0", out.returncode == 0)


def case_watch_json_once(tmp):
    r = Run(tmp)
    out = r.aw("watch", "--json", "--once", cpu=71)
    lines = [line for line in out.stdout.splitlines() if line.strip()]
    check("watch_once_single_line", len(lines) == 1)
    d = json.loads(lines[0]) if lines else {}
    check("watch_once_schema",
          {"cpu", "max", "cluster", "hotspot", "core_n", "valid_n", "agents",
           "lowpowermode", "lp_owned", "policy", "ts"} <= set(d))
    check("watch_once_cpu", d.get("cpu") == 71)
    check("watch_once_policy", d.get("policy", {}).get("hot_c") == 85)
    check("watch_once_ts",
          re.match(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d$", d.get("ts", "")) is not None)
    check("watch_once_exit0", out.returncode == 0)
    check("watch_once_ps_once", r.ps_count() == 1)


def case_watch_json_no_sensor(tmp):
    r = Run(tmp)
    out = r.aw("watch", "--json", "--once", cpu=None)
    lines = [line for line in out.stdout.splitlines() if line.strip()]
    check("watch_once_no_sensor_line", len(lines) == 1)
    d = json.loads(lines[0]) if lines else {}
    check("watch_once_null_cpu", d.get("cpu") is None and d.get("max") is None)
    check("watch_once_no_sensor_exit1", out.returncode == 1)


def case_watch_stream(tmp):
    r = Run(tmp)
    proc = subprocess.Popen([HEAT, "watch", "--json", "--interval", "0.2"],
                            stdout=subprocess.PIPE, text=True, env=r.env(71))
    lines = []
    try:
        deadline = time.time() + 15
        while len(lines) < 2:
            left = deadline - time.time()
            if left <= 0:
                break
            ready, _, _ = select.select([proc.stdout], [], [], left)
            if not ready:
                break
            line = proc.stdout.readline()
            if not line:
                break
            lines.append(line)
    finally:
        proc.terminate()
        try:
            code = proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
            code = proc.wait()
    parsed = [json.loads(line) for line in lines]
    check("watch_stream_two_lines", len(parsed) == 2)
    check("watch_stream_samples_fresh", [d["cpu"] for d in parsed] == [71, 71])
    check("watch_stream_has_ts", all("ts" in d for d in parsed))
    check("watch_stream_sigterm_clean", code == 0)
    check("watch_stream_caches_ps", r.ps_count() == 1)


def case_guard_scan_gated(tmp):
    r = Run(tmp)
    r.aw("guard", cpu=90)
    check("guard_hot_no_ps", r.ps_count() == 0)
    r.aw("guard", cpu=60)
    check("guard_cool_no_ps", r.ps_count() == 0)
    r.t += 1
    r.aw("guard", cpu=93)
    check("guard_sleep_streak_no_ps", r.ps_count() == 0 and not r.read()["slept"])
    out = r.aw("guard", cpu=93)
    check("guard_sleep_decides_ps", r.ps_count() == 1)
    check("guard_sleep_logged", "sleeping" in out.stdout)
    check("guard_sleep_happened", r.read()["slept"])


def case_csv_rotation(tmp):
    r = Run(tmp)
    with open(r.log, "wb") as fh:
        fh.write(b"x" * (4 * 1024 * 1024 + 1))
    r.aw("guard", cpu=90)
    rotated = os.path.exists(r.log + ".1")
    fresh = os.path.getsize(r.log) < 1024
    check("csv_rotates", rotated and fresh)


def main():
    for case in [case_hot, case_cooling_hold, case_warm_reset, case_preexisting_lpm,
                 case_user_override, case_safety_sleep, case_sensor_lost,
                 case_no_sensor_idle, case_agent_defer, case_status,
                 case_status_json, case_watch_json_once, case_watch_json_no_sensor,
                 case_watch_stream, case_guard_scan_gated, case_csv_rotation]:
        with tempfile.TemporaryDirectory() as tmp:
            case(tmp)
    failed = [name for name, ok in results if not ok]
    for name in failed:
        print(" - %s: failed" % name)
    print(("PASS %d cases" % len(results)) if not failed else ("FAIL (%d)" % len(failed)))
    return 0 if not failed else 1


if __name__ == "__main__":
    sys.exit(main())
