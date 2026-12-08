#!/usr/bin/env python3
"""
nosensor.py - run puf_campaign.py with the tamper sensor switched off.

Use it only for PUF data collection (puf, boot), while we find out why the
sensor alarms on board 2. The sensor only uses the measurement engine between
pairs, so switching it off does not change the PUF counts.

  python3 nosensor.py --board 2 --out uniq puf --cond ref --reps 100
  python3 nosensor.py --board 2 --out uniq boot --n 200

Put this file in the same folder as puf_campaign.py and puf_pynq.py.
"""
import sys

import puf_pynq

_orig_init = puf_pynq.PufChip.__init__


def _init_without_sensor(self, *args, **kwargs):
    _orig_init(self, *args, **kwargs)
    self.sensor(enable=False)          # sensor off right after the bitstream is loaded


puf_pynq.PufChip.__init__ = _init_without_sensor

import puf_campaign                    # noqa: E402  (must come after the patch)

sys.argv = ["puf_campaign.py"] + sys.argv[1:]
puf_campaign.main()
