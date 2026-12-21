"""Frames on their way from the event loop to the Bluetooth stack."""
from __future__ import annotations

import time
from collections import deque
from collections.abc import Callable


class Outbox:
    """fill() runs on the event loop, everything else on the thread that the Bluetooth stack works on.

    When the stack is full it refuses a frame and calls ready() later. That call can get lost: macOS 26
    was seen to answer 697 writes with 696 calls, and then the link stood still until somebody wrote
    again. So after a second of silence push() hands over one frame anyway. Nothing is promised to
    these frames, and the core repeats what does not arrive.
    """

    ROOM = 6  # frames; more would make urgent ones wait longer

    def __init__(self, send: Callable[[bytes, bool], bool], clock: Callable[[], float] = time.monotonic):
        """send(frame, force) returns False if the stack did not take the frame."""
        self.send, self.clock = send, clock
        self.waiting: deque[bytes] = deque()
        self.sent = self.counted = self.forced = self.readies = 0
        self.blocked: float | None = None  # since when the stack refuses
        self.pushed = 0.0

    def fill(self, next_frame: Callable[[], bytes | None]) -> bool:
        """Take frames while there is room. True if something waits to be sent."""
        while len(self.waiting) < self.ROOM and (f := next_frame()) is not None:
            self.waiting.append(f)
        return bool(self.waiting)

    def pump(self) -> bool:
        """Send until the stack is full. True if there is room for more now."""
        before = self.sent
        while self.waiting:
            if not self.send(self.waiting[0], False):
                if self.blocked is None:
                    self.blocked = self.pushed = self.clock()
                break
            self.waiting.popleft()
            self.sent += 1
            self.blocked = None
        return self.sent != before

    def ready(self) -> bool:
        """The stack says that it can take more."""
        self.readies += 1
        self.blocked = None
        return self.pump()

    def push(self) -> bool:
        """Try again, and write one frame in any case. True if there is room for more now."""
        self.pushed = self.clock()
        if self.pump() or not self.waiting:
            return True
        if self.send(self.waiting[0], True):
            self.waiting.popleft()
            self.sent += 1
            self.forced += 1
            return True
        return False

    def stuck(self) -> float:
        """For how many seconds has the stack refused the frames that wait here?"""
        since = self.blocked
        return self.clock() - since if self.waiting and since is not None else 0.0

    def wants_push(self) -> bool:
        return self.stuck() >= 1 and self.clock() - self.pushed >= 1
