"""Small loopback objects and tar streams exercise the verified fixture cache."""
import concurrent.futures
import hashlib
import http.server
import io
from pathlib import Path
import tarfile
import tempfile
import threading
import time
import unittest

import rebuild_fixtures as fixtures


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.requests += 1
        self.send_response(200)
        self.end_headers()
        self.wfile.write(self.server.payload)

    def log_message(self, *args):
        pass


class FixtureTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.cache = self.root / "private cache"
        self.cache.mkdir(mode=0o700)
        self.payload = b"synthetic object"
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.payload = self.payload
        self.server.requests = 0
        thread = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": .02})
        thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(self.server.shutdown)
        self.pin = fixtures.Pin("synthetic", f"http://127.0.0.1:{self.server.server_port}/fixture",
                                len(self.payload), hashlib.sha256(self.payload).hexdigest())

    def fetch(self):
        return fixtures.ensure_object(self.cache, self.pin, time.monotonic() + 2)

    def test_cache_refetch_then_offline(self):
        target = self.fetch()
        target.write_bytes(b"corrupt")
        self.assertEqual(self.fetch().read_bytes(), self.payload)
        self.assertEqual(self.server.requests, 2)
        self.server.shutdown()
        self.assertEqual(self.fetch(), target)
        self.assertEqual(self.server.requests, 2)

    def test_bad_fetch_never_publishes_partial_or_replaces_old_object(self):
        for data in [self.payload[:-1], self.payload + b"x", b"?" * len(self.payload)]:
            with self.subTest(data=data):
                self.server.payload = data
                with self.assertRaisesRegex(RuntimeError, self.pin.sha):
                    self.fetch()
                self.assertEqual(list(self.cache.iterdir()), [])
        old = self.cache / (self.pin.sha + ".bin")
        old.write_bytes(b"corrupt")
        with self.assertRaisesRegex(RuntimeError, str(self.pin.size)):
            self.fetch()
        self.assertEqual(list(self.cache.iterdir()), [old])
        self.assertEqual(old.read_bytes(), b"corrupt")
        self.assertEqual(self.server.requests, 4)

    def test_concurrent_writers_publish_verified_bytes(self):
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            found = list(pool.map(lambda _: self.fetch(), range(4)))
        self.assertEqual(len(set(found)), 1)
        self.assertEqual(found[0].read_bytes(), self.payload)
        self.assertEqual(list(self.cache.iterdir()), [found[0]])

    def archive(self, extra=(), filename="package.tgz"):
        file = self.root / filename
        with tarfile.open(file, "w:gz") as package:
            for path in ["package.json", *fixtures.PDFJS_HASHES, "cmaps/test.bcmap",
                         "wasm/test.wasm", "standard_fonts/font", "other/ignored"]:
                member = tarfile.TarInfo("package/" + path)
                member.size = len(self.payload)
                package.addfile(member, io.BytesIO(self.payload))
            for name, kind in extra:
                member = tarfile.TarInfo(name)
                member.type = kind
                member.linkname = "elsewhere" if kind == tarfile.SYMTYPE else ""
                package.addfile(member)
        return file

    def test_copy_allowlisted_regular_files(self):
        dest = self.root / "package"
        fixtures.unpack_pdf(self.archive(), dest)
        self.assertEqual((dest / "cmaps/test.bcmap").read_bytes(), self.payload)
        self.assertFalse((dest / "other").exists())

    def test_reject_duplicate_link_traversal_and_nested_paths(self):
        for i, (name, kind) in enumerate([("cmaps/test.bcmap", tarfile.REGTYPE),
                                          ("wasm/linked", tarfile.SYMTYPE),
                                          ("cmaps/../../escape", tarfile.REGTYPE),
                                          ("standard_fonts/sub/file", tarfile.REGTYPE)]):
            with self.subTest(name=name), self.assertRaises(ValueError):
                fixtures.unpack_pdf(self.archive([("package/" + name, kind)]), self.root / str(i))
        self.assertFalse((self.root / "escape").exists())

    def test_private_cache_outside_source(self):
        with self.assertRaisesRegex(ValueError, "outside"):
            fixtures.prepare(fixtures.ROOT / "should-not-create-cache", self.root / "pdfjs")
        self.cache.chmod(0o755)
        with self.assertRaisesRegex(ValueError, "private"):
            fixtures.prepare(self.cache, self.root / "pdfjs")
