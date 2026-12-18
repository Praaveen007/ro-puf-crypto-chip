"""
puf_pynq.py - driver for the PUF security chip (puf_sec_axi) on PYNQ-Z2.

The same class drives the RTL in simulation (any object with read(off) /
write(off, val) works as 'mmio'), so the driver itself is verified.

Typical flow on the board (Jupyter):
    from puf_pynq import PufChip
    chip = PufChip("puf_sec.bit")
    # factory (SW0 up): pick the stability threshold, enroll, save helper data
    chip.calibrate_threshold()
    info = chip.enroll()
    chip.save_helper("helper_board1.json", info)
    # field (SW0 down), after every power-up:
    chip.boot(PufChip.load_helper("helper_board1.json"))
    resp = chip.auth(challenge)            # 16-byte response
    ct = chip.encrypt(nonce, ad, pt)       # data key, ciphertext || tag
"""
import json
import os
import struct
import time

import ascon_ref as ref

# ---------------------------------------------------------------- register map
CMD, STATUS, ERR, BLK = 0x000, 0x004, 0x008, 0x00C
DIN, NONCE, TAGIN, DOUT, OUTB = 0x010, 0x020, 0x030, 0x040, 0x050
PUF_CFG, SENS_CFG, SENS_WIN = 0x054, 0x058, 0x05C
TAG, RES, ID, DBGNONCE, KDBG = 0x060, 0x070, 0x090, 0x0A0, 0x0B0
CHAR_IDX, CHAR_A, CHAR_B, TRNG_RAW = 0x0C0, 0x0C4, 0x0C8, 0x0CC
SENS_BASE0, SENS_BASE1, SENS_LAST, SENS_NMEAS = 0x0D0, 0x0D4, 0x0D8, 0x0DC
CYCLES, TAMPER_CNT, DBG_STATE, PARAMS, IDREG = 0x0E0, 0x0E4, 0x0E8, 0x0F8, 0x0FC
CAP_LEN, CAP_IDX, CAP_DATA = 0x0EC, 0x0F0, 0x0F4
HELPER = 0x100

OP = dict(ENROLL=0x01, BOOT=0x02, AUTH=0x03, SESSION=0x04, ENC=0x05, DEC=0x06,
          HASH=0x07, RAND=0x08, DBG_CHAL=0x09, DBG_UNLOCK=0x0A, DBG_LOCK=0x0B,
          ZEROIZE=0x0C, CHAR=0x0D, TRNG_RAW=0x0E, CLR_TAMPER=0x0F, ABORT=0x10, TRNG_CAP=0x11)

ERRORS = {0: "OK", 1: "BUSY", 2: "BAD_CMD", 3: "NOT_FACTORY", 4: "NO_KEY", 5: "TAMPER",
          6: "DBG_ACTIVE", 7: "FEW_STABLE", 8: "HELPER", 9: "ID_MISMATCH", 10: "TRNG",
          11: "BAD_TOKEN", 12: "NO_NONCE", 13: "CORE", 14: "ABORTED"}

ST_BITS = dict(busy=1, done=2, key_valid=3, sess_valid=4, tag_ok=5, blk_ready=6, tamper=7,
               dbg_unlocked=8, factory=9, error=10, sensor_on=11, trng_failed=12,
               dbg_nonce=13, blk_pending=14, kdbg_visible=15, bus_error=16, rejected=17)


class PufError(RuntimeError):
    def __init__(self, op, code):
        super().__init__(f"{op} failed: {ERRORS.get(code, code)} ({code})")
        self.code = code


def _b2w(b):
    b = bytes(b) + bytes(-len(b) % 4)
    return list(struct.unpack(f"<{len(b)//4}I", b))


