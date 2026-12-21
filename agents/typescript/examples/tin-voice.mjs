// One push-to-talk turn per session. Only the program's private datagrams carry
// this prefix. A normal call, public audio, typing and live video stay local.
import { randomInt } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import { decodeStreamPacket, encodeStreamPacket, JitterBuffer } from "bluetooth-messaging";
import Opus from "opusscript";

const TAG = Buffer.from("BTMV\x01");
// Version 2 binds both directions and an optional reliable JPEG to one phone-chosen request.
const TURN = Buffer.from("BTMV\x02");
const RATE = 24000, FRAME = RATE / 50, PACKET_MS = 60;
const PHOTO_MS = 30000; // Match the phones' reliable transfer deadline.

function envelope(data) {
  if (TAG.equals(data.subarray(0, TAG.length))) return { payload: data.subarray(TAG.length) };
  if (!TURN.equals(data.subarray(0, TURN.length)) || data.length < 22 || data[5] > 1) return;
  const id = Buffer.from(data.subarray(6, 22)).toString("latin1");
  if (!/^[0-9a-f]{16}$/.test(id)) return;
  return { id, withPhoto: !!data[5], header: data.slice(0, 22), payload: data.subarray(22) };
}

function unpack(data) {
  const frames = [];
  for (let i = 0; i < data.length;) {
    const n = data[i++];
    if (!n || n > 100 || i + n > data.length || frames.length === 3) return null;
    frames.push(data.subarray(i, i + n));
    i += n;
  }
  return frames;
}

// Opus can decode a Mesh 16 kHz stream directly into Realtime's 24 kHz PCM
// and vice versa. No microphone, speaker or audio file on the host.
export function voiceProgram(createModel, report = () => {}) {
  let turn;
  const recent = new Map();
  const seen = new Set();
  // Photo and sound travel independently. Either can arrive first. Never reuse a photo
  // on a later question, or start a paid session from a photo alone.
  const photos = new Map();
  function take(key) {
    const item = photos.get(key);
    if (!item) return;
    clearTimeout(item.timer);
    photos.delete(key);
    return item.jpeg;
  }
  return {
    protocol: "openai-opus-v1",
    captions: "text-v1",
    stop() {
      turn?.cancel();
      for (const key of photos.keys()) take(key);
    },
    photo(from, id, jpeg) {
      const key = from + ":v2:" + id;
      if (turn?.key === key) return turn.photo?.(jpeg);
      if (seen.has(key) || photos.has(key)) return;
      if (photos.size >= 8) take(photos.keys().next().value);
      photos.set(key, { jpeg, timer: setTimeout(() => photos.delete(key), PHOTO_MS).unref() });
    },
    receive(from, data, reply, captions) {
      const tag = envelope(data);
      if (!tag) return;
      const p = decodeStreamPacket(tag.payload);
      if (p?.codec !== "opus" || p.key || p.more || p.start !== (p.seq === 0) ||
          (!p.data.length && !p.end) || !unpack(p.data)) return;
      const key = tag.id ? from + ":v2:" + tag.id : from + ":" + p.stream;
      if (turn?.key === key) {
        if (turn.stream === p.stream && turn.withPhoto === tag.withPhoto) turn.push(p);
        return;
      }
      // The first packet can be lost. Accept a short initial gap but never a
      // repeated END or an old stream as permission to open a paid connection.
      if (seen.has(key) || p.end || p.seq > 3) return;
      const now = performance.now(), times = (recent.get(from) ?? []).filter((t) => now - t < 60000);
      const transcript = tag.id && captions?.(tag.id);
      seen.add(key);
      if (seen.size > 256) seen.delete(seen.values().next().value);
      const jpeg = take(key);
      if (turn || times.length >= 10) return transcript?.fail("busy");
      recent.set(from, [...times, now]);
      const controller = new AbortController(), jitter = new JitterBuffer(3);
      let model, last = now, listening = true;
      turn = {
        key, stream: p.stream, withPhoto: tag.withPhoto,
        cancel: () => controller.abort(),
        push(packet) {
          if (listening && !controller.signal.aborted) {
            jitter.push(packet);
            last = performance.now();
          }
        },
      };
      turn.push(p);
      const timeout = setTimeout(turn.cancel, 75000);
      let waiting;
      const signal = controller.signal;
      let awaitingPhoto = tag.withPhoto && !jpeg;
      const photoTimeout = awaitingPhoto ? setTimeout(turn.cancel, PHOTO_MS) : undefined;
      const stop = () => void model?.stop().catch(() => {});
      signal.addEventListener("abort", stop, { once: true });
      async function run() {
        const opus = new Opus(RATE, 1, Opus.Application.VOIP);
        try {
          opus.setBitrate(16000);
          opus.encoderCTL(4006, 0); // Constant bitrate, three frames fit in 312 bytes.
          async function open() {
            let picture = jpeg;
            if (awaitingPhoto) {
              picture = await new Promise((resolve) => {
                turn.photo = resolve;
                signal.addEventListener("abort", () => resolve(), { once: true });
              });
              signal.throwIfAborted();
              awaitingPhoto = false;
              clearTimeout(photoTimeout);
            }
            model = createModel();
            await model.start({
              system: "Answer the speaker briefly in their language. Give just the spoken answer.",
              tools: [], messages: [], effort: "low",
            });
            if (tag.withPhoto && !signal.aborted)
              await model.send({ type: "image", mediaType: "image/jpeg", data: picture });
          }
          // Drain Bluetooth while the socket opens. Bound the startup buffer.
          const queued = [];
          let ready = false;
          const cancelled = new Promise((resolve) => signal.addEventListener("abort", resolve, { once: true }));
          const connected = open().then(() => {
            if (signal.aborted) return stop();
            ready = true;
            for (const audio of queued.splice(0)) send(audio);
          }).catch(() => controller.abort());
          function send(samples) {
            if (ready) {
              void model.send({ type: "audio", audio: { rate: RATE, samples } }).catch(() => controller.abort());
            } else if (queued.length < (tag.withPhoto ? 500 : 150)) queued.push(samples);
            else controller.abort();
          }
          // A header-only Opus frame signals a gap (RFC 6716 §3.2.1). Let
          // this turn's decoder continue and fade the previous sound instead
          // of splicing silence into a word. Start with 20 ms wideband mono.
          const missing = Buffer.from([0x48]);
          while (!signal.aborted && performance.now() - now < 30000) {
            const part = jitter.pop();
            if (part === "done" || (part === "wait" && performance.now() - last > 1500)) break;
            if (part !== "wait") {
              const frames = part === "lost" ? [missing, missing, missing] : unpack(part.data);
              const pcm = frames.map((bytes) => {
                const decoded = opus.decode(bytes);
                if (decoded.length !== FRAME * 2) throw new Error("invalid frame");
                // Only a single 20 ms frame can reuse the header by itself.
                if ((bytes[0] & 3) === 0) missing[0] = bytes[0];
                return decoded;
              });
              if (pcm.length) {
                const b = Buffer.concat(pcm);
                send(new Int16Array(b.buffer, b.byteOffset, b.length / 2));
              }
              if (part !== "lost" && part.end) break;
            }
            await sleep(PACKET_MS, undefined, { signal });
          }
          listening = false;
          await Promise.race([connected, cancelled]);
          signal.throwIfAborted();
          // A photo crossing several relays must not spend the model's reply time.
          waiting = setTimeout(turn.cancel, 15000);
          // The mic stops on release. Give Tin's server VAD enough silence to
          // end the turn even when the user released in the middle of a word.
          send(new Int16Array(RATE));
          const speak = (packet) => reply(tag.header ? Buffer.concat([tag.header, packet]) : packet);
          const answer = await play(model, opus, speak, signal, () => clearTimeout(waiting), transcript);
          transcript?.finish(answer);
        } finally {
          opus.delete();
        }
      }
      void run().catch(() => {
        transcript?.fail(awaitingPhoto ? "photo" : "failed");
        report("Voice turn ended without an answer.");
      }).finally(() => {
        clearTimeout(timeout);
        clearTimeout(photoTimeout);
        clearTimeout(waiting);
        controller.abort();
        jitter.free();
        turn = undefined;
      });
    },
  };
}

