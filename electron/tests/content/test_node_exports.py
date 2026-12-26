# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/grammar.md "The schemas" -- each Node of requirements.json has the list of what it exports, and
#       list-exports.py reads one. tests/electron/node-exports-regenerate.sh makes the lists again, and needs the network
import importlib.util
import os
import struct
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CONTENT = os.path.normpath(os.path.join(HERE, "..", "..", "content"))
sys.path.insert(0, CONTENT)
import contentlib as c  # noqa: E402

spec = importlib.util.spec_from_file_location("list_exports", os.path.join(CONTENT, "list-exports.py"))
x = importlib.util.module_from_spec(spec)
spec.loader.exec_module(x)


def library(*symbols, cpu=x.X86_64, tables=1):
    """A Mach-O with nothing but SYMBOLS, each a name and its n_type."""
    text, entries, start = b"\0", b"", 32 + 24 * tables
    for name, kind in symbols:
        entries += struct.pack("<IBBHQ", len(text), kind, 1, 0, 0)
        text += name + b"\0"
    command = struct.pack("<6I", x.LC_SYMTAB, 24, start, len(symbols), start + len(entries), len(text))
    return struct.pack("<8I", x.MH64, cpu, 3, 6, tables, 24 * tables, 0, 0) + command * tables + entries + text


class Lister(unittest.TestCase):
    def test_what_is_exported(self):
        # platform: mach-o/nlist.h -- N_SECT 0x0e, N_ABS 0x02, N_UNDF 0, N_EXT 0x01, N_PEXT 0x10; 0x24 is a stab, N_FUN
        got = x.exports(library((b"_z", 0x0F), (b"_a", 0x0F), (b"_abs", 0x03), (b"_a", 0x0F), (b"_local", 0x0E), (b"_undefined", 0x01),
                                (b"_private", 0x1F), (b"_stab", 0x25), (b"_B", 0x0F)))
        self.assertEqual(got, [b"_B", b"_a", b"_abs", b"_z"])

    def test_the_x86_64_slice_alone_counts(self):
        arm, intel = library((b"_arm", 0x0F), cpu=0x0100000C), library((b"_intel", 0x0F))

        def fat(*slices):
            head, body, at = struct.pack(">2I", x.FAT, len(slices)), b"", 8 + 20 * len(slices)
            for cpu, data in slices:
                head += struct.pack(">5I", cpu, 3, at + len(body), len(data), 0)
                body += data
            return head + body
        self.assertEqual(x.exports(fat((0x0100000C, arm), (x.X86_64, intel))), [b"_intel"])
        for bad in (fat((0x0100000C, arm)), arm, library(tables=0), library((b"_a", 0x0F), tables=2), b"\0" * 64):
            with self.assertRaises(ValueError):
                x.exports(bad)


class Lists(unittest.TestCase):
    def test_each_node_has_its_list(self):
        # which lists there have to be is validate_all's, for every content together
        c.validate_all(CONTENT)
        lists = sorted(os.listdir(os.path.join(CONTENT, "node-exports")))
        self.assertIn("24.24.0-mavericks.15.txt", lists)
        for n in lists:
            with open(os.path.join(CONTENT, "node-exports", n), "rb") as f:
                data = f.read()
            names = data.split(b"\n")
            self.assertEqual(names.pop(), b"")
            self.assertEqual(names, sorted(set(names)))
            self.assertTrue(all(i.isascii() and i.strip() == i and i for i in names))
            for name in (b"_napi_create_function", b"_node_api_symbol_for", b"_uv_run"):
                self.assertIn(name, names)
            # platform: its OpenSSL is a library of its own, measured 2026-12-26
            self.assertFalse([i for i in names if i.startswith((b"_SSL_", b"_EVP_", b"_sqlite3_"))])


if __name__ == "__main__":
    unittest.main()
