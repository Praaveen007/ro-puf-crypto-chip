#!/usr/bin/env python3
"""
puf_campaign.py - measurement campaign for the PUF security chip on PYNQ-Z2.

Collects every data set the statistical report needs, with the chip
temperature and supply voltages (Zynq XADC) logged next to each reading.
Run it on the board (Jupyter terminal or "!python3 puf_campaign.py ..."
from a notebook), with SW0 UP (factory mode) unless noted.

  python3 puf_campaign.py --board 1 enroll                 # once per board
  python3 puf_campaign.py --board 1 puf --cond ref --reps 100
  python3 puf_campaign.py --board 1 puf --cond hot --reps 50     # while heating
  python3 puf_campaign.py --board 1 boot --n 1000          # PL reload + BOOT
  python3 puf_campaign.py --board 1 trng --blocks 2        # 2 x 1,048,576 raw samples
  python3 puf_campaign.py --board 1 restart                # 1000 x 1000 restart matrix
  python3 puf_campaign.py --board 1 rand --mbit 10         # conditioned output
  python3 puf_campaign.py --board 1 sensor-idle --minutes 30
  python3 puf_campaign.py --board 1 sensor-clock --trials 20
  python3 puf_campaign.py --board 1 timing --n 50
  python3 puf_campaign.py --board 1 quick                  # short version of everything

Everything is appended to ./campaign_data/ (CSV + binary files). Copy that
folder from every board to a PC and run scripts/puf_analysis.py on it.

--mock runs the same code against a software stand-in (no board needed) so
the whole pipeline can be checked. Mock numbers are NOT measurements.
"""
import argparse
import csv
import glob
import json
import math
import os
import random
import struct
import time

OUT = "campaign_data"


# ============================================================== XADC (Zynq)
class Xadc:
    """On-die temperature and supplies via the Linux IIO driver (PYNQ image)."""

    def __init__(self):
        self.dev = None
        for d in glob.glob("/sys/bus/iio/devices/iio:device*"):
            try:
                if "xadc" in open(os.path.join(d, "name")).read().lower():
                    self.dev = d
                    break
            except OSError:
                pass

    def _f(self, name):
        with open(os.path.join(self.dev, name)) as f:
            return float(f.read().strip())

    def read(self):
        if self.dev is None:
            return dict(temp_c=float("nan"), vccint_v=float("nan"), vccaux_v=float("nan"))
        out = {}
        try:
            out["temp_c"] = (self._f("in_temp0_raw") + self._f("in_temp0_offset")) * self._f("in_temp0_scale") / 1000.0
        except OSError:
            out["temp_c"] = float("nan")
        for key, pat in (("vccint_v", "vccint"), ("vccaux_v", "vccaux")):
            raw = glob.glob(os.path.join(self.dev, f"in_voltage*_{pat}_raw"))
            try:
                base = raw[0][:-len("_raw")]
                out[key] = self._f(os.path.basename(raw[0])) * self._f(os.path.basename(base) + "_scale") / 1000.0
            except (IndexError, OSError):
                out[key] = float("nan")
        return out