async function play(model, opus, reply, signal, started, transcript) {
  const stream = randomInt(65536);
  let answer = "";
  let seq = 0, rest = Buffer.alloc(0), frames = [], next = 0;
  async function emit(end) {
    const packet = encodeStreamPacket({ codec: "opus", stream, seq, start: seq === 0, end, data: Buffer.concat(frames) });
    frames = [];
    seq++;
    await sleep(Math.max(0, next - performance.now()), undefined, { signal });
    next = Math.max(next + PACKET_MS, performance.now() + PACKET_MS - 5);
    for (let i = 0; i < (end ? 3 : 1); i++) {
      if (i) await sleep(35, undefined, { signal });
      try { reply(packet); } catch { /* live voice drops a packet on congestion */ }
    }
  }
  function frame(bytes) {
    const encoded = opus.encode(bytes, FRAME);
    frames.push(Buffer.from([encoded.length]), encoded);
  }
  for await (const e of model.receive()) {
    signal.throwIfAborted();
    if ((e.type === "transcript_delta" && e.role === "assistant") || e.type === "text_delta") {
      answer += e.delta;
      if (Buffer.byteLength(answer) > 16384) throw new Error("caption too long");
      transcript?.delta(e.delta);
    } else if (e.type === "audio_delta") {
      started();
      const s = e.audio.samples;
      const pcm = Buffer.concat([rest, Buffer.from(s.buffer, s.byteOffset, s.byteLength)]);
      let pos = 0;
      while (pos + FRAME * 2 <= pcm.length) {
        frame(pcm.subarray(pos, pos + FRAME * 2));
        pos += FRAME * 2;
        if (frames.length === 6) await emit(false);
      }
      rest = Buffer.from(pcm.subarray(pos));
    } else if (e.type === "response_stop") {
      if (rest.length) {
        const tail = Buffer.alloc(FRAME * 2);
        rest.copy(tail);
        frame(tail);
      }
      if (seq || frames.length) await emit(true);
      else if (!answer || !transcript) throw new Error("no audio");
      return answer;
    }
  }
  throw new Error("interrupted");
}
