"""Publish measurements and collect them in a table, with key expressions.

    python sensor_logger.py log 'sensors/*/temperature' --csv temperature.csv
    python sensor_logger.py publish sensors/kitchen/temperature --file /sys/class/thermal/thermal_zone0/temp --scale 0.001

In a pattern * stands for one level and ** for any number of levels. The file above is the processor temperature of many
Linux boards. Without --file the values are invented, for trying it out.
"""
from __future__ import annotations

import asyncio
import csv
import math
import time
from pathlib import Path

from bluetooth_messaging import Messenger, Published
from common import clean, options, run

COLUMNS = ["time", "id", "name", "topic", "value"]


def cell(text: str) -> str:
    """Names and topics come from strangers. A spreadsheet would run a cell that starts like a formula."""
    text = clean(text, 100)
    return "'" + text if text[:1] in ("=", "+", "-", "@") else text


class Logger:
    def __init__(self, mesh: Messenger, patterns: list[str], file: Path, only: set[str] = frozenset(), limit: int = 1_000_000):
        self.mesh, self.file, self.only, self.rows, self.limit = mesh, file, only, 0, limit
        for p in patterns:
            mesh.subscribe(p)

    def write(self, e: Published) -> None:
        # Anybody can publish on any topic under any name. The ID is what tells one sensor from another.
        if (self.only and e.sender not in self.only) or self.rows >= self.limit:
            return
        try:
            value = float(e.data)
        except ValueError:
            return  # not a measurement
        if not math.isfinite(value):
            return
        new = not self.file.exists()
        with open(self.file, "a", newline="", encoding="utf-8") as f:
            w = csv.writer(f)
            if new:
                w.writerow(COLUMNS)
            row = [time.strftime("%Y-%m-%d %H:%M:%S"), e.sender, cell(e.sender_name), cell(e.topic), value]
            w.writerow(row)
        self.rows += 1
        print(*row[2:], flush=True)

    async def run(self) -> None:
        async for e in self.mesh.events():
            if isinstance(e, Published):
                self.write(e)


async def measure(mesh: Messenger, topic: str, every: float, file: Path | None = None, scale: float = 1) -> None:
    while True:
        value = float(file.read_text()) * scale if file else 20 + 2 * math.sin(time.time() / 60)
        mesh.publish(topic, f"{value:.2f}")
        await asyncio.sleep(every)


if __name__ == "__main__":
    p = options(__doc__, "Sensor")
    sub = p.add_subparsers(required=True, dest="what")
    s = sub.add_parser("log", help="write measurements into a CSV file")
    s.add_argument("pattern", nargs="+")
    s.add_argument("--csv", type=Path, default=Path("measurements.csv"))
    s.add_argument("--only", action="append", default=[], metavar="ID", type=str.lower, help="only from this sensor; repeat it")
    s = sub.add_parser("publish", help="publish a measurement again and again")
    s.add_argument("topic")
    s.add_argument("--every", type=float, default=30, help="seconds (default: 30)")
    s.add_argument("--file", type=Path, help="file that contains the value as a number")
    s.add_argument("--scale", type=float, default=1, help="multiply the value by this")
    a = p.parse_args()
    a.data = a.data / a.what  # so that both can run on one computer
    if a.what == "log":
        run(a, lambda mesh: Logger(mesh, a.pattern, a.csv, set(a.only)).run())
    else:
        run(a, lambda mesh: measure(mesh, a.topic, a.every, a.file, a.scale))
