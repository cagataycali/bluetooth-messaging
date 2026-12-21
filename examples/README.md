# Examples

Small Python programs to run, change and build on, for a Mac or a Linux computer with Bluetooth, such as a Jetson or a
Raspberry Pi.

| Program | What it does |
|---|---|
| [hello.py](python/hello.py) | shows a message travelling through somebody else's device; needs no Bluetooth |
| [notice_board.py](python/notice_board.py) | a notice board for the neighbourhood, for example during a power cut |
| [check_in.py](python/check_in.py) | asks a group "are you safe?" and shows who has not answered |
| [robot.py](python/robot.py) | a robot that publishes telemetry and takes commands only from people you have verified |
| [sensor_logger.py](python/sensor_logger.py) | publishes measurements and collects them in a table |
| [gateway.py](python/gateway.py) | passes the public room on to a log file or a local MQTT broker; off by default |
| [protocol_check.py](python/protocol_check.py) | a second implementation of the protocol, checked against the library |

**What was tested.** Every program, with several devices inside one process. None on real radios yet.

## Getting ready

In the folder of this repository:

```sh
python3 -m venv venv
venv/bin/pip install ./python
venv/bin/python examples/python/hello.py
```

The other programs use Bluetooth. On a Mac the system asks once whether your terminal may use it. Each program keeps its
identity and its data in a folder of its own, `~/.local/share/bluetooth-messaging-examples/<name>`, and prints its ID
when it starts. `--data` chooses another folder, `--help` shows all options, and Ctrl-C stops it.

Every program also passes packets on for others while it runs.

To run the tests:

```sh
venv/bin/pip install pytest cryptography
venv/bin/python -m pytest examples/python
```

## Notice board

```sh
venv/bin/python examples/python/notice_board.py \
  --name "Notice board"
```

Write to it as to a person. It saves the text and answers with the eight latest notices. A single `?` only shows them.
It keeps the last 200 notices, and a power cut does not damage the file. One person can add a notice every 10 seconds.

There is no moderation. The time in the notices is the clock of the board, which can be wrong on a small computer that
was started without internet.

## Check-in

```sh
venv/bin/python examples/python/check_in.py \
  --member Ada=0123456789abcdef0123456789abcdef \
  --member Ben=fedcba9876543210fedcba9876543210
```

```text
14:32  2 of 4 answered
  PLEASE READ  Ben              14:31  Need insulin, 2nd floor
  no answer    Cleo             the question arrived at 14:20
  not reached  Deniz
  safe         Ada              14:30  I am safe.
```

Collect the IDs beforehand, best by scanning the codes of the group when you meet. Everybody is asked as soon as they
can be reached, also hours later. Only "I am safe", "ok" and the like count as safe, everything else has to be read by a
person.

"Not reached" may only mean that nobody is in between to pass the question on. `--new` forgets the answers and asks
again.

## Robot

```sh
venv/bin/python examples/python/robot.py \
  --allow 0123456789abcdef0123456789abcdef
```

Write `forward`, `back`, `left`, `right`, `stop` or `status` to it. The robot is simulated; your motors go into
`move()`. Copy these three rules into your own project:

- **Permission belongs to a whole ID, never to a name.** Without `--allow` nobody may command it.
- **Commands are private messages, never publications.** Somebody who recorded a publication can play it back later to a
  device that has not seen it before.
- **Every command ends by itself after two seconds.** Connections break, and what you send while the robot is out of
  reach is delivered when it comes back.

The telemetry on `robot/<name>/telemetry` can be read by everybody.

## Sensor logger

```sh
venv/bin/python examples/python/sensor_logger.py \
  log 'sensors/*/temperature' --csv temperature.csv
```

And on another device:

```sh
venv/bin/python examples/python/sensor_logger.py \
  publish sensors/kitchen/temperature \
  --file /sys/class/thermal/thermal_zone0/temp --scale 0.001
```
`sensors/**` collects everything from all sensors. Anybody can publish on any topic: use `--only <ID>` to accept only your own sensors. Without `--file` the values are invented.

## Gateway

```sh
venv/bin/python examples/python/gateway.py
venv/bin/python examples/python/gateway.py --log room.jsonl
venv/bin/python examples/python/gateway.py --mqtt localhost
```

It passes on what people write in the public room: text, chosen name and time. Without an option it only says what it
would do. It does not pass on private messages, IDs, positions or other topics, and nothing goes from the broker into
the mesh. When somebody new appears it tells the room that it is listening, at most every ten minutes. It refuses a
broker outside your own network.

People who write to those nearby do not expect to be recorded, so ask them first, and find out which rules apply to you.

## Protocol check

```sh
venv/bin/python examples/python/protocol_check.py
```

It follows [the protocol document](../docs/PROTOCOL.md) and uses none of the library's code. It exchanges texts, files
and publications with the library itself, and lets the library pass its packets on. A good start if you want to bring
the protocol to another language.
