// The town at night behind the map: hills, a river, houses without power, and the light of the message.
// Plain WebGL 2 and no library. It only draws; who is connected to whom is decided in mesh.js.
// One unit in this world is 100 units of the map's layout. x goes right, z comes towards the viewer, y goes up.

const COMMON = `#version 300 es
precision highp float;
uniform vec4 warm[16];  // lights of messages: place, strength
uniform vec4 device[12]; // x, z, how awake (0 to 1), age of its last call (0 to 1)
uniform vec3 eye;
uniform float range, power, ahead, unit, skyline;
const vec3 NIGHT = vec3(.0062, .0112, .0165), DUSK = vec3(.013, .034, .045), TEAL = vec3(.20, .72, .72), FIRE = vec3(1., .64, .20);
float river(float z) { z /= unit; return (.25 + .75 * sin(z * .62 + .4) + z * .16) * unit; }
float hash(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }
vec3 light(vec3 p, vec3 n, vec3 skin) {
  vec3 c = skin * vec3(.040, .074, .094) * (max(dot(n, normalize(vec3(-.6, .42, -.5))), 0.) * 1.5 + .16);
  for (int i = 0; i < 16; i++) {
    if (warm[i].w <= 0.) continue;
    vec3 d = warm[i].xyz - p;
    float q = dot(d, d) / (unit * unit);
    c += skin * FIRE * warm[i].w * (max(dot(n, normalize(d)), 0.) * .85 + .15) / (1. + 5.5 * q) * 2.5 * exp(-q * .3);
  }
  for (int i = 0; i < 12; i++) {
    vec2 d = p.xz - device[i].xy;
    c += skin * TEAL * device[i].z * .5 * exp(-dot(d, d) / (unit * unit) * 9.);
  }
  return c;
}
vec3 far(vec3 c, vec3 p) { // the distance fades into the sky
  float d = length(p - eye) / unit;
  return mix(c, DUSK * (.62 + .25 * power), smoothstep(11., 30., d) * .86);
}
vec4 finish(vec3 c, vec2 at) { // a little grain, so that dark gradients show no steps
  return vec4(pow(c, vec3(.78)) + (hash(at) - .5) / 190., 1.);
}`

const LAND_V = `#version 300 es
in vec3 at; in vec3 normal; in vec2 more; // more: unused, light of the houses around
uniform mat4 view;
out vec3 p; out vec3 n; out vec2 m;
void main() { p = at; n = normal; m = more; gl_Position = view * vec4(at, 1.); }`
const LAND_F = COMMON + `
in vec3 p; in vec3 n; in vec2 m; out vec4 color;
void main() {
  vec3 c = light(p, normalize(n), vec3(.62, .74, .74));
  float bank = abs(p.x - river(p.z)) / unit, water = 1. - smoothstep(.19, .19 + max(.012, fwidth(bank) * 1.2), bank);
  float near = smoothstep(2.6, 5.2, p.z / unit);
  float h = p.y * 7.5 / unit, w = max(fwidth(h), 1e-4);
  float contour = 1. - smoothstep(.4, 1.5, abs(fract(h - .5) - .5) / w);
  contour *= 1. - smoothstep(.25, .7, w);
  c += contour * (TEAL * .016 + c * .9) * (1. - water) * (1. - near * .75);
  for (int i = 0; i < 12; i++) { // each device calls out: a ring runs over the land
    float d = length(p.xz - device[i].xy), r = device[i].w * range * 1.02;
    float ring = exp(-pow((d - r) / (.045 * unit), 2.)) * (1. - device[i].w) * step(.001, device[i].w);
    c += TEAL * device[i].z * (ring * .15 + .011 * (1. - smoothstep(range * .92, range, d)));
  }
  if (water > .01) { // dark, with a little of the sky in it, and lights draw long streaks on it
    vec3 sea = DUSK * (.95 + .35 * smoothstep(.1, .0, bank)) + vec3(1., .6, .28) * power * .012;
    for (int i = 0; i < 16; i++) {
      if (warm[i].w <= 0.) continue;
      vec2 d = (p.xz - warm[i].xz) / unit;
      float wave = .75 + .25 * sin(p.z * 60. / unit + sin(p.x * 9. / unit) * 3.);
      sea += FIRE * warm[i].w * .9 * exp(-d.x * d.x * 9. - d.y * d.y * .7) * wave;
    }
    c = mix(c, sea, water);
  }
  float out_ = smoothstep(-.25, .25, p.x * .16 + p.z * .05 + hash(floor(p.xz * 5.)) * .12 - ahead);
  c += vec3(1., .62, .3) * m.y * out_ * power * .24;
  color = finish(far(c, p), gl_FragCoord.xy);
}`

