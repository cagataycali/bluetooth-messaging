import sys

from setuptools import setup

# Release wheels are built on 3.10. A local build on 3.15 can produce a
# platform-qualified .abi3 extension name that older interpreters cannot import.
options = {"bdist_wheel": {"py_limited_api": "cp310"}} if sys.version_info < (3, 15) else {}
setup(cffi_modules=["build_core.py:ffi"], options=options)
