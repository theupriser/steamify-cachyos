#!/usr/bin/env python3
# Steamify CachyOS: lets the Steam Machine's wired NIC wake it from a full shutdown (S5).
# The firmware's SSDT (the "AMD GpMsSsdt" table) declares the wake states of GPP5, the PCIe
# root port of the Realtek NIC, only up to S4: its _PRW method returns Package(){0x0F, 0x04}, so
# Linux never arms that port for S5. This reads the firmware's table and writes a copy that
# returns 0x05 there (checksum fixed, OEM revision raised by one so it counts as the newer table).
#   steamify-acpi-s5.py <firmware table> <patched table>
# Exit status: 0 patched, 10 nothing to do (the table already declares S5), 11 not a table
# this knows how to patch (nothing is written), 12 not a valid ACPI table.
# The table is walked as AML (the Scope for the port, its _PRW method, the Return inside it)
# instead of patching a byte offset, so it holds across firmware versions that move things.
import struct
import sys

PORT_PATH = b"\\\x2f\x03_SB_PCI0GPP5"   # RootChar, MultiNamePrefix, 3 segments: \_SB.PCI0.GPP5
RETURN_PKG = bytes([0xA4, 0x12, 0x06, 0x02, 0x0A, 0x0F, 0x0A])  # Return(Package(2){0x0F, <byte>})
S4, S5 = 0x04, 0x05


def pkg_length(d, i):
    """AML PkgLength at d[i]: (length, bytes used)."""
    lead = d[i]
    extra = lead >> 6
    if extra == 0:
        return lead & 0x3F, 1
    val = lead & 0x0F
    for k in range(extra):
        val |= d[i + 1 + k] << (4 + 8 * k)
    return val, 1 + extra


def find_blocks(d, op, name_start, lo, hi):
    """Yield (body start, end) of every op (Scope 0x10 / Method 0x14) in d[lo:hi] whose name begins with name_start."""
    i = lo
    while True:
        i = d.find(bytes([op]), i, hi)
        if i < 0:
            return
        try:
            length, used = pkg_length(d, i + 1)
        except IndexError:
            return
        body = i + 1 + used
        end = i + 1 + length
        if end <= hi and d[body:body + len(name_start)] == name_start:
            yield body, end
        i += 1


def patch(table):
    d = bytearray(table)
    if len(d) < 36 or d[:4] != b"SSDT" or struct.unpack_from("<I", d, 4)[0] != len(d) or sum(d) % 256:
        return 12, None
    hits = []   # offsets of the S-state byte, with its value
    for s_body, s_end in find_blocks(d, 0x10, PORT_PATH, 36, len(d)):
        for m_body, m_end in find_blocks(d, 0x14, b"_PRW", s_body, s_end):
            i = m_body
            while True:
                i = d.find(RETURN_PKG, i, m_end)
                if i < 0:
                    break
                hits.append(i + len(RETURN_PKG))
                i += 1
    if not hits:
        return 11, None
    values = {d[o] for o in hits}
    if values == {S5}:
        return 10, None
    if S4 not in values:
        return 11, None
    for o in hits:
        if d[o] == S4:
            d[o] = S5
    struct.pack_into("<I", d, 24, (struct.unpack_from("<I", d, 24)[0] + 1) & 0xFFFFFFFF)
    d[9] = 0
    d[9] = (-sum(d)) & 0xFF
    return 0, bytes(d)


def main():
    if len(sys.argv) != 3:
        print("usage: steamify-acpi-s5.py <firmware table> <patched table>", file=sys.stderr)
        return 2
    with open(sys.argv[1], "rb") as f:
        table = f.read()
    status, patched = patch(table)
    if patched is not None:
        with open(sys.argv[2], "wb") as f:
            f.write(patched)
    return status


if __name__ == "__main__":
    sys.exit(main())
