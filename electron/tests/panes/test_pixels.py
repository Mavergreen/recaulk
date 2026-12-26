# platform: host-agnostic -- a C compiler, for this host
# spec: pixels.h -- the probe column is read back as it was drawn, at both scales, whatever the pixel order and with the shifts
#       a display's colour space makes; what cannot be read is called unreadable
import ctypes
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
COLOURS = {"K": (0, 0, 0), "W": (255, 255, 255), "R": (255, 0, 0), "G": (0, 255, 0), "B": (0, 0, 255), "C": (0, 255, 255),
           "M": (255, 0, 255), "grey": (128, 128, 128)}
BGRA, ARGB = (2, 1, 0), (1, 2, 3)


class Sample(ctypes.Structure):
    _fields_ = [(name, ctypes.c_int) for name in
                ("frame", "open", "marker_top", "marker_bottom", "pane_top", "pane_bottom")] + [("middle", ctypes.c_char)]


class Order(ctypes.Structure):
    _fields_ = [(name, ctypes.c_int) for name in ("red", "green", "blue")]


class PixelsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp(prefix="test-pixels.")
        library = os.path.join(cls.dir, "pixels.so")
        subprocess.check_call([os.environ.get("CC", "cc"), "-std=c99", "-Wall", "-Wextra", "-Werror", "-fPIC", "-shared",
                               os.path.join(HERE, "pixels.c"), "-o", library])
        cls.decode = ctypes.CDLL(library).pane_decode
        cls.decode.argtypes = [ctypes.c_char_p] + [ctypes.c_size_t] * 3 + [Order, ctypes.c_int, ctypes.POINTER(Sample)]

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir)

    def read(self, boxes, scale=1, order=BGRA, shift=0, height=600, padding=12):
        """Draws BOXES, (left, top, right, bottom, colour) in points, over white, and decodes them."""
        width = 48
        stride = width * scale * 4 + padding
        rows = []
        for y in range(height):
            row = [COLOURS["W"]] * width
            for left, top, right, bottom, colour in boxes:
                if top <= y < bottom:
                    row[left:right] = [COLOURS[colour]] * (right - left)
            line = bytearray()
            for rgb in row:
                pixel = bytearray(4)
                for place, value in zip(order, rgb):
                    pixel[place] = max(shift, min(255 - shift, value))
                line += bytes(pixel) * scale
            rows += [bytes(line) + b"\0" * padding] * scale
        sample = Sample()
        ok = self.decode(b"".join(rows), width * scale, height * scale, stride, Order(*order), scale, ctypes.byref(sample))
        return sample if ok else None

    def strip(self, frame):
        bits = [1] + [frame >> n & 1 for n in range(5, -1, -1)] + [0]
        return [(n * 6, 0, n * 6 + 6, 8, "W" if bit else "K") for n, bit in enumerate(bits)]

    def test_every_frame_number(self):
        for frame in range(64):
            self.assertEqual(frame, self.read(self.strip(frame), height=301).frame)

    def test_what_is_drawn_is_read(self):
        drawn = self.strip(37) + [(0, 10, 20, 20, "K"), (0, 200, 20, 460, "R"), (24, 200, 48, 460, "B"), (24, 210, 48, 450, "G")]
        for scale in (1, 2):
            for order in (BGRA, ARGB):
                for shift in (0, 90):
                    seen = self.read(drawn, scale, order, shift)
                    self.assertEqual((37, 1, 200, 460, 210, 450, b"G"),
                                     (seen.frame, seen.open, seen.marker_top, seen.marker_bottom, seen.pane_top,
                                      seen.pane_bottom, seen.middle))

    def test_an_overlay_the_element_and_the_clip(self):
        base = self.strip(1) + [(0, 200, 20, 460, "R")]
        for colour in "MBC":
            seen = self.read(base + [(24, 200, 48, 460, colour)])
            self.assertEqual((colour.encode(), 0), (seen.middle, seen.open))
            self.assertEqual(200 if colour == "C" else -1, seen.pane_top)

    def test_what_cannot_be_read(self):
        self.assertEqual(-1, self.read([(0, 0, 48, 8, "W")]).frame)
        self.assertEqual(-1, self.read([(0, 0, 48, 8, "K")]).frame)
        torn = self.read(self.strip(5) + [(12, 0, 18, 8, "grey"), (0, 10, 20, 20, "grey"), (24, 200, 48, 460, "grey")])
        self.assertEqual((-1, -1, b"?"), (torn.frame, torn.open, torn.middle))
        self.assertIsNone(self.read([], height=300))
        sample = Sample()
        self.assertEqual(0, self.decode(b"\0" * 4000, 10, 100, 40, Order(*BGRA), 1, ctypes.byref(sample)))


if __name__ == "__main__":
    unittest.main()
