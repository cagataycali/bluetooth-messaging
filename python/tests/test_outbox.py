from bluetooth_messaging.outbox import Outbox


class Stack:
    """Takes `room` frames, then refuses until it is told otherwise."""
    def __init__(self, room):
        self.room, self.got, self.now = room, [], 0.0

    def send(self, frame, force):
        if not self.room and not force:
            return False
        self.room = max(0, self.room - 1)
        self.got.append(frame)
        return True


def make(room, frames):
    s, it = Stack(room), iter([bytes([i]) for i in range(frames)])
    return s, Outbox(s.send, lambda: s.now), lambda: next(it, None)


def test_order_and_room():
    s, box, more = make(4, 20)
    while box.fill(more) and (box.pump() or s.room):
        pass
    assert len(s.got) == 4 and len(box.waiting) == Outbox.ROOM  # the rest stays in the core
    s.room = 100
    box.ready()
    while box.fill(more):
        box.pump()
    assert s.got == [bytes([i]) for i in range(20)] and box.stuck() == 0


def test_a_lost_ready_call():
    s, box, more = make(2, 10)
    box.fill(more), box.pump()
    s.now = 0.9
    assert not box.wants_push()
    s.now = 1.1
    assert box.wants_push() and box.push() and len(s.got) == 3 and box.forced == 1
    assert not box.wants_push()  # only one in a second
    s.now = 2.2
    assert box.wants_push() and box.push() and box.stuck() > 2  # a written frame is no sign of life
    s.room = 100
    assert box.ready() and box.stuck() == 0 and not box.waiting


def test_silence_for_good_shows():
    s, box, more = make(0, 100)
    for i in range(24):
        s.now = i / 2
        box.fill(more)
        box.push() if box.wants_push() else box.pump()
    assert box.stuck() >= 10 and 9 <= box.forced <= 12
