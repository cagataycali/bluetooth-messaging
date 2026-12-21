"""A notice board for the neighbourhood, for example during a power cut.

People write to it from their phones. It keeps what they write on disk and answers with the latest notices.
A single "?" shows the notices without adding one. It also passes packets on, so it extends the mesh.

    python notice_board.py --name "Notice board"
"""
from __future__ import annotations

import asyncio
import json
import time
from pathlib import Path

from bluetooth_messaging import CoreError, Message, Messenger, TransferFailed
from common import clean, options, run, save

TITLE = "Latest notices"


class NoticeBoard:
    SHOW, KEEP, LENGTH, PAUSE = 8, 200, 300, 10  # notices per answer, on disk, characters each, seconds between two of one person

    def __init__(self, mesh: Messenger, file: Path):
        self.mesh, self.file = mesh, file
        self.notices: list[dict] = json.loads(file.read_text(encoding="utf-8")) if file.exists() else []
        self.last: dict[str, float] = {}  # who wrote a notice when, for PAUSE
        self.next: dict[str, str] = {}
        self.sending: dict[str, asyncio.Task] = {}

    def latest(self) -> str:
        lines = [f"{n['when']} {n['name']}: {n['text']}" for n in self.notices[-self.SHOW:]]
        return f"{TITLE}:\n" + ("\n".join(reversed(lines)) or "nothing yet")

    def receive(self, sender: str, text: str) -> str | None:
        """Returns the answer, or None for no answer."""
        text = clean(text, self.LENGTH)
        if TITLE in text:
            return None  # another notice board answered us: do not talk to each other forever
        if text in ("", "?"):
            return self.latest()
        now = time.monotonic()
        self.last = {i: t for i, t in self.last.items() if now - t < self.PAUSE}
        if sender in self.last:
            return f"Not saved: please wait {self.PAUSE} seconds between two notices."
        self.last[sender] = now
        # Names are free to choose, so show the start of the ID too.
        peer = self.mesh.peers.get(sender)
        name = f"{clean(peer.name, 32) if peer else 'Unknown'} ({sender[:4]})"
        self.notices = [*self.notices, {"when": time.strftime("%a %H:%M"), "name": name, "id": sender, "text": text}][-self.KEEP:]
        save(self.file, json.dumps(self.notices, ensure_ascii=False, indent=1))
        print(f"{name}: {text}", flush=True)
        return "Saved. " + self.latest()

    def answer(self, to: str, text: str) -> None:
        """One answer at a time for each person. If more are waiting, only the newest counts: it contains everything."""
        self.next[to] = text
        if to not in self.sending:
            self.sending[to] = asyncio.create_task(self.deliver(to))

    async def deliver(self, to: str) -> None:
        try:
            while text := self.next.pop(to, None):
                await self.mesh.send(to, text)
        except (TransferFailed, CoreError) as e:
            print(f"answer to {to[:8]} failed: {e}", flush=True)
        finally:
            self.sending.pop(to)

    async def run(self) -> None:
        async for e in self.mesh.events():
            if isinstance(e, Message) and e.text is not None and (reply := self.receive(e.sender, e.text)):
                self.answer(e.sender, reply)


if __name__ == "__main__":
    a = options(__doc__, "Notice board").parse_args()
    run(a, lambda mesh: NoticeBoard(mesh, a.data / "notices.json").run())
