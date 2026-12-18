# Register map, commands and error codes

32-bit registers, byte addresses. Multi-word values (keys, nonces, data,
digests) are little-endian: byte 0 is bits [7:0] of the first word. The
same map is reached over AXI4-Lite (PYNQ) or SPI (`0x02 addr16 data32…` to
write, `0x03 addr16` then read 4 bytes per word, auto-increment).

| Addr | Name | Access | Content |
|---|---|---|---|
| 0x000 | CMD | W | [7:0] opcode (write starts it), [8] key select for ENC/DEC (0 = data key, 1 = session key). R: last command |
| 0x004 | STATUS | R | [1] busy [2] done [3] key valid [4] session key valid [5] tag OK [6] block ready [7] tamper [8] debug unlocked [9] factory pin [10] error [11] sensor on [12] TRNG failed [13] debug nonce valid [14] block pending [15] debug key visible [16] bus error [17] command rejected |
| 0x008 | ERR | R | [7:0] error code of the last command, [15:8] bits corrected by the ECC (BOOT; Hamming build: corrected blocks), [31:16] stable pairs found |
| 0x00C | BLK | W | push DIN as one block: [4:0] bytes (0–16; hash 0–8), [8] type (0 AD, 1 message), [9] last |
| 0x010–0x01C | DIN0–3 | R/W | input block |
| 0x020–0x02C | NONCE0–3 | R/W | nonce (ENC/DEC) or challenge (AUTH/SESSION) |
| 0x030–0x03C | TAGIN0–3 | R/W | expected tag (DEC) or debug token (DBG_UNLOCK) |
| 0x040–0x04C | DOUT0–3 | R | output block (ciphertext / plaintext) |
| 0x050 | OUT_BYTES | R | valid bytes in DOUT |
| 0x054 | PUF_CFG | R/W | [15:0] measurement window (clock cycles), [31:16] stability threshold (counts) used by ENROLL |
| 0x058 | SENS_CFG | R/W | [0] sensor enable, [7:4] shift (alarm if change > baseline >> shift; 5 = 3.1 %), [31:16] period (cycles) |
| 0x05C | SENS_WIN | R/W | sensor window (cycles) |
| 0x060–0x06C | TAG0–3 | R | ENC tag / AUTH response / SESSION key (factory only); 0 after DEC |
| 0x070–0x08C | RES0–7 | R | HASH digest or RAND output (256 bits) |
| 0x090–0x09C | ID0–3 | R | public device ID |
| 0x0A0–0x0AC | DBGNONCE0–3 | R | debug challenge |
| 0x0B0–0x0BC | KDBG0–3 | R | debug key, **only** in factory mode right after ENROLL (gone after the next command) |
| 0x0C0 | CHAR_IDX | R/W | [10:0] RO A, [26:16] RO B, [31] single RO |
| 0x0C4 / 0x0C8 | CHAR_A / CHAR_B | R | raw counts from CHAR (factory mode only, else 0) |
| 0x0CC | TRNG_RAW | R | 32 raw TRNG samples (factory mode only) |
| 0x0D0–0x0D8 | SENS_BASE0/1, SENS_LAST | R | sensor internals (debug unlocked or factory only) |
| 0x0DC | SENS_NMEAS | R | number of sensor measurements |
| 0x0E0 | CYCLES | R | clock cycles of the last command |
| 0x0E4 | TAMPER_CNT | R | number of tamper alarms since reset |
| 0x0E8 | DBG_STATE | R | controller state (debug unlocked or factory only) |
| 0x0EC | CAP_LEN | R/W | W: [15:0] words for TRNG_CAP (0 = whole buffer). R: [15:0] length, [23:16] log2 buffer size (15 on PYNQ-Z2, 0 = no buffer / ASIC), [24] health test failed during the capture, [26:25] kind (1 RCT, 2 APT) |
| 0x0F0 | CAP_IDX | R/W | word index for CAP_DATA |
| 0x0F4 | CAP_DATA | R | captured word CAP_IDX: 32 raw samples, bit 0 = earliest (factory mode only, else 0) |
| 0x0F8 | PARAMS | R | [15:0] PUF pairs, [23:16] code id (0xB1 = BCH(255,131); else NB Hamming(15,11) blocks), [31:24] Ascon unroll |
| 0x0FC | ID_REG | R | 0x5EC00001 |
| 0x100–0x1FC | HELPER[0..] | R/W | helper data (29 words for 512 pairs, BCH): [0] header {window[31:16], code id 0xB1 [15:8], version 0x01 [7:0]}, mask (16 words), code offset W (8 words, 255 bits), stored ID (4 words). Written while idle. A header with another code id is refused (HELPER). Hamming build (ECC = 0): 28 words, code id = NB, offset 7 words. |

