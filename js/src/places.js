// A place is an ordinary text message that consists of nothing but a geo: URI (RFC 5870), see docs/APP.md.
import { decode, encoder } from "./core.js";

const LABEL_MAX = 60;

/** { latitude, longitude, accuracy, label } or null, which means: show the message as plain text. */
export function parsePlace(text) {
  const m = /^geo:(-?\d{1,3}(?:\.\d+)?),(-?\d{1,3}(?:\.\d+)?)(?:,-?\d+(?:\.\d+)?)?((?:;[\w-]+(?:=[^;\s]*)?)*)$/i.exec(text ?? "");
  if (!m) return null;
  const latitude = Number(m[1]), longitude = Number(m[2]);
  if (Math.abs(latitude) > 90 || Math.abs(longitude) > 180) return null;
  const more = new Map(m[3].split(";").slice(1).map((p) => [p.split("=", 1)[0].toLowerCase(), p.slice(p.indexOf("=") + 1)]));
  if ((more.get("crs") ?? "wgs84").toLowerCase() !== "wgs84") return null; // these numbers mean something else
  if (!/^(\d+(\.\d+)?)?$/.test(more.get("u") ?? "")) return null;
  try {
    const label = decodeURIComponent(more.get("label") ?? "").replace(/\p{Cc}/gu, " ");
    if (encoder.encode(label).length > LABEL_MAX) return null;
    return { latitude, longitude, accuracy: more.get("u") ? Number(more.get("u")) : null, label };
  } catch {
    return null; // not UTF-8
  }
}

/** The text to send for a place. `accuracy` in metres and `label` are optional; a long label is cut to 60 bytes. */
export function formatPlace({ latitude, longitude, accuracy, label }) {
  if (!(Math.abs(latitude) <= 90 && Math.abs(longitude) <= 180)) throw new RangeError("not a place on Earth");
  const number = (x) => (Number(x.toFixed(6)) || 0).toFixed(6).replace(/0$/, ""); // 5 or 6 decimals, never -0
  const b = encoder.encode(label ?? "");
  let n = Math.min(b.length, LABEL_MAX);
  while (n < b.length && (b[n] & 0xc0) === 0x80) n--; // not through the middle of a character
  return `geo:${number(latitude)},${number(longitude)}` + (accuracy >= 0 ? `;u=${Math.round(accuracy)}` : "") +
    (n ? `;label=${encodeURIComponent(decode(b.subarray(0, n)))}` : "");
}
