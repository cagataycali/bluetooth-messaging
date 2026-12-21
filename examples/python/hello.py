"""The first thing to run: a message travels through somebody else's device. No Bluetooth needed.

Three devices live in this program. Ada and Ben are not connected to each other, only to Cleo.

    python hello.py
"""
import asyncio

from bluetooth_messaging import Identity, Message, Messenger
from bluetooth_messaging.loopback import LoopbackTransport


async def show_messages(mesh):
    async for event in mesh.events():
        if isinstance(event, Message):
            print(f"{mesh.name} got: {event.text}")


async def main():
    a, c, b = LoopbackTransport(), LoopbackTransport(), LoopbackTransport()
    async with (Messenger("Ada", identity=Identity.new(), transport=a) as ada,
                Messenger("Cleo", identity=Identity.new(), transport=c) as cleo,
                Messenger("Ben", identity=Identity.new(), transport=b) as ben):
        for mesh in (cleo, ben):
            asyncio.create_task(show_messages(mesh))
        await asyncio.sleep(0)  # let them start listening

        LoopbackTransport.connect(a, c)  # Ada and Cleo come into range of each other
        LoopbackTransport.connect(c, b)  # and so do Cleo and Ben

        await ada.send(ben.id, "Hello Ben, this came through Cleo's device.")
        print("Ada knows that it arrived.")
        print(f"Cleo's device passed on {cleo.stats()['forwarded']} packets and could not read the message.")


asyncio.run(main())
