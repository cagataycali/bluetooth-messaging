"""Compile the C core into the extension module bluetooth_messaging._core.

The declarations come straight from btm.h, so the binding cannot drift from the C API.
"""
import pathlib
import re
import sys

from cffi import FFI

here = pathlib.Path(__file__).resolve().parent
h = (here / "core/include/btm.h").read_text()
constants = dict(re.findall(r"^#define (BTM_\w+) (\d+)\b", h, re.M))
h = re.sub(r"/\*.*?\*/", "", h, flags=re.S)
h = re.sub(r"#ifdef __cplusplus.*?#endif", "", h, flags=re.S)
h = re.sub(r"^#.*(?:\\\n.*)*$", "", h, flags=re.M)
for name, value in constants.items():
    h = re.sub(rf"\b{name}\b", value, h)

ffi = FFI()
ffi.cdef(h + "".join(f"#define {k} {v}\n" for k, v in constants.items()) + """
#define BTM_MAX_LINKS ...
#define BTM_MAX_PEERS ...
extern "Python" void py_random(void *, uint8_t *, size_t);
extern "Python" uint32_t py_now(void *);
extern "Python" void py_event(void *, const btm_event *);
extern "Python" int py_read(void *, uint32_t, uint64_t, uint8_t *, uint32_t);
""")
ffi.set_source(
    "bluetooth_messaging._core",
    '#include "btm.h"',
    sources=[f"core/src/{f}" for f in ("btm.c", "btm_noise.c", "btm_find.c", "btm_stream.c", "monocypher/monocypher.c", "monocypher/monocypher-ed25519.c")],
    include_dirs=["core/include"],
    libraries=["m"] if sys.platform != "win32" else [],
)
if __name__ == "__main__":
    ffi.compile(verbose=True)