const HOUSE_V = `#version 300 es
in vec3 corner; in vec3 side; in vec4 place; in vec4 size; // place: x, y, z, turn; size: w, h, d, number
uniform mat4 view;
out vec3 p; out vec3 n; out vec2 uv; flat out float id; flat out vec2 rooms; out vec3 middle;
void main() {
  float s = sin(place.w), c = cos(place.w);
  vec3 q = corner * size.xyz;
  mat3 r = mat3(c, 0., -s, 0., 1., 0., s, 0., c);
  p = r * q + place.xyz; n = r * side; id = size.w; middle = place.xyz;
  float wide = abs(side.x) > .5 ? size.z : size.x;
  rooms = max(vec2(2.), floor(vec2(wide, size.y) / .052 + .5));
  uv = vec2(abs(side.x) > .5 ? corner.z + .5 : corner.x + .5, corner.y) ;
  if (side.y > .5) uv = vec2(-1.);
  gl_Position = view * vec4(p, 1.);
}`
const HOUSE_F = COMMON + `
in vec3 p; in vec3 n; in vec2 uv; flat in float id; flat in vec2 rooms; in vec3 middle; out vec4 color;
void main() {
  vec3 c = light(p, normalize(n), vec3(.72, .78, .78));
  if (uv.x >= 0.) {
    vec2 cell = uv * rooms, f = fract(cell);
    vec2 soft = fwidth(cell);
    float see = 1. - smoothstep(.35, 1.1, max(soft.x, soft.y));
    float glass = smoothstep(.2, .2 + soft.x + .04, f.x) * smoothstep(.8, .8 - soft.x - .04, f.x) * smoothstep(.22, .22 + soft.y + .04, f.y) * smoothstep(.78, .78 - soft.y - .04, f.y);
    glass = mix(.36, glass, see);
    float who = hash(floor(cell) + id * 7.13), on = step(.42, who) * (.55 + .75 * hash(floor(cell) * 3.1 + id));
    on = mix(.5, on, see);
    float lit = smoothstep(-.25, .25, middle.x * .16 + middle.z * .05 + who * .34 - .1 - ahead);
    c *= 1. - glass * .45;
    c += vec3(1., .66, .32) * glass * on * lit * power * 1.05;
  }
  color = finish(far(c, p), gl_FragCoord.xy);
}`

const SKY_V = `#version 300 es
in vec2 at; out vec2 q; void main() { q = at; gl_Position = vec4(at, .9999, 1.); }`
const SKY_F = COMMON + `
in vec2 q; out vec4 color;
void main() {
  vec2 g = gl_FragCoord.xy / 3., k = floor(g);
  float star = step(.9972, hash(k)) * (1. - smoothstep(.1, .5, length(fract(g) - .5))) * hash(k + 3.);
  float up = max(0., q.y - skyline);
  vec3 c = mix(DUSK * (1.25 + .5 * power), NIGHT * .42, 1. - exp(-up * 2.6));
  color = finish(c + vec3(.6, .75, .85) * star * .2 * smoothstep(.05, .5, up), gl_FragCoord.xy);
}`

const LINE_V = `#version 300 es
in vec3 a; in vec3 b; in vec4 ink; in vec2 side; // side: across (-1 to 1), width in pixels
uniform mat4 view; uniform vec2 pixels; out vec4 c; out float s;
void main() {
  vec4 p = view * vec4(a, 1.), q = view * vec4(b, 1.);
  vec2 d = normalize((q.xy / q.w - p.xy / p.w) * pixels + 1e-5);
  p.xy += vec2(-d.y, d.x) * side.x * side.y / pixels * p.w;
  c = ink; s = side.x; gl_Position = p;
}`
const LINE_F = `#version 300 es
precision highp float; in vec4 c; in float s; out vec4 color;
void main() { float k = 1. - abs(s); color = vec4(c.rgb * c.a * k * k * (3. - 2. * k), 1.); }`

