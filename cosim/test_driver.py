"""
cocotb test: runs the real PYNQ driver (pynq/puf_pynq.py) against the RTL.
The driver is ordinary blocking Python; cocotb's bridge/resume lets it call
AXI read/write coroutines, so this is the same code path as on the board.
"""
import os
import random
import sys
import tempfile

import cocotb
from cocotb.clock import Clock
from cocotb.task import bridge, resume
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "pynq"))
import ascon_ref as ref  # noqa: E402
import puf_pynq  # noqa: E402

GAP = 32   # idle clocks before each access (models software polling cost)


class SimMMIO:
    def __init__(self, dut):
        self.dut = dut
        self.read = resume(self._read)
        self.write = resume(self._write)
        self.factory = resume(self._factory)
        self.power_cycle = resume(self._power_cycle)

    async def _write(self, off, val):
        d = self.dut
        await ClockCycles(d.clk, GAP)
        await FallingEdge(d.clk)
        d.awaddr.value = off & 0x3FF; d.wdata.value = val; d.awvalid.value = 1; d.wvalid.value = 1
        while True:
            await RisingEdge(d.clk)
            if d.awready.value == 1:
                break
        await FallingEdge(d.clk)
        d.awvalid.value = 0; d.wvalid.value = 0; d.bready.value = 1
        while True:
            await RisingEdge(d.clk)
            if d.bvalid.value == 1:
                break
        await FallingEdge(d.clk)
        d.bready.value = 0

    async def _read(self, off):
        d = self.dut
        await ClockCycles(d.clk, GAP)
        await FallingEdge(d.clk)
        d.araddr.value = off & 0x3FF; d.arvalid.value = 1
        while True:
            await RisingEdge(d.clk)
            if d.arready.value == 1:
                break
        await FallingEdge(d.clk)
        d.arvalid.value = 0; d.rready.value = 1
        while True:
            await RisingEdge(d.clk)
            if d.rvalid.value == 1:
                v = int(d.rdata.value)
                break
        await FallingEdge(d.clk)
        d.rready.value = 0
        return v

    async def _factory(self, on):
        self.dut.factory_sw.value = int(on)
        await ClockCycles(self.dut.clk, 4)

    async def _power_cycle(self):
        self.dut.rst_n.value = 0
        await ClockCycles(self.dut.clk, 5)
        self.dut.rst_n.value = 1
        await ClockCycles(self.dut.clk, 5)


def driver_session(m, log):
    """Everything below is plain driver usage, exactly as in the notebook."""
    rng = random.Random(5)
    chip = puf_pynq.PufChip(mmio=m, timeout=1e9)
    log(f"ID ok, {chip.pairs} pairs, code id = {chip.nb:#x}, {chip.helper_words} helper words")
    try:
        chip.enroll()
        raise AssertionError("ENROLL must need the factory pin")
    except puf_pynq.PufError as e:
        assert e.code == 3
    log("ENROLL without factory pin refused")

    m.factory(1)
    thr = chip.calibrate_threshold(window=512)
    info = chip.enroll()
    log(f"factory: threshold {thr}, enrolled, ID {info['id'][:16]}..., stable pairs {info['stable']}")
    c1 = bytes(rng.randrange(256) for _ in range(16))
    table = chip.crp_table([c1])
    smp, ci = chip.trng_capture(4)
    assert len(smp) == 128 and set(smp) <= {0, 1} and 30 < sum(smp) < 98 and not ci["health_fail"]
    rows = chip.trng_restart_matrix(3, 100)
    assert len(rows) == 3 and all(len(r) == 100 for r in rows) and rows[0] != rows[1]
    log(f"TRNG capture: {len(smp)} contiguous raw samples ({sum(smp)} ones), restart matrix 3 x 100")
    path = os.path.join(tempfile.mkdtemp(), "helper.json")
    puf_pynq.PufChip.save_helper(path, info)
    m.factory(0)

    m.power_cycle()
    assert not chip.status()["key_valid"]
    b = chip.boot(puf_pynq.PufChip.load_helper(path))
    assert b["id"] == info["id"], "ID after boot"
    log(f"boot from saved helper file: same ID, {b['corrected']} bits corrected")

    assert chip.auth(c1).hex() == table[0]["response"], "AUTH vs factory CRP table"
    log("AUTH response matches the server's CRP table")

    chip.session(c1)
    nonce, ad, pt = bytes(16), b"hdr", b"ECG frame 0001 payload"
    ct = chip.encrypt(nonce, ad, pt, session_key=True)
    server_pt = ref.aead_decrypt(bytes.fromhex(table[0]["session_key"]), nonce, ad, ct)
    assert server_pt == pt, "server decrypts with its session key"
    log("ENC with session key -> server (Python Ascon) decrypts it")

    ct2 = chip.encrypt(nonce, ad, pt)
    assert chip.decrypt(nonce, ad, ct2) == pt
    bad = bytearray(ct2); bad[3] ^= 1
    assert chip.decrypt(nonce, ad, bytes(bad)) is None
    log("data-key ENC/DEC round trip, tampered ciphertext rejected")

    msg = bytes(range(29))
    assert chip.hash(msg) == ref.hash256(msg)
    r1, r2 = chip.random(), chip.random()
    assert r1 != r2
    log("HASH equals Python Ascon-Hash256; RAND values differ")

    nonce = chip.dbg_challenge()
    chip.dbg_unlock(puf_pynq.PufChip.dbg_token(info["kdbg"], nonce))
    st = chip.status()
    assert st["dbg_unlocked"] and not st["key_valid"]
    chip.dbg_lock()
    log("debug unlock with the manufacturer's token (keys wiped), relocked")

    si = chip.sensor_info()
    log(f"sensor: {si['measurements']} measurements, alarms {si['alarms']}")
    return True


@cocotb.test()
async def test_driver(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    for s in ("awvalid", "wvalid", "bready", "arvalid", "rready", "factory_sw"):
        getattr(dut, s).value = 0
    dut.awaddr.value = 0; dut.wdata.value = 0; dut.araddr.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 5)
    m = SimMMIO(dut)
    ok = await bridge(driver_session)(m, lambda s: dut._log.info("DRIVER: " + s))
    assert ok