# ============================================================== mock board
class MockChip:
    """Software stand-in with the PufChip interface, for dry runs only."""
    pairs, nb, raw_bits = 512, 14, 210

    def __init__(self, board=1, seed=0):
        r = random.Random(1000 * board + seed)
        self.board = board
        self.f = [1.0 + 0.0075 * r.gauss(0, 1) for _ in range(1026)]     # relative RO freq
        self.tc = [0.0008 * (1 + 0.04 * r.gauss(0, 1)) for _ in range(1026)]
        self.rng = random.Random()
        self.temp = 40.0
        self.window = 4096
        self.thr = 8
        self.tamper = False
        self.enrolled = None
        self.cycles = 0

    def _cnt(self, i):
        f = self.f[i] * (1 - self.tc[i] * (self.temp - 40.0))
        return int(self.window * 2.5 * f + self.rng.gauss(0, 1.2))

    def characterize(self, window=None):
        if window:
            self.window = window
        return [(self._cnt(2 * k), self._cnt(2 * k + 1)) for k in range(self.pairs)]

    def calibrate_threshold(self, keep=None, window=None):
        c = self.characterize(window)
        d = sorted((abs(a - b) for a, b in c), reverse=True)
        self.thr = d[(keep or 226) - 1]
        return self.thr

    def enroll(self):
        c = self.characterize()
        mask = [abs(a - b) >= self.thr for a, b in c]
        sel = [k for k in range(self.pairs) if mask[k]][:self.raw_bits]
        self.enrolled = (sel, [int(c[k][0] > c[k][1]) for k in sel])
        self.cycles = 9_000_000
        return dict(helper=[0] * 28, id="%032x" % (self.board * 0x1234567), kdbg="00" * 16, stable=sum(mask))

    def boot(self, helper=None):
        sel, ref = self.enrolled
        c = self.characterize()
        b = [int(c[k][0] > c[k][1]) for k in sel]
        corr, ok = 0, True
        for blk in range(self.nb):
            e = sum(x != y for x, y in zip(b[15 * blk:15 * blk + 15], ref[15 * blk:15 * blk + 15]))
            corr += e == 1
            ok &= e <= 1
        self.cycles = 8_500_000
        if not ok:
            raise RuntimeError("BOOT failed: ID_MISMATCH (9)")
        return dict(id="%032x" % (self.board * 0x1234567), corrected_blocks=corr)

    def trng_capture(self, nwords=0):
        n = 32768 if not nwords else nwords
        self.cycles = n * 256 + 1024
        return bytes(self.rng.getrandbits(1) for _ in range(32 * n)), dict(
            words=n, samples=32 * n, health_fail=False, fail_kind=None, cycles=self.cycles)

    def trng_restart_matrix(self, restarts=1000, samples=1000):
        return [self.trng_capture((samples + 31) // 32)[0][:samples] for _ in range(restarts)]

    def random(self):
        self.cycles = 9_400
        return os.urandom(32)

    def auth(self, c):
        self.cycles = 640
        return os.urandom(16)

    def session(self, c):
        self.cycles = 640

    def encrypt(self, n, ad, pt, session_key=False):
        self.cycles = 300 + 40 * len(pt)
        return os.urandom(len(pt) + 16)

    def hash(self, m):
        self.cycles = 900 + 30 * len(m)
        return os.urandom(32)

    def char_pair(self, a, b=None, single=False):
        self.cycles = self.window + 40
        return self._cnt(a), self._cnt(a + 1 if b is None else b)

    def sensor(self, enable=True, period=4096, shift=5, window=256):
        self.s_shift = shift

    def sensor_info(self):
        return dict(base0=640, base1=650, last=641, measurements=1, alarms=int(self.tamper), tamper=self.tamper)

    def status(self):
        return dict(tamper=self.tamper, key_valid=self.enrolled is not None and not self.tamper)

    def clear_tamper(self):
        self.tamper = False

    def _r(self, off):
        return self.cycles


class MockClocks:
    def __init__(self, chip):
        self.chip, self._f = chip, 100.0

    @property
    def fclk0_mhz(self):
        return self._f

    @fclk0_mhz.setter
    def fclk0_mhz(self, f):
        # IO PLL 1000 MHz / integer divider, like the real PS
        self._f = 1000.0 / max(1, round(1000.0 / f))
        if abs(self._f - 100.0) / 100.0 > 2 ** -self.chip.s_shift:
            self.chip.tamper = True


# ============================================================== helpers
def open_csv(name, header):
    path = os.path.join(OUT, name)
    new = not os.path.exists(path)
    f = open(path, "a", newline="")
    w = csv.writer(f)
    if new:
        w.writerow(header)
    return f, w


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%S")


class Ctx:
    def __init__(self, a):
        self.a = a
        self.board = a.board
        self.mock = a.mock
        self.xadc = Xadc()
        self.chip = None
        self.clocks = None
        self.connect()

    def connect(self):
        if self.mock:
            if self.chip is None:
                self.chip = MockChip(self.board)
                self.clocks = MockClocks(self.chip)
            return self.chip
        from puf_pynq import PufChip              # noqa: E402 (board only)
        self.chip = PufChip(self.a.bitfile)       # (re)downloads the bitstream = PL power-up
        from pynq.ps import Clocks
        self.clocks = Clocks
        return self.chip

    def env(self):
        e = self.xadc.read()
        if self.mock:
            e = dict(temp_c=self.chip.temp + random.gauss(0, 0.2), vccint_v=1.0, vccaux_v=1.8)
        return e

    def cycles(self):
        return self.chip._r(0x0E0)

    def helper_path(self):
        return os.path.join(OUT, f"helper_board{self.board}.json")


# ============================================================== tasks
def t_enroll(c):
    ch = c.chip
    thr = ch.calibrate_threshold(window=c.a.window)
    info = ch.enroll()
    cyc = c.cycles()
    e = c.env()
    with open(c.helper_path(), "w") as f:
        json.dump(dict(helper=info["helper"], id=info["id"], threshold=thr, window=c.a.window,
                       stable=info["stable"], temp_c=e["temp_c"], time=now(), mock=c.mock), f, indent=1)
    with open(os.path.join(OUT, f"factory_secret_board{c.board}.json"), "w") as f:
        json.dump(dict(kdbg=info["kdbg"], id=info["id"]), f)   # keep private (debug key)
    f, w = open_csv("timing.csv", ["board", "cmd", "cycles", "wall_us", "time", "mock"])
    w.writerow([c.board, "ENROLL", cyc, "", now(), int(c.mock)]); f.close()
    print(f"enrolled board {c.board}: threshold {thr} counts, {info['stable']} stable pairs, ID {info['id']}")


def t_puf(c):
    ch = c.chip
    f, w = open_csv("puf_raw.csv", ["board", "cond", "rep", "time", "temp_c", "vccint_v", "window",
                                    "pair", "cntA", "cntB", "mock"])
    if c.mock and c.a.cond.startswith("hot"):
        ch.temp = 65.0
    for rep in range(c.a.reps):
        e0 = c.env()
        counts = ch.characterize(window=c.a.window)
        e1 = c.env()
        t = (e0["temp_c"] + e1["temp_c"]) / 2
        v = (e0["vccint_v"] + e1["vccint_v"]) / 2
        ts = now()
        for k, (a_, b_) in enumerate(counts):
            w.writerow([c.board, c.a.cond, rep, ts, f"{t:.2f}", f"{v:.4f}", c.a.window, k, a_, b_, int(c.mock)])
        f.flush()
        print(f"  {c.a.cond} rep {rep + 1}/{c.a.reps}  T = {t:.1f} C  VCCINT = {v:.3f} V")
    f.close()
    if c.mock:
        ch.temp = 40.0


def t_boot(c):
    with open(c.helper_path()) as fh:
        hp = json.load(fh)
    f, w = open_csv("boot.csv", ["board", "trial", "time", "temp_c", "ok", "error", "corrected_blocks",
                                 "id_match", "cycles", "mock"])
    n_ok = 0
    for i in range(c.a.n):
        ch = c.connect() if (not c.mock and i > 0) else c.chip   # real: reload bitstream = PL power-up
        e = c.env()
        try:
            r = ch.boot(hp["helper"])
            ok, err, corr, idm = 1, "", r["corrected_blocks"], int(r["id"] == hp["id"])
        except Exception as ex:                                   # PufError
            ok, err, corr, idm = 0, str(ex), "", 0
        n_ok += ok
        w.writerow([c.board, i, now(), f"{e['temp_c']:.2f}", ok, err, corr, idm, c.cycles(), int(c.mock)])
        if (i + 1) % 50 == 0 or not ok:
            f.flush()
            print(f"  boot {i + 1}/{c.a.n}: {n_ok} ok" + ("" if ok else f"   FAILED: {err}"))
    f.close()


def t_trng(c):
    ch = c.chip
    f, w = open_csv("trng_meta.csv", ["board", "file", "samples", "health_fail", "fail_kind", "temp_c",
                                      "cycles", "time", "mock"])
    for k in range(c.a.blocks):
        e = c.env()
        smp, info = ch.trng_capture(0)
        name = f"trng_raw_board{c.board}_{int(time.time())}_{k}.bin"
        with open(os.path.join(OUT, name), "wb") as fb:
            fb.write(smp)
        w.writerow([c.board, name, info["samples"], int(info["health_fail"]), info["fail_kind"] or "",
                    f"{e['temp_c']:.2f}", info["cycles"], now(), int(c.mock)])
        print(f"  {name}: {info['samples']} samples, {100.0 * sum(smp) / len(smp):.2f} % ones, "
              f"health fail = {info['health_fail']}")
    f.close()


def t_restart(c):
    rows = c.chip.trng_restart_matrix(c.a.restarts, 1000)
    name = f"trng_restart_board{c.board}_{int(time.time())}.bin"
    with open(os.path.join(OUT, name), "wb") as fb:
        for r in rows:
            fb.write(r)
    print(f"  {name}: {len(rows)} restarts x 1000 samples")


def t_rand(c):
    nbytes = int(c.a.mbit * 1_000_000 / 8)
    name = f"rand_board{c.board}_{int(time.time())}.bin"
    t0 = time.time()
    with open(os.path.join(OUT, name), "wb") as fb:
        done = 0
        while done < nbytes:
            fb.write(c.chip.random())
            done += 32
    dt = time.time() - t0
    print(f"  {name}: {8 * done / 1e6:.1f} Mbit in {dt:.0f} s")


def t_sensor_idle(c):
    ch = c.chip
    ch.clear_tamper()
    ch.sensor(True, period=c.a.period, shift=5, window=256)
    f, w = open_csv("sensor_idle.csv", ["board", "time", "elapsed_s", "temp_c", "vccint_v", "tamper",
                                        "base0", "base1", "last", "measurements", "alarms", "mock"])
    t_end = time.time() + 60 * c.a.minutes
    t0 = time.time()
    n_alarm = 0
    while time.time() < t_end:
        e = c.env()
        s = ch.sensor_info()
        w.writerow([c.board, now(), f"{time.time() - t0:.1f}", f"{e['temp_c']:.2f}", f"{e['vccint_v']:.4f}",
                    int(s["tamper"]), s["base0"], s["base1"], s["last"], s["measurements"], s["alarms"], int(c.mock)])
        if s["tamper"]:
            n_alarm += 1
            print(f"  ALARM at {time.time() - t0:.0f} s (T = {e['temp_c']:.1f} C)")
            ch.clear_tamper()
        f.flush()
        time.sleep(c.a.poll if not c.mock else 0)
        if c.mock and time.time() - t0 > 2:
            break
    f.close()
    print(f"  idle run: {n_alarm} false alarms in {(time.time() - t0) / 60:.1f} min")


def t_sensor_clock(c):
    ch, clk = c.chip, c.clocks
    targets = [100.0, 111.1, 125.0, 90.9, 83.3]          # IO PLL 1000 MHz / 10, 9, 8, 11, 12
    f, w = open_csv("sensor_clock.csv", ["board", "trial", "f_set_mhz", "f_actual_mhz", "step_pct",
                                         "detected", "key_wiped", "temp_c", "time", "mock"])
    hp = None
    if os.path.exists(c.helper_path()):
        hp = json.load(open(c.helper_path()))
    for t in range(c.a.trials):
        for fs in targets:
            clk.fclk0_mhz = 100.0
            ch.clear_tamper()
            ch.sensor(True, period=c.a.period, shift=5, window=c.a.swin)
            if hp:
                try:
                    ch.boot(hp["helper"])
                except Exception:
                    pass
            time.sleep(0.2 if not c.mock else 0)          # baseline settles
            key_before = ch.status().get("key_valid", False)
            clk.fclk0_mhz = fs
            fa = clk.fclk0_mhz
            time.sleep(0.2 if not c.mock else 0)
            st = ch.status()
            clk.fclk0_mhz = 100.0
            e = c.env()
            w.writerow([c.board, t, fs, f"{fa:.3f}", f"{100.0 * (fa - 100.0) / 100.0:.2f}", int(st["tamper"]),
                        int(key_before and not st.get("key_valid", False)), f"{e['temp_c']:.2f}", now(), int(c.mock)])
        f.flush()
        print(f"  clock-step trial {t + 1}/{c.a.trials} done")
    ch.clear_tamper()
    f.close()


def t_timing(c):
    ch = c.chip
    hp = json.load(open(c.helper_path())) if os.path.exists(c.helper_path()) else None
    f, w = open_csv("timing.csv", ["board", "cmd", "cycles", "wall_us", "time", "mock"])
    ops = []
    if hp:
        ops.append(("BOOT", lambda: ch.boot(hp["helper"])))
        ops += [("AUTH", lambda: ch.auth(os.urandom(16))),
                ("SESSION", lambda: ch.session(os.urandom(16))),
                ("ENC_64B", lambda: ch.encrypt(os.urandom(16), b"hdr", os.urandom(64))),
                ("ENC_1KB", lambda: ch.encrypt(os.urandom(16), b"hdr", os.urandom(1024)))]
    ops += [("RAND_256b", ch.random),
            ("HASH_64B", lambda: ch.hash(os.urandom(64))),
            ("HASH_1KB", lambda: ch.hash(os.urandom(1024))),
            ("CHAR_pair", lambda: ch.char_pair(0)),
            ("TRNG_CAP_1kbit", lambda: ch.trng_capture(32))]
    for name, fn in ops:
        for _ in range(c.a.n if name != "BOOT" else min(c.a.n, 10)):
            t0 = time.perf_counter()
            fn()
            dt = (time.perf_counter() - t0) * 1e6
            w.writerow([c.board, name, c.cycles(), f"{dt:.1f}", now(), int(c.mock)])
        print(f"  {name}: {c.cycles()} cycles")
    f.close()


def main():
    global OUT
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--board", type=int, required=True, help="board number (label each board)")
    p.add_argument("--bitfile", default="puf_sec.bit")
    p.add_argument("--mock", action="store_true", help="software stand-in, no board (pipeline check only)")
    p.add_argument("--out", default="campaign_data")
    p.add_argument("task", choices=["enroll", "puf", "boot", "trng", "restart", "rand", "sensor-idle",
                                    "sensor-clock", "timing", "quick"])
    p.add_argument("--cond", default="ref", help="label of the condition (ref, repeat, hot, cold, ...)")
    p.add_argument("--reps", type=int, default=100)
    p.add_argument("--window", type=int, default=4096, help="measurement window (clock cycles)")
    p.add_argument("--n", type=int, default=1000)
    p.add_argument("--blocks", type=int, default=1)
    p.add_argument("--restarts", type=int, default=1000)
    p.add_argument("--mbit", type=float, default=10.0)
    p.add_argument("--minutes", type=float, default=30.0)
    p.add_argument("--poll", type=float, default=1.0)
    p.add_argument("--period", type=int, default=4096, help="sensor period (cycles)")
    p.add_argument("--trials", type=int, default=20)
    p.add_argument("--swin", type=int, default=1024, help="sensor measurement window (cycles)")
    a = p.parse_args()
    OUT = a.out
    os.makedirs(OUT, exist_ok=True)
    c = Ctx(a)
    if c.xadc.dev is None and not a.mock:
        print("note: XADC not found under /sys/bus/iio - temperature will be NaN")
    # record the PL clock: all cycle counts and windows are in FCLK0 cycles
    try:
        fclk = c.clocks.fclk0_mhz
        print(f"FCLK0 = {fclk:.3f} MHz")
        with open(os.path.join(OUT, "clock.txt"), "a") as fh:
            fh.write(f"{now()} board {a.board} task {a.task} FCLK0_MHz {fclk:.3f}\n")
    except Exception as ex:
        print(f"note: could not read FCLK0 ({ex})")
    tasks = dict(enroll=t_enroll, puf=t_puf, boot=t_boot, trng=t_trng, restart=t_restart, rand=t_rand,
                 timing=t_timing)
    tasks["sensor-idle"] = t_sensor_idle
    tasks["sensor-clock"] = t_sensor_clock
    if a.task == "quick":
        a.reps, a.n, a.restarts, a.mbit, a.minutes, a.trials = 10, 50, 100, 1.0, 2.0, 3
        for name in ("enroll", "puf", "boot", "trng", "restart", "rand", "sensor-idle", "sensor-clock", "timing"):
            print(f"== {name}")
            if name == "puf":
                for cond in ("ref", "hot"):
                    a.cond = cond
                    t_puf(c)
                a.cond = "ref"
                continue
            tasks[name](c)
    else:
        tasks[a.task](c)


if __name__ == "__main__":
    main()