const SPOT_V = `#version 300 es
in vec3 at; in vec4 ink; in float size; uniform mat4 view; out vec4 c;
void main() { c = ink; gl_Position = view * vec4(at, 1.); gl_PointSize = size; }`
const SPOT_F = `#version 300 es
precision highp float; in vec4 c; out vec4 color;
void main() {
  float d = length(gl_PointCoord - .5) * 2.;
  float halo = pow(max(0., 1. - d), 2.6), core = 1. - smoothstep(.13, .19, d);
  color = vec4((c.rgb * halo * .75 + mix(c.rgb, vec3(1.), .72) * core) * c.a, 1.);
}`

// ---- A little geometry ----
const minus = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
const cross3 = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
const dot3 = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
const unit3 = a => { const l = Math.hypot(...a); return a.map(v => v / l) }
const smooth = (a, b, v) => { const x = Math.min(1, Math.max(0, (v - a) / (b - a))); return x * x * (3 - 2 * x) }

function random(seed) { return () => (seed = (seed * 16807) % 2147483647) / 2147483647 }
function noise(x, y) {
  const i = Math.floor(x), j = Math.floor(y), f = x - i, g = y - j
  const h = (a, b) => { const s = Math.sin(a * 127.1 + b * 311.7) * 43758.5453; return s - Math.floor(s) }
  const u = f * f * (3 - 2 * f), v = g * g * (3 - 2 * g)
  return (h(i, j) * (1 - u) + h(i + 1, j) * u) * (1 - v) + (h(i, j + 1) * (1 - u) + h(i + 1, j + 1) * u) * v
}
/** Where the river runs, the same as in the shader above. */
const river = z => .25 + .75 * Math.sin(z * .62 + .4) + z * .16
const hills = (x, y) => noise(x, y) * .55 + noise(x * 2.1 + 5, y * 2.1) * .28 + noise(x * 4.3, y * 4.3 + 9) * .17

/** The eye that looks at the town. It works without WebGL too, for the plain map. */
export function createCamera() {
  const view = new Float32Array(16)
  let camera, eye, ray, width = 1, height = 1

  /** sway: the camera follows the pointer a little and is never quite still. */
  function look([sx, sy]) {
    const { eye: e, at, fov, shift, zoom = 1 } = camera
    eye = [e[0] + sx, e[1] + sy, e[2]]
    const f = unit3(minus(at, eye)), r = unit3(cross3(f, [0, 1, 0])), o = cross3(r, f)
    const ax = 1 / Math.tan(fov * Math.PI / 360) * Math.min(zoom, 2 * height / width), t = ax * width / height, near = .1, deep = 60
    ray = { f, r, o, t, ax, skyline: -f[1] / Math.hypot(f[0], f[2]) * t + shift }
    const A = -(deep + near) / (deep - near), B = -2 * deep * near / (deep - near)
    const x = [...r, -dot3(r, eye)], y = [...o, -dot3(o, eye)], z = [-f[0], -f[1], -f[2], dot3(f, eye)]
    for (let i = 0; i < 4; i++) { // shift moves the whole picture up or down without changing the perspective
      view[i * 4] = ax * x[i]
      view[i * 4 + 1] = t * y[i] - shift * z[i]
      view[i * 4 + 2] = A * z[i] + (i === 3 ? B : 0)
      view[i * 4 + 3] = -z[i]
    }
  }

  /** Where a place in the world is on the screen, in CSS pixels, and how large one unit is there. */
  function project(x, y, z) {
    const at = i => view[i] * x + view[i + 4] * y + view[i + 8] * z + view[i + 12]
    const w = at(3)
    return { x: (at(0) / w + 1) / 2 * width, y: (1 - at(1) / w) / 2 * height, size: ray.t * height / 2 / w }
  }
  /** Which place on a level of the given height is under a point of the screen. */
  function unproject(px, py, level) {
    const a = (px / width * 2 - 1) / ray.ax, b = (1 - py / height * 2 - camera.shift) / ray.t
    const d = [0, 1, 2].map(i => ray.f[i] + ray.r[i] * a + ray.o[i] * b), k = d[1] < -.02 ? (level - eye[1]) / d[1] : 40
    return [eye[0] + d[0] * k, eye[2] + d[2] * k]
  }
  return { view, look, project, unproject, set: c => (camera = c), size: (w, h) => { width = w; height = h }, get eye() { return eye }, get skyline() { return ray.skyline } }
}

