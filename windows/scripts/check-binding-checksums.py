#!/usr/bin/env python3
"""Fail when the committed UniFFI bindings no longer match the built otpeek-ffi library.

UniFFI hashes each exported item's signature *and docstring* into an API checksum.
The C# bindings under windows/Otpeek.Interop/Generated are committed, so changing an
exported signature or `///` comment without regenerating them makes the Windows app
fail at startup ("The type initializer for 'Uniffi.Otpeek._UniFFILib' threw an
exception"). Regenerate with windows/scripts/generate-bindings.ps1, or restore the text.

usage: check-binding-checksums.py <libotpeek_ffi.{so,dylib,dll}> <bindings file>...
"""
import ctypes
import re
import sys

PATTERN = re.compile(r"(uniffi_otpeek_ffi_checksum_\w+)\(\)[^0-9]*?(\d+)")


def main() -> int:
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    lib = ctypes.CDLL(sys.argv[1])
    checked = mismatched = 0
    for path in sys.argv[2:]:
        with open(path, encoding="utf-8") as handle:
            pairs = PATTERN.findall(handle.read())
        if not pairs:
            print(f"error: no checksums found in {path}")
            return 1
        for name, expected in pairs:
            function = getattr(lib, name)
            function.restype = ctypes.c_uint16
            actual = function()
            checked += 1
            if actual != int(expected):
                mismatched += 1
                print(f"MISMATCH {path}: {name} bindings={expected} library={actual}")
    print(f"checked {checked} checksums, {mismatched} mismatched")
    if mismatched:
        print("Regenerate the bindings (windows/scripts/generate-bindings.ps1) or revert the "
              "exported signature/docstring change.")
    return 1 if mismatched else 0


if __name__ == "__main__":
    sys.exit(main())
