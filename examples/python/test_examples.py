"""Tests for the examples, without Bluetooth: pytest test_examples.py"""
import asyncio
import csv
import json
import runpy
import subprocess
import sys
from pathlib import Path

import pytest

import gateway
import protocol_check
import robot as robots
from bluetooth_messaging import Identity, Message, Messenger, Published
from bluetooth_messaging.loopback import LoopbackTransport
from check_in import QUESTION, SAFE, CheckIn
from notice_board import NoticeBoard
from sensor_logger import Logger, measure

HERE = Path(__file__).parent


class Net:
    """A few messengers that are in range of a relay, but not of each other. Collects what each of them receives."""

    def __init__(self, tmp_path, *names):
        self.tmp, self.names = tmp_path, names

    async def join(self, name):
        t = LoopbackTransport()
        m = Messenger(name, identity=Identity.new(), transport=t, downloads=self.tmp)
        await m.start()
        self.all.append((m, t))
        m.got = []
        self.tasks.append(asyncio.create_task(self.collect(m)))
        return m, t

    async def collect(self, m):
        async for e in m.events():
            m.got.append(e)

    async def __aenter__(self):
        self.all, self.tasks = [], []
        _, self.relay = await self.join("Relay")
        out = []
        for n in self.names:
            m, t = await self.join(n)
            await asyncio.sleep(0)
            LoopbackTransport.connect(t, self.relay)
            out.append(m)
        for m in out:
            await until(lambda: len(m.peers) == len(self.names))
        return out

    async def __aexit__(self, *exc):
        for t in self.tasks:
            t.cancel()
        for m, _ in self.all:
            await m.stop()

    def work(self, coroutine):
        self.tasks.append(asyncio.create_task(coroutine))


async def until(condition, seconds=15):
    for _ in range(int(seconds / 0.01)):
        if condition():
            return
        await asyncio.sleep(0.01)
    raise AssertionError("did not happen in time")


def texts(m):
    return [e.text for e in m.got if isinstance(e, Message)]


def run(coroutine):
    asyncio.run(asyncio.wait_for(coroutine, 60))


def test_notice_board(tmp_path):
    async def go():
        net = Net(tmp_path, "Board", "Ada", "Ben")
        async with net as (board, ada, ben):
            b = NoticeBoard(board, tmp_path / "notices.json")
            net.work(b.run())
            await ada.send(board.id, "Water at the school\x1b[2J until 6")
            await until(lambda: texts(ada))
            assert texts(ada)[0].startswith("Saved. Latest notices") and "\x1b" not in texts(ada)[0]
            await ada.send(board.id, "and again")  # too soon
            await until(lambda: len(texts(ada)) == 2)
            assert "Not saved" in texts(ada)[1]
            await ben.send(board.id, "?")
            await until(lambda: texts(ben))
            assert f"Ada ({ada.id[:4]}): Water at the school [2J until 6" in texts(ben)[0]
            assert b.receive(ben.id, texts(ben)[0]) is None  # two boards do not answer each other
            for i in range(b.KEEP + 5):
                b.last.clear()
                b.receive(ben.id, f"notice {i}")
            assert len(b.notices) == b.KEEP and b.latest().count("\n") == b.SHOW
            again = NoticeBoard(board, tmp_path / "notices.json")  # after a restart
            assert again.notices == b.notices and again.notices[-1]["text"] == f"notice {b.KEEP + 4}"
    run(go())


