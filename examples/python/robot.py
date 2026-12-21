"""A robot that publishes telemetry and only takes commands from people you have verified.

Commands are private messages: forward, back, left, right, stop, status. Everyone in the mesh can read the telemetry on
robot/<name>/telemetry. The robot here is simulated; put your motors into move().

    python robot.py --allow <32 digits of your ID> --allow <another ID>
"""
from __future__ import annotations

import asyncio
import json
import math
import re
import time

from bluetooth_messaging import CoreError, Message, Messenger, TransferFailed
from common import options, run

MOVES = {"forward": (0.5, 0), "back": (-0.5, 0), "left": (0, 45), "right": (0, -45), "stop": (0, 0)}  # m/s, degrees/s


class Robot:
    # A connection can break at any moment, and a message can arrive late. So every command only counts for a short time:
    # without a new one the robot stops by itself.
    HOLD = 2.0

    def __init__(self, mesh: Messenger, allowed: set[str], every: float = 5):
        bad = [i for i in allowed if not re.fullmatch("[0-9a-f]{32}", i)]
        if bad:  # the first digits of an ID can be imitated, all 32 cannot
            raise ValueError("an ID has 32 digits")
        self.mesh, self.allowed, self.every = mesh, allowed, every
        self.topic = f"robot/{re.sub('[^a-z0-9]+', '-', mesh.name.lower())}/telemetry"
        self.x = self.y = self.heading = self.speed = self.turn = 0.0
        self.until = 0.0
        self.tasks: set[asyncio.Task] = set()

    def move(self, speed: float, turn: float) -> None:
        self.speed, self.turn = speed, turn

    def step(self, seconds: float) -> None:
        if (self.speed or self.turn) and time.monotonic() >= self.until:
            self.move(0, 0)
        self.heading = (self.heading + self.turn * seconds) % 360
        self.x += self.speed * seconds * math.cos(math.radians(self.heading))
        self.y += self.speed * seconds * math.sin(math.radians(self.heading))

    def status(self) -> str:
        return json.dumps({"x": round(self.x, 2), "y": round(self.y, 2), "heading": round(self.heading), "speed": self.speed})

    def command(self, sender: str, text: str) -> str | None:
        if sender not in self.allowed:
            print(f"ignored a command from {sender}", flush=True)
            return None  # no answer: strangers should not be able to keep the robot busy
        word = text.strip().lower()
        if word in MOVES:
            self.until = time.monotonic() + self.HOLD
            self.move(*MOVES[word])
        elif word != "status":
            return "I know: " + ", ".join(MOVES) + ", status"
        return self.status()

    async def answer(self, to: str, text: str) -> None:
        try:
            await self.mesh.send(to, text, timeout=10)
        except (TransferFailed, CoreError):
            pass  # the controller is gone; HOLD stops the robot

    async def drive(self) -> None:
        next_report, last = 0.0, time.monotonic()
        while True:
            now = time.monotonic()
            self.step(now - last)
            last = now
            if now >= next_report:
                next_report = now + self.every
                try:
                    self.mesh.publish(self.topic, self.status())
                except CoreError as e:
                    print(f"telemetry: {e}", flush=True)  # never stop this loop: it also stops the motors
            await asyncio.sleep(0.05)

    async def run(self) -> None:
        driving = asyncio.create_task(self.drive())
        try:
            async for e in self.mesh.events():
                # Only private messages: a recorded publication can be played back to a device that has not seen it.
                if isinstance(e, Message) and e.text is not None and (reply := self.command(e.sender, e.text)):
                    t = asyncio.create_task(self.answer(e.sender, reply))
                    self.tasks.add(t)
                    t.add_done_callback(self.tasks.discard)
        finally:
            self.move(0, 0)
            driving.cancel()


if __name__ == "__main__":
    p = options(__doc__, "Robot")
    p.add_argument("--allow", action="append", default=[], metavar="ID", type=str.lower, help="who may give commands; repeat it. Without it nobody may.")
    p.add_argument("--every", type=float, default=5, help="seconds between two telemetry messages (default: 5)")
    a = p.parse_args()
    try:
        run(a, lambda mesh: Robot(mesh, set(a.allow), a.every).run())
    except ValueError as e:
        p.error(str(e))