Key registers (K_auth, K_data, K_dbg, K_sess), the PUF secret and the raw
responses have **no** bus address. The BCH encoder/decoder registers that
hold the secret during ENROLL/BOOT are held in reset (cleared) when the
command ends, on ZEROIZE and on a failed BOOT.

## Error correction

ECC = 1 (default): one BCH(255,131) codeword, t = 18. The 131-bit secret s
comes from the TRNG; W = r XOR Enc(s) over the first 255 stable pairs.
BOOT decodes r' XOR W and corrects up to 18 flipped bits (about 7 % of the
255); more than 18 gives ID_MISMATCH and no key. Decode takes at most
about 1,560 clock cycles. ECC = 0 keeps the older Hamming(15,11) x NB
build.

## Commands

| Op | Name | Needs | Result |
|---|---|---|---|
| 0x01 | ENROLL | factory pin | measure PUF, TRNG secret, build helper data, derive ID and keys |
| 0x02 | BOOT | helper data written | rebuild the key; fails cleanly (ID_MISMATCH) if the PUF does not match |
| 0x03 | AUTH | key | TAG = Ascon-AEAD128 tag(K_auth, nonce = challenge, AD = 'A', PT = empty) |
| 0x04 | SESSION | key | K_sess = same with AD = 'S'; exported to TAG only in factory mode (server table) |
| 0x05 / 0x06 | ENC / DEC | key (or session key) | Ascon-AEAD128 stream via DIN/BLK/DOUT |
| 0x07 | HASH | – | Ascon-Hash256 stream → RES |
| 0x08 | RAND | – | 1024 raw TRNG samples conditioned by Ascon-Hash256 → RES |
| 0x09 | DBG_CHAL | – | fresh debug nonce |
| 0x0A | DBG_UNLOCK | key + nonce | token = tag(K_dbg, nonce, 'D'); correct → keys wiped, debug open (scan enable) |
| 0x0B | DBG_LOCK | – | close debug |
| 0x0C | ZEROIZE | – | wipe all keys |
| 0x0D | CHAR | factory pin | raw counts of one RO pair |
| 0x0E | TRNG_RAW | factory pin | 32 raw TRNG samples |
| 0x0F | CLR_TAMPER | factory pin | clear the tamper latch |
| 0x10 | ABORT | – | abort an open ENC/DEC/HASH stream |
| 0x11 | TRNG_CAP | factory pin, FPGA build | restart the TRNG ROs (warm-up discarded) and store CAP_LEN x 32 consecutive raw samples in the on-chip buffer (32768 words = 1,048,576 samples, 32 BRAM36) for NIST SP 800-90B; health failures are recorded in CAP_LEN, not acted on. BAD_CMD on the ASIC build (no buffer). |

## Error codes

0 OK · 1 BUSY · 2 BAD_CMD · 3 NOT_FACTORY · 4 NO_KEY · 5 TAMPER ·
6 DBG_ACTIVE · 7 FEW_STABLE · 8 HELPER · 9 ID_MISMATCH · 10 TRNG ·
11 BAD_TOKEN · 12 NO_NONCE · 13 CORE · 14 ABORTED