def test_check_in(tmp_path):
    for text, safe in (("I am safe", 1), ("ok!", 1), ("We're safe 👍", 1), ("not safe", 0), ("safe but hurt", 0), ("help", 0), ("", 0)):
        assert bool(SAFE.fullmatch(text)) == bool(safe), text

    async def go():
        net = Net(tmp_path, "Leader", "Ada", "Ben", "Stranger")
        async with net as (leader, ada, ben, stranger):
            away = Identity.new().id
            c = CheckIn(leader, {ada.id: "Ada", ben.id: "Ben", away: "Cleo"}, tmp_path / "answers.json", pause=0.05)
            net.work(c.run())
            await until(lambda: texts(ada) and texts(ben))
            assert texts(ada) == [QUESTION] and not texts(stranger)
            await until(lambda: len(c.asked) == 2)
            assert c.waiting() == ["Ada", "Ben", "Cleo"]
            await ada.send(leader.id, "I am safe.")
            await stranger.send(leader.id, "I am safe")
            await ben.send(leader.id, "Need insulin, 2nd floor")
            await until(lambda: len(c.answers) == 2)
            lines = c.report().splitlines()
            assert "2 of 3 answered" in lines[1]
            assert lines[2].split()[:3] == ["PLEASE", "READ", "Ben"]  # what needs attention comes first
            assert "not reached  Cleo" in lines[3] and lines[4].split()[:2] == ["safe", "Ada"]
            assert CheckIn(leader, c.members, tmp_path / "answers.json").waiting() == ["Cleo"]
    run(go())


def test_robot(tmp_path, monkeypatch):
    monkeypatch.setattr(robots.Robot, "HOLD", 0.3)

    async def go():
        net = Net(tmp_path, "Robot 1", "Ada", "Stranger")
        async with net as (body, ada, stranger):
            with pytest.raises(ValueError):
                robots.Robot(body, {ada.id[:8]})
            r = robots.Robot(body, {ada.id}, every=0.1)
            ada.subscribe("robot/*/telemetry")
            net.work(r.run())
            await stranger.send(body.id, "forward")
            await asyncio.sleep(0.1)
            assert r.speed == 0 and r.x == 0
            await ada.send(body.id, "Forward")
            await until(lambda: texts(ada))
            assert json.loads(texts(ada)[0])["speed"] == 0.5
            await until(lambda: r.speed == 0)  # stops by itself
            assert 0.05 < r.x < 0.5
            await until(lambda: any(isinstance(e, Published) and json.loads(e.data)["x"] > 0 for e in ada.got))
            assert next(e.topic for e in ada.got if isinstance(e, Published)) == "robot/robot-1/telemetry"
            assert "I know" in r.command(ada.id, "dance") and not texts(stranger)
    run(go())


def test_sensor_logger(tmp_path):
    async def go():
        net = Net(tmp_path, "Logger", "Kitchen", "=Evil()")
        async with net as (logger, kitchen, evil):
            file, source = tmp_path / "t.csv", tmp_path / "temp"
            source.write_text("21500\n")
            log = Logger(logger, ["sensors/*/temperature"], file)
            net.work(log.run())
            net.work(measure(kitchen, "sensors/kitchen/temperature", 60, source, 0.001))
            kitchen.publish("sensors/kitchen/humidity", "40")
            evil.publish("sensors/x/temperature", "=1+1")
            evil.publish("sensors/x/temperature", "nan")
            evil.publish("sensors/x/temperature", "3")
            await until(lambda: log.rows == 2)
            rows = list(csv.DictReader(file.open()))
            by = {r["id"]: r for r in rows}
            assert by[kitchen.id]["value"] == "21.5" and by[kitchen.id]["topic"] == "sensors/kitchen/temperature"
            assert by[evil.id]["name"] == "'=Evil()"
            log.only = {kitchen.id}
            evil.publish("sensors/x/temperature", "4")
            await asyncio.sleep(0.2)
            assert log.rows == 2
    run(go())


class Broker:
    """Understands just enough MQTT to check what the gateway sends."""

    async def __aenter__(self):
        self.messages, self.connections = [], 0
        self.server = await asyncio.start_server(self.serve, "127.0.0.1", 0)
        self.port = self.server.sockets[0].getsockname()[1]
        return self

    async def __aexit__(self, *exc):
        self.server.close()

    async def serve(self, reader, writer):
        self.writer, self.connections = writer, self.connections + 1
        try:
            while True:
                kind = (await reader.readexactly(1))[0]
                size = shift = 0
                while True:
                    b = (await reader.readexactly(1))[0]
                    size, shift = size | (b & 127) << shift, shift + 7
                    if b < 128:
                        break
                body = await reader.readexactly(size)
                if kind == 0x10:
                    assert body[:8] == b"\0\4MQTT\4\2"
                    writer.write(b"\x20\2\0\0")
                elif kind == 0x30:
                    n = int.from_bytes(body[:2], "big")
                    self.messages.append((body[2:2 + n].decode(), json.loads(body[2 + n:])))
        except asyncio.IncompleteReadError:
            pass


