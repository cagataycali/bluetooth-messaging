"""A check-in list for a group: asks everyone "are you safe?" and shows who has not answered.

The group is a list of names and IDs. Only these people are asked, and only their IDs count, not the names they use.
Everybody is asked as soon as they can be reached. "Not reached" can simply mean that nobody is in between.

    python check_in.py --member Ada=<32 digits> --member Ben=<32 digits>
"""
from __future__ import annotations

import asyncio
import json
import re
import time
from pathlib import Path

from bluetooth_messaging import CoreError, Message, Messenger, TransferFailed
from common import clean, options, run, save

QUESTION = 'Check-in: are you safe? "I am safe" is enough as an answer. If you need something, write what and where.'
# The whole answer has to say it. "Safe, but my arm is broken" must be read by a person.
SAFE = re.compile(r"((i am|i'm|i’m|im|we are|we're|we’re|all) )?(safe|ok|okay|fine|good|yes)[ .!👍]*", re.I)


class CheckIn:
    def __init__(self, mesh: Messenger, members: dict[str, str], file: Path, pause: float = 5):
        self.mesh, self.members, self.file, self.pause = mesh, members, file, pause  # members: ID -> name
        self.asked: dict[str, str] = {}
        saved = json.loads(file.read_text(encoding="utf-8")) if file.exists() else {}
        self.answers: dict[str, dict] = {i: x for i, x in saved.items() if i in members}

    async def ask(self, member: str) -> None:
        while member not in self.answers:
            if member in self.mesh.peers:
                try:
                    await self.mesh.send(member, QUESTION, timeout=60)
                    self.asked[member] = time.strftime("%H:%M")
                    print(self.report(), flush=True)
                    return
                except (TransferFailed, CoreError):
                    pass  # out of reach again, or too much going on
            await asyncio.sleep(self.pause)

    def receive(self, sender: str, text: str) -> None:
        if sender in self.members:
            text = clean(text, 300)
            self.answers[sender] = {"when": time.strftime("%H:%M"), "text": text, "safe": bool(SAFE.fullmatch(text))}
            save(self.file, json.dumps(self.answers, ensure_ascii=False, indent=1))
            print(self.report(), flush=True)

    def waiting(self) -> list[str]:
        return [name for i, name in self.members.items() if i not in self.answers]

    def report(self) -> str:
        lines = []
        for i, name in self.members.items():
            if x := self.answers.get(i):
                order, state = (2, "safe") if x["safe"] else (0, "PLEASE READ")
                detail = f"{x['when']}  {x['text']}"
            elif i in self.asked:
                order, state, detail = 1, "no answer", f"the question arrived at {self.asked[i]}"
            else:
                order, state, detail = 1, "not reached", ""
            lines.append((order, f"  {state:12} {name:16} {detail}".rstrip()))
        head = f"\n{time.strftime('%H:%M')}  {len(self.answers)} of {len(self.members)} answered"
        return "\n".join([head, *(line for _, line in sorted(lines, key=lambda x: x[0]))])

    async def run(self) -> None:
        print(self.report(), flush=True)
        tasks = [asyncio.create_task(self.ask(i)) for i in self.members]
        try:
            async for e in self.mesh.events():
                if isinstance(e, Message) and e.text is not None:
                    self.receive(e.sender, e.text)
        finally:
            for t in tasks:
                t.cancel()


def member(text: str) -> tuple[str, str]:
    name, _, i = text.rpartition("=")
    if not name or not re.fullmatch("[0-9a-f]{32}", i := i.strip().lower()):
        raise ValueError
    return i, clean(name, 32)


if __name__ == "__main__":
    p = options(__doc__, "Check-in")
    p.add_argument("--member", type=member, action="append", required=True, metavar="NAME=ID", help="one person of the group; repeat it")
    p.add_argument("--new", action="store_true", help="forget earlier answers and ask everybody again")
    a = p.parse_args()
    if a.new:
        (a.data / "answers.json").unlink(missing_ok=True)
    run(a, lambda mesh: CheckIn(mesh, dict(a.member), a.data / "answers.json").run())
