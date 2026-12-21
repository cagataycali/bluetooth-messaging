"""What all examples share: the options, the identity file, and a clean way to stop."""
from __future__ import annotations

import argparse
import asyncio
import contextlib
import os
from collections.abc import Awaitable, Callable
from pathlib import Path

from bluetooth_messaging import Identity, Messenger


def clean(text: str, limit: int) -> str:
    """Text from strangers as one harmless line: no control characters, not endless."""
    return " ".join("".join(c if c.isprintable() else " " for c in text).split())[:limit]


def save(file: Path, text: str) -> None:
    """Replace a file so that a power cut leaves either the old or the new version, never half of one."""
    new = file.with_name(file.name + ".new")
    with open(new, "w", encoding="utf-8") as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    new.replace(file)


def options(doc: str, name: str) -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=doc, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--name", default=name, help=f"shown to other people (default: {name})")
    folder = Path.home() / ".local/share/bluetooth-messaging-examples" / name.lower().replace(" ", "-")
    p.add_argument("--data", type=Path, default=folder, help="folder for the private identity and saved data (default: %(default)s)")
    return p


def run(a: argparse.Namespace, work: Callable[[Messenger], Awaitable[None]]) -> None:
    """Join the mesh over Bluetooth and work until Ctrl-C. Every example has an identity of its own, because two
    programs with the same identity ignore each other."""

    async def go():
        a.data.mkdir(parents=True, exist_ok=True, mode=0o700)
        async with Messenger(a.name, identity=Identity.load(a.data / "identity"), downloads=a.data / "received") as mesh:
            print(f"{a.name} is in the mesh. ID: {mesh.id}", flush=True)
            await work(mesh)

    with contextlib.suppress(KeyboardInterrupt):
        asyncio.run(go())