def test_gateway(tmp_path):
    with pytest.raises(ValueError, match="own network"):
        gateway.Mqtt("8.8.8.8")

    async def go():
        net = Net(tmp_path, "Gateway", "Ada")
        async with Broker() as broker, net as (gate, ada):
            ada.subscribe("chat/public")
            log = tmp_path / "room.jsonl"
            g = gateway.Gateway(gate, [gateway.Log(log), gateway.Mqtt("127.0.0.1", broker.port)], "a log file")
            net.work(g.run())
            await until(lambda: any(isinstance(e, Published) and "passes this room on to a log file" in e.data.decode() for e in ada.got))
            ada.publish("chat/public", "Hello " + "x" * 200)  # a length that needs two bytes in MQTT
            ada.publish("other/topic", "not for the gateway")
            await ada.send(gate.id, "private")
            await until(lambda: broker.messages)
            broker.writer.close()  # the broker restarts
            await asyncio.sleep(0.1)
            ada.publish("chat/public", "second")
            await until(lambda: len(broker.messages) == 2)
            topic, first = broker.messages[0]
            assert topic == gateway.MQTT_TOPIC and first["name"] == "Ada" and first["text"].startswith("Hello x") and broker.connections == 2
            assert set(first) == {"time", "name", "text"}  # no IDs
            saved = log.read_text()
            assert [json.loads(x) for x in saved.splitlines()] == [m for _, m in broker.messages]
            assert "private" not in saved and "not for" not in saved and ada.id not in saved
    run(go())


def test_gateway_is_off_by_default(monkeypatch, capsys):
    monkeypatch.setattr(sys, "argv", ["gateway.py"])
    monkeypatch.setattr("common.run", lambda *a: pytest.fail("it started"))
    runpy.run_path(str(HERE / "gateway.py"), run_name="__main__")
    assert "Nothing is passed on now" in capsys.readouterr().out


@pytest.mark.parametrize("program", ["notice_board.py", f"check_in.py --member Ada={'0' * 32}", "robot.py", "gateway.py --log {tmp}/room",
                                     "sensor_logger.py log ** --csv {tmp}/x.csv", "sensor_logger.py publish a/b"])
def test_every_program_starts(program, tmp_path, monkeypatch, capsys):
    """The command lines from the README, with a transport that has no neighbours, stopped like with Ctrl-C."""
    words = program.format(tmp=tmp_path).split()
    monkeypatch.setattr(sys, "argv", [words[0], "--data", str(tmp_path / "data"), *words[1:]])
    monkeypatch.setattr("bluetooth_messaging.messenger.default_transport", LoopbackTransport)
    started = Messenger.start

    async def start_and_stop(self):
        await started(self)
        asyncio.get_running_loop().call_later(0.2, asyncio.current_task().cancel)

    monkeypatch.setattr(Messenger, "start", start_and_stop)
    with pytest.raises(asyncio.CancelledError):
        runpy.run_path(str(HERE / words[0]), run_name="__main__")
    assert "is in the mesh. ID: " in capsys.readouterr().out


def test_protocol_document():
    protocol_check.main()


def test_hello_prints_what_the_readme_shows():
    r = subprocess.run([sys.executable, str(HERE / "hello.py")], capture_output=True, text=True, timeout=30)
    assert "Ben got: Hello Ben, this came through Cleo's device.\nAda knows that it arrived.\n" in r.stdout, r.stderr
    assert "Cleo got" not in r.stdout