/** scene: { unit, range, towns: [[x, z, turn, columns, rows]], clear: [[x, z]], camera: { eye, at, fov, shift } } */
export function createNight(canvas) {
  const gl = canvas.getContext('webgl2', { alpha: false, antialias: true, powerPreference: 'low-power' })
  if (!gl) return null

  const program = (v, f) => {
    const p = gl.createProgram()
    for (const [type, source] of [[gl.VERTEX_SHADER, v], [gl.FRAGMENT_SHADER, f]]) {
      const s = gl.createShader(type)
      gl.shaderSource(s, source)
      gl.compileShader(s)
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s))
      gl.attachShader(p, s)
    }
    gl.linkProgram(p)
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p))
    const uniforms = {}
    for (let i = 0; i < gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS); i++) {
      const name = gl.getActiveUniform(p, i).name
      uniforms[name.replace('[0]', '')] = gl.getUniformLocation(p, name)
    }
    return { p, uniforms }
  }
  let land, house, sky, lines, spots
  try {
    [land, house, sky, lines, spots] = [[LAND_V, LAND_F], [HOUSE_V, HOUSE_F], [SKY_V, SKY_F], [LINE_V, LINE_F], [SPOT_V, SPOT_F]].map(s => program(...s))
  } catch (error) { console.warn(error); return null }

  /** A vertex array over one buffer: [[name, numbers]], every vertex, or every instance with per = 1. */
  const array = () => gl.createVertexArray()
  function attach(vao, prog, parts, data, per = 0, buffer = gl.createBuffer()) {
    gl.bindVertexArray(vao)
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer)
    if (data) gl.bufferData(gl.ARRAY_BUFFER, data, gl.STATIC_DRAW)
    const stride = parts.reduce((s, [, n]) => s + n, 0) * 4
    let at = 0
    for (const [name, n] of parts) {
      const l = gl.getAttribLocation(prog.p, name)
      if (l >= 0) { gl.enableVertexAttribArray(l); gl.vertexAttribPointer(l, n, gl.FLOAT, false, stride, at); gl.vertexAttribDivisor(l, per) }
      at += n * 4
    }
    return buffer
  }

  const skyArray = array()
  attach(skyArray, sky, [['at', 2]], new Float32Array([-1, -1, 3, -1, -1, 3]))
  const lineArray = array(), lineBuffer = attach(lineArray, lines, [['a', 3], ['b', 3], ['ink', 4], ['side', 2]])
  const spotArray = array(), spotBuffer = attach(spotArray, spots, [['at', 3], ['ink', 4], ['size', 1]])

  let scene, landArray, landCount = 0, houseArray, houses = 0, width = 1, height = 1, ratio = 1, sharp = 1
  const camera = createCamera()

  const ground = (x, z) => {
    const u = scene.unit, s = x / u, t = z / u
    const back = smooth(-3.4, -13, t), aside = smooth(7, 14, Math.abs(s))
    const hill = hills(s * .42 + 3, t * .42 + 7)
    let h = (hill - .3) * .62 + back * (hill * 5.2 - .5) + aside * hill * 1.8
    const r = Math.abs(s - river(t))
    h = h * smooth(.2, 1.3, r) - .07 * (1 - smooth(.12, .5, r))
    return h * u
  }

  function build(next) {
    scene = next
    camera.set(next.camera)
    const u = scene.unit, rnd = random(41)
    // Houses: rows along streets, none where somebody stands or where the river runs.
    const all = []
    for (const [cx, cz, turn, columns, rows] of scene.towns) for (let i = 0; i < columns; i++) for (let j = 0; j < rows; j++) {
      const a = (i - (columns - 1) / 2) * .31 + (Math.floor(i / 2) % 2) * .06, b = (j - (rows - 1) / 2) * .33
      if (rnd() < .2) continue
      const x = cx + (a * Math.cos(turn) - b * Math.sin(turn)) + (rnd() - .5) * .04, z = cz + (a * Math.sin(turn) + b * Math.cos(turn)) + (rnd() - .5) * .04
      if (Math.abs(x - river(z)) < .42 || scene.clear.some(([p, q]) => Math.hypot(p / u - x, q / u - z) < .23)) continue
      const tall = rnd(), h = tall > .93 ? .42 + rnd() * .26 : .1 + tall * .17
      all.push([x, z, turn, .12 + rnd() * .1, h, .12 + rnd() * .1, all.length])
    }
    houses = all.length
    const data = new Float32Array(houses * 8)
    all.forEach(([x, z, turn, w, h, d, n], i) => data.set([x * u, ground(x * u, z * u) - .03 * u, z * u, -turn, w * u, (h + .03) * u, d * u, n], i * 8))
    const box = []
    const face = (n, corners) => { for (const k of [0, 1, 2, 0, 2, 3]) box.push(...corners[k], ...n) }
    face([0, 0, 1], [[-.5, 0, .5], [.5, 0, .5], [.5, 1, .5], [-.5, 1, .5]])
    face([0, 0, -1], [[.5, 0, -.5], [-.5, 0, -.5], [-.5, 1, -.5], [.5, 1, -.5]])
    face([1, 0, 0], [[.5, 0, .5], [.5, 0, -.5], [.5, 1, -.5], [.5, 1, .5]])
    face([-1, 0, 0], [[-.5, 0, -.5], [-.5, 0, .5], [-.5, 1, .5], [-.5, 1, -.5]])
    face([0, 1, 0], [[-.5, 1, .5], [.5, 1, .5], [.5, 1, -.5], [-.5, 1, -.5]])
    if (houseArray) gl.deleteVertexArray(houseArray)
    houseArray = array()
    attach(houseArray, house, [['corner', 3], ['side', 3]], new Float32Array(box))
    attach(houseArray, house, [['place', 4], ['size', 4]], data, 1)

    // Land: a grid that is finer near the viewer.
    const W = 260, H = 170, [x0, x1, z0, z1] = [-19, 19, -26, 7]
    const X = i => (x0 + (x1 - x0) * i / W) * u, Z = j => (z1 + (z0 - z1) * (j / H) ** 1.35) * u
    const v = new Float32Array((W + 1) * (H + 1) * 8)
    for (let j = 0; j <= H; j++) for (let i = 0; i <= W; i++) {
      const x = X(i), z = Z(j), e = .05 * u
      const n = unit3([ground(x - e, z) - ground(x + e, z), 2 * e, ground(x, z - e) - ground(x, z + e)])
      let glow = 0
      for (const [p, q, , , h] of all) { const d = (p - x / u) ** 2 + (q - z / u) ** 2; if (d < .5) glow += Math.exp(-d * 16) * (.5 + h) }
      v.set([x, ground(x, z), z, ...n, 0, Math.min(glow, 1.6)], (j * (W + 1) + i) * 8)
    }
    const index = new Uint32Array(W * H * 6)
    let k = 0
    for (let j = 0; j < H; j++) for (let i = 0; i < W; i++) {
      const a = j * (W + 1) + i, b = a + 1, c = a + W + 1, d = c + 1
      index.set([a, b, d, a, d, c], k)
      k += 6
    }
    if (landArray) gl.deleteVertexArray(landArray)
    landArray = array()
    attach(landArray, land, [['at', 3], ['normal', 3], ['more', 2]], v)
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gl.createBuffer())
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, index, gl.STATIC_DRAW)
    landCount = index.length
  }

  function size(w, h) {
    width = w
    height = h
    camera.size(w, h)
    ratio = Math.min(devicePixelRatio || 1, w < 700 ? 2 : 1.75) * sharp
    canvas.width = Math.round(w * ratio)
    canvas.height = Math.round(h * ratio)
  }

  // Lines and spots are collected anew for every frame.
  let ink = [], dots = []
  const up = (a, b, k, lift) => [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k + 4 * k * (1 - k) * lift, a[2] + (b[2] - a[2]) * k]
  /** A bow from a to b, from k = from to k = to. fade: how bright its beginning is. */
  function bow(a, b, { from = 0, to = 1, color, width: w = 2, lift = .2, fade = 1, steps = 14 }) {
    const l = Math.hypot(b[0] - a[0], b[2] - a[2]) * lift, n = Math.max(2, Math.ceil(steps * (to - from)))
    for (let i = 0; i < n; i++) {
      const s = k => from + (to - from) * k / n, p = up(a, b, s(i), l), q = up(a, b, s(i + 1), l), r = up(a, b, s(i + 2), l)
      const c = k => [color[0], color[1], color[2], color[3] * (fade + (1 - fade) * k / n)], v = w * ratio
      const P = [...p, ...q, ...c(i)], Q = [...q, ...r, ...c(i + 1)]
      ink.push(...P, -1, v, ...P, 1, v, ...Q, 1, v, ...P, -1, v, ...Q, 1, v, ...Q, -1, v)
    }
  }
  const spot = (p, color, s) => dots.push(...p, ...color, s * ratio)

  /** lights: warm ones, [x, y, z, strength]. devices: [x, z, awake, age]. power: 1 while the houses have light; ahead: how far the cut has come. */
  function draw({ lights = [], devices = [], power = 0, ahead = 9 }) {
    gl.viewport(0, 0, canvas.width, canvas.height)
    const L = new Float32Array(64), D = new Float32Array(48)
    lights.slice(0, 16).forEach((l, i) => L.set(l, i * 4))
    devices.slice(0, 12).forEach((d, i) => D.set(d, i * 4))
    const use = ({ p, uniforms: u }) => {
      gl.useProgram(p)
      if (u.view) gl.uniformMatrix4fv(u.view, false, camera.view)
      if (u.warm) gl.uniform4fv(u.warm, L)
      if (u.device) gl.uniform4fv(u.device, D)
      if (u.eye) gl.uniform3fv(u.eye, camera.eye)
      if (u.range) gl.uniform1f(u.range, scene.range)
      if (u.unit) gl.uniform1f(u.unit, scene.unit)
      if (u.power) gl.uniform1f(u.power, power)
      if (u.ahead) gl.uniform1f(u.ahead, ahead)
      if (u.skyline) gl.uniform1f(u.skyline, camera.skyline)
      if (u.pixels) gl.uniform2f(u.pixels, canvas.width, canvas.height)
    }
    gl.disable(gl.BLEND)
    gl.enable(gl.DEPTH_TEST)
    gl.depthMask(true)
    gl.clear(gl.DEPTH_BUFFER_BIT | gl.COLOR_BUFFER_BIT)
    use(land)
    gl.bindVertexArray(landArray)
    gl.drawElements(gl.TRIANGLES, landCount, gl.UNSIGNED_INT, 0)
    use(house)
    gl.bindVertexArray(houseArray)
    gl.drawArraysInstanced(gl.TRIANGLES, 0, 30, houses)
    gl.depthFunc(gl.LEQUAL)
    use(sky)
    gl.bindVertexArray(skyArray)
    gl.drawArrays(gl.TRIANGLES, 0, 3)
    gl.disable(gl.DEPTH_TEST)
    gl.enable(gl.BLEND)
    gl.blendFunc(gl.ONE, gl.ONE)
    if (ink.length) {
      use(lines)
      gl.bindVertexArray(lineArray)
      gl.bindBuffer(gl.ARRAY_BUFFER, lineBuffer)
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(ink), gl.DYNAMIC_DRAW)
      gl.drawArrays(gl.TRIANGLES, 0, ink.length / 12)
    }
    if (dots.length) {
      use(spots)
      gl.bindVertexArray(spotArray)
      gl.bindBuffer(gl.ARRAY_BUFFER, spotBuffer)
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(dots), gl.DYNAMIC_DRAW)
      gl.drawArrays(gl.POINTS, 0, dots.length / 8)
    }
    ink = []
    dots = []
  }
  /** Fewer pixels, for devices that cannot keep up. */
  function calmer() { if (sharp > .5) { sharp *= .75; size(width, height) } }

  return { look: camera.look, project: camera.project, unproject: camera.unproject, set: camera.set, build, size, draw, bow, spot, ground, up, calmer, get eye() { return camera.eye } }
}
