"""Build dist/: the C core as WebAssembly, and the JavaScript with that core inside as one file.

    uvx --from ziglang python js/build.py      (or: pip install ziglang; python js/build.py)

Users of the library do not need this: dist/ is part of the repository.
"""
import base64
import gzip
import io
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tarfile
import zlib

here = pathlib.Path(__file__).resolve().parent
src, dist, core = here / "src", here / "dist", here.parent / "core"
dist.mkdir(exist_ok=True)

# Core functions that JavaScript calls directly; src/glue.c adds the ones that need structs.
EXPORTS = """node_size wipe set_name set_wide id_from_seed link_up link_down link_rx link_next link_pending link_peer tick
accept reject cancel datagram publication subscribe unsubscribe topic_match add_channel remove_channel neighbors
direction signal_distance jitter_init jitter_pop""".split()


def wasm():
    sources = [src / "glue.c", *sorted((core / "src").glob("btm*.c")), *sorted((core / "src/monocypher").glob("*.c"))]
    subprocess.run([
        sys.executable, "-m", "ziglang", "cc", "-target", "wasm32-wasi", "-std=c11", "-Wall", "-Wextra", "-DBTM_LARGE",
        "-Oz", "-flto", "-fno-stack-protector", "-DBLAKE2_NO_UNROLLING", "-mexec-model=reactor",
        "-Wl,--strip-all", "-Wl,--gc-sections", "-Wl,-z,stack-size=65536",
        "-Wl,--export=__heap_base", *(f"-Wl,--export=btm_{f}" for f in EXPORTS),
        *map(str, sources), "-o", str(dist / "btm.wasm")], check=True)


def module():
    """index.js names the files and the public exports; everything else stays private."""
    parts, public = [], []
    for names, file in re.findall(r'^export \{(.*?)\} from "\./(.*?)";', (src / "index.js").read_text(), re.M | re.S):
        public += [n.strip() for n in names.split(",") if n.strip()]
        text = re.sub(r'^import .*? from "\./.*?";\n', "", (src / file).read_text(), flags=re.M | re.S)
        parts.append(re.sub(r"^export ", "", text, flags=re.M).strip())
    z = zlib.compressobj(9, zlib.DEFLATED, -15)
    core = base64.b64encode(z.compress((dist / "btm.wasm").read_bytes()) + z.flush()).decode()
    body = "\n\n".join([*parts, f'const CORE = "{core}";'])
    names = ", ".join(public)
    head = "// Bluetooth messaging for browsers and Node. Made by build.py from src/; do not edit.\n// MIT licence, Copyright (c) 2026 cagataycali. The cryptography is Monocypher, by Loup Vaillant and others, CC0.\n"
    (dist / "btm.mjs").write_text(f"{head}{body}\n\nexport {{ {names} }};\n")
    (dist / "btm.js").write_text(f'{head}var BluetoothMessaging = (() => {{\n"use strict";\n{body}\n\nreturn {{ {names} }};\n}})();\n')
    for name in ("btm.d.ts", "react.d.ts", "react.mjs"):
        shutil.copy(src / name, dist / name)


def package():
    """What `npm install <address>` takes. All times are 0, so that the same input gives the same file."""
    files = json.loads((here / "package.json").read_text())["files"]
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w") as t:
        for name in ["package.json", "README.md", "LICENSE", *sorted(files)]:
            f = here / name
            info = tarfile.TarInfo(f"package/{f.relative_to(here)}")
            info.size = f.stat().st_size
            t.addfile(info, f.open("rb"))
    (dist / "bluetooth-messaging.tgz").write_bytes(gzip.compress(raw.getvalue(), 9, mtime=0))


if __name__ == "__main__":
    if sys.argv[1:] != ["--js"]:  # --js skips the C compiler
        wasm()
    module()
    package()
    for f in sorted(dist.iterdir()):
        print(f"{f.stat().st_size:8} {f.relative_to(here)}")
