"""No view of the Star Citizen page scrolls, at the screens it is used on (tests/sct_fit.py).

Runs the page in headless Chromium against tests/mock_game.py --demo. Needs grpcio, protobuf and
playwright (with its Chromium); without them it is skipped:
  uv run --no-project --with grpcio --with protobuf --with playwright python -m unittest tests.test_sct_fit
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, HERE)

try:
    import grpc  # noqa: F401
    from playwright.sync_api import sync_playwright  # noqa: F401
    HAVE = True
except ImportError:
    HAVE = False

if HAVE:
    import mock_game  # noqa: E402
    import sct_fit  # noqa: E402
    from test_sctelemetry import PW, free_port, wait  # noqa: E402


@unittest.skipUnless(HAVE, "needs grpcio, protobuf and playwright")
class FitTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server, cls.gport, _ = mock_game.serve(port=0, passphrase=PW, demo=True)
        cls.tmp = tempfile.TemporaryDirectory()
        ppf = os.path.join(cls.tmp.name, "pp.txt")
        with open(ppf, "w") as f:
            f.write(PW)
        cls.port = free_port()
        cls.proc = subprocess.Popen(
            [sys.executable, "-m", "sctelemetry", "--port", str(cls.port), "--game", "127.0.0.1:%d" % cls.gport,
             "--passphrase-file", ppf, "--root", cls.tmp.name],
            cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        cls.base = "http://127.0.0.1:%d" % cls.port

        def up():
            try:
                with urllib.request.urlopen(cls.base + "/sct/health", timeout=2) as r:
                    return json.loads(r.read()).get("connected")
            except (OSError, ValueError):
                return False
        assert wait(up, 10)

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait(5)
        cls.server.stop(0)
        cls.tmp.cleanup()

    def test_nothing_scrolls(self):
        try:
            fails, _ = sct_fit.run(self.base + "/sct/", log=lambda *_: None)
        except Exception as e:                      # no Chromium for playwright here
            if "Executable doesn't exist" in str(e):
                self.skipTest("playwright's Chromium isn't installed")
            raise
        self.assertEqual(fails, [], "\n".join(fails))


if __name__ == "__main__":
    unittest.main()