class PufChip:
    def __init__(self, bitfile="puf_sec.bit", mmio=None, base_addr=None, timeout=5.0):
        self.timeout = timeout
        if mmio is None:
            from pynq import MMIO, Overlay
            here = os.path.dirname(os.path.abspath(__file__))
            if not os.path.isabs(bitfile) and not os.path.exists(bitfile):
                bitfile = os.path.join(here, bitfile)
            self.overlay = Overlay(bitfile)
            if base_addr is None:
                names = [k for k in self.overlay.ip_dict if "puf" in k.lower()]
                if not names:
                    raise RuntimeError("puf_sec IP not found; pass base_addr (see Vivado Address Editor)")
                base_addr = self.overlay.ip_dict[names[0]]["phys_addr"]
            mmio = MMIO(base_addr, 0x1000)
        self.mmio = mmio
        if self._r(IDREG) != 0x5EC00001:
            raise RuntimeError(f"wrong ID 0x{self._r(IDREG):08X} - wrong address or bitstream")
        p = self._r(PARAMS)
        self.pairs, self.nb, self.unroll = p & 0xFFFF, (p >> 16) & 0xFF, p >> 24
        # code id: 0xB1 = BCH(255,131) t=18, otherwise Hamming(15,11) x nb blocks
        self.bch = (self.nb == 0xB1)
        self.raw_bits = 255 if self.bch else 15 * self.nb
        self.helper_words = 1 + (self.pairs + 31) // 32 + (self.raw_bits + 31) // 32 + 4

    # ------------------------------------------------------------ low level
    def _r(self, off):
        return self.mmio.read(off) & 0xFFFFFFFF

    def _w(self, off, val):
        self.mmio.write(off, val & 0xFFFFFFFF)

    def _w128(self, off, data):
        for i, w in enumerate(_b2w(bytes(data).ljust(16, b"\0")[:16])):
            self._w(off + 4 * i, w)

    def _rbytes(self, off, nwords):
        return struct.pack(f"<{nwords}I", *[self._r(off + 4 * i) for i in range(nwords)])

    def status(self):
        s = self._r(STATUS)
        return {k: bool((s >> b) & 1) for k, b in ST_BITS.items()}

    def _wait(self):
        t_end = time.monotonic() + self.timeout
        while self._r(STATUS) & (1 << ST_BITS["busy"]):
            if time.monotonic() > t_end:
                raise TimeoutError("chip busy timeout")
        return self._r(ERR) & 0xFF

    def _cmd(self, name, ksel=0, check=True):
        self._w(CMD, OP[name] | (ksel << 8))
        e = self._wait()
        if check and e:
            raise PufError(name, e)
        return e

    # ------------------------------------------------------------ factory
    def char_pair(self, a, b=None, single=False):
        """Raw counts of RO a and b (factory pin required)."""
        b = a + 1 if b is None else b
        self._w(CHAR_IDX, a | (b << 16) | (int(single) << 31))
        self._cmd("CHAR")
        return self._r(CHAR_A), self._r(CHAR_B)

    def characterize(self, window=None):
        """Counts of every PUF pair -> list of (cntA, cntB)."""
        if window:
            self.set_puf_cfg(window, self._r(PUF_CFG) >> 16)
        return [self.char_pair(2 * k, 2 * k + 1) for k in range(self.pairs)]

    def calibrate_threshold(self, keep=None, window=None):
        """Choose the largest threshold that still keeps 'keep' stable pairs
        (default raw_bits + 16), write it to PUF_CFG and return it."""
        keep = keep or (self.raw_bits + 16)
        counts = self.characterize(window)
        diffs = sorted((abs(a - b) for a, b in counts), reverse=True)
        thr = diffs[keep - 1]
        self.set_puf_cfg(window or (self._r(PUF_CFG) & 0xFFFF), thr)
        return thr

    def set_puf_cfg(self, window, threshold):
        self._w(PUF_CFG, (int(threshold) << 16) | int(window))

    def enroll(self):
        """ENROLL (factory pin). Returns dict with helper words, ID and the
        debug key (for the manufacturer's database - keep it secret)."""
        self._cmd("ENROLL")
        return dict(helper=[self._r(HELPER + 4 * i) for i in range(self.helper_words)],
                    id=self._rbytes(ID, 4).hex(), kdbg=self._rbytes(KDBG, 4).hex(),
                    stable=self._r(ERR) >> 16)

    def crp_table(self, challenges):
        """Factory: record (challenge, response, session key) for the server."""
        table = []
        for c in challenges:
            r = self.auth(c)
            self._w128(NONCE, c)
            self._cmd("SESSION")
            table.append(dict(challenge=bytes(c).hex(), response=r.hex(),
                              session_key=self._rbytes(TAG, 4).hex()))
        return table

    def trng_raw(self, nwords):
        """Raw (unconditioned) TRNG samples for SP 800-90B assessment (factory)."""
        out = b""
        for _ in range(nwords):
            self._cmd("TRNG_RAW")
            out += struct.pack("<I", self._r(TRNG_RAW))
        return out

    def trng_capture(self, nwords=0):
        """Contiguous raw TRNG capture into the on-chip buffer (factory, FPGA build).
        nwords = 0 -> whole buffer (32768 words = 1,048,576 samples).
        Returns (samples, info): samples = bytes with one sample (0/1) per byte,
        in time order - the input format of NIST SP 800-90B ea_non_iid / ea_restart."""
        depth = 1 << ((self._r(CAP_LEN) >> 16) & 0xFF)
        if depth == 1:
            raise RuntimeError("this bitstream has no capture buffer (CAP_AW = 0)")
        n = depth if nwords in (0, None) or nwords > depth else int(nwords)
        self._w(CAP_LEN, n & 0xFFFF if n < 65536 else 0)
        self._cmd("TRNG_CAP")
        st = self._r(CAP_LEN)
        out = bytearray()
        for i in range(n):
            self._w(CAP_IDX, i)
            w = self._r(CAP_DATA)
            out += bytes((w >> b) & 1 for b in range(32))     # bit 0 = earliest sample
        info = dict(words=n, samples=32 * n, health_fail=bool((st >> 24) & 1),
                    fail_kind={0: None, 1: "RCT", 2: "APT"}.get((st >> 25) & 3),
                    cycles=self._r(CYCLES))
        return bytes(out), info

    def trng_restart_matrix(self, restarts=1000, samples=1000):
        """SP 800-90B restart data: 'restarts' fresh starts of the source,
        'samples' samples each (ROs stopped, restarted, warm-up discarded).
        Returns a list of rows (bytes of 0/1)."""
        words = (samples + 31) // 32
        rows = []
        for _ in range(restarts):
            smp, _ = self.trng_capture(words)
            rows.append(smp[:samples])
        return rows

    def clear_tamper(self):
        self._cmd("CLR_TAMPER")

    # ------------------------------------------------------------ helper data
    @staticmethod
    def save_helper(path, info):
        with open(path, "w") as f:
            json.dump({"helper": info["helper"], "id": info["id"]}, f, indent=1)

    @staticmethod
    def load_helper(path):
        with open(path) as f:
            return json.load(f)["helper"]

    # ------------------------------------------------------------ field use
    def boot(self, helper):
        for i, w in enumerate(helper):
            self._w(HELPER + 4 * i, w)
        self._cmd("BOOT")
        n = (self._r(ERR) >> 8) & 0xFF   # BCH: bits corrected, Hamming: blocks corrected
        return dict(id=self._rbytes(ID, 4).hex(), corrected=n, corrected_blocks=n)

    def device_id(self):
        return self._rbytes(ID, 4)

    def auth(self, challenge):
        self._w128(NONCE, challenge)
        self._cmd("AUTH")
        return self._rbytes(TAG, 4)

    def session(self, challenge):
        self._w128(NONCE, challenge)
        self._cmd("SESSION")

    def _push(self, data, nbytes, typ, last):
        self._w128(DIN, data)
        t_end = time.monotonic() + self.timeout
        while self._r(STATUS) & (1 << ST_BITS["blk_pending"]):
            if time.monotonic() > t_end:
                raise TimeoutError("block not accepted")
        self._w(BLK, nbytes | (typ << 8) | (int(last) << 9))
        while self._r(STATUS) & (1 << ST_BITS["blk_pending"]):
            if time.monotonic() > t_end:
                raise TimeoutError("block not consumed")

    def _aead(self, op, nonce, ad, data, tag=None, ksel=0):
        self._w128(NONCE, nonce)
        if tag is not None:
            self._w128(TAGIN, tag)
        self._w(CMD, OP[op] | (ksel << 8))
        ad, data = bytes(ad), bytes(data)
        for i in range(0, len(ad), 16):
            self._push(ad[i:i + 16], len(ad[i:i + 16]), 0, i + 16 >= len(ad))
        out = b""
        i = 0
        while True:
            chunk = data[i:i + 16]
            self._push(chunk, len(chunk), 1, i + 16 >= len(data))
            out += self._rbytes(DOUT, 4)[:len(chunk)]
            i += 16
            if i >= len(data):
                break
        e = self._wait()
        if e:
            raise PufError(op, e)
        return out

    def encrypt(self, nonce, ad, pt, session_key=False):
        """Ascon-AEAD128 with the chip's data key (or session key). Returns ct || tag."""
        ct = self._aead("ENC", nonce, ad, pt, ksel=int(session_key))
        return ct + self._rbytes(TAG, 4)

    def decrypt(self, nonce, ad, ct_tag, session_key=False):
        """Returns plaintext, or None if the tag is wrong."""
        pt = self._aead("DEC", nonce, ad, ct_tag[:-16], tag=ct_tag[-16:], ksel=int(session_key))
        return pt if self.status()["tag_ok"] else None

    def hash(self, msg):
        self._w(CMD, OP["HASH"])
        msg = bytes(msg)
        i = 0
        while True:
            chunk = msg[i:i + 8]
            self._push(chunk, len(chunk), 1, i + 8 >= len(msg))
            i += 8
            if i >= len(msg):
                break
        e = self._wait()
        if e:
            raise PufError("HASH", e)
        return self._rbytes(RES, 8)

    def random(self):
        self._cmd("RAND")
        return self._rbytes(RES, 8)

    def zeroize(self):
        self._cmd("ZEROIZE")

    # ------------------------------------------------------------ debug lock
    def dbg_challenge(self):
        self._cmd("DBG_CHAL")
        return self._rbytes(DBGNONCE, 4)

    @staticmethod
    def dbg_token(kdbg_hex, nonce):
        """What the manufacturer's tester computes (needs the enrolled K_dbg)."""
        return ref.aead_encrypt(bytes.fromhex(kdbg_hex), bytes(nonce), b"D", b"")[-16:]

    def dbg_unlock(self, token):
        self._w128(TAGIN, token)
        self._cmd("DBG_UNLOCK")

    def dbg_lock(self):
        self._cmd("DBG_LOCK")

    # ------------------------------------------------------------ tamper sensor
    def sensor(self, enable=True, period=4096, shift=5, window=1024):
        # window 1024 = v4 hardware default (DEF_SWIN); 256 gave rare false alarms
        # on board 2 with the v3 rounding (see hardware/README.md)
        self._w(SENS_WIN, window)
        self._w(SENS_CFG, (period << 16) | (shift << 4) | int(enable))

    def sensor_info(self):
        return dict(base0=self._r(SENS_BASE0), base1=self._r(SENS_BASE1),
                    last=self._r(SENS_LAST), measurements=self._r(SENS_NMEAS),
                    alarms=self._r(TAMPER_CNT), tamper=self.status()["tamper"])


def write_char_csv(path, chip_id, cond, counts, append=True):
    """Store counts in the CSV format of scripts/puf_stats.py."""
    new = not (append and os.path.exists(path))
    with open(path, "a" if append else "w") as f:
        if new:
            f.write("chip,cond,pair,cntA,cntB\n")
        for k, (a, b) in enumerate(counts):
            f.write(f"{chip_id},{cond},{k},{a},{b}\n")
