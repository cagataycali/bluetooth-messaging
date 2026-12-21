"""Connects messengers inside one process, for tests and demos without Bluetooth."""
from __future__ import annotations

import asyncio


class LoopbackTransport:
    def __init__(self, mtu: int = 185):
        self.mtu, self.host, self.far = mtu, None, {}

    async def start(self, host):
        self.host = host

    async def stop(self):
        for link in list(self.far):
            self.close(link)
        self.host = None

    @staticmethod
    def connect(a: LoopbackTransport, b: LoopbackTransport) -> None:
        if a.host is None or b.host is None:
            return
        la = a.host.link_up(initiator=True, mtu=a.mtu)
        if la is None:
            return
        lb = b.host.link_up(initiator=False, mtu=b.mtu)
        if lb is None:
            a.host.link_down(la)
            return
        a.far[la], b.far[lb] = (b, lb), (a, la)

    def flush(self, link):
        if end := self.far.get(link):
            while f := self.host.next_frame(link):
                asyncio.get_running_loop().call_soon(self._deliver, link, end, f)

    def _deliver(self, link, end, frame):
        if self.far.get(link) is end:  # the slot may have been reused before the next turn
            other, far = end
            other.host.received(far, frame)

    def close(self, link):
        if end := self.far.pop(link, None):
            other, far = end
            other.far.pop(far)
            self.host.link_down(link)
            other.host.link_down(far)

    def identified(self, link, peer_id): ...
