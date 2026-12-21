import { Identity } from "./identity.js";
import { LoopbackTransport } from "./loopback.js";
import { Messenger } from "./messenger.js";
import { formatPlace } from "./places.js";

/** Three simulated devices nearby, to try things without Bluetooth: Ada next to us, Ben behind her and a sensor
 *  behind him. They use the real library; only the radio is replaced, at the speed we measured with phones. */
export class SimulatedTransport extends LoopbackTransport {
  #others = [];
  #timers = [];
  async start(host) {
    super.start(host);
    const radio = { latency: 30, rate: 15_000 };
    let last = this;
    for (const [name, sensor] of [["Ada", false], ["Ben", false], ["Kitchen sensor", true]]) {
      const transport = new LoopbackTransport();
      const m = await Messenger.start({ name, transport, sensor, identity: await Identity.create() });
      this.#others.push(m);
      try {
        LoopbackTransport.connect(last, transport, radio);
      } catch {
        return this.stop(); // stopped while we were starting
      }
      last = transport;
    }
    const [ada, ben, sensor] = this.#others;
    for (const m of [ada, ben]) {
      m.addEventListener("message", ({ detail: e }) => this.#later(600, () =>
        m.send(e.from, e.text ? `This is ${m.name}. You wrote: ${e.text}` : `This is ${m.name}. Your ${e.kind} arrived: ${e.size} bytes.`).catch(() => {})));
    }
    ada.addEventListener("message", ({ detail: e }) => this.#later(1500, () =>
      ada.send(e.from, formatPlace({ latitude: 41.00824, longitude: 28.97836, label: "Meeting point" })).catch(() => {})));
    ben.subscribe("chat/public");
    ben.addEventListener("published", ({ detail: e }) => this.#later(900, () => ben.publish("chat/public", `Hello ${e.name || "there"}, I can read this too.`)));
    let degrees = 21;
    this.#timers.push(setInterval(() => {
      degrees = Math.round((degrees + (Math.random() - 0.5) / 2) * 10) / 10;
      sensor.publish("sensors/kitchen/temperature", degrees.toFixed(1));
    }, 4000));
  }
  async stop() {
    super.stop();
    this.#timers.splice(0).forEach(clearInterval);
    await Promise.all(this.#others.splice(0).map((m) => m.close()));
  }
  #later(ms, act) { this.#timers.push(setTimeout(() => this.#others.length && act(), ms)); }
}
