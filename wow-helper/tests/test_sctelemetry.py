"""sctelemetry against tests/mock_game.py (a stand-in for the game), from RGCK's own tests.

Needs grpcio and protobuf; without them (lute's system python, the merge bot) they are skipped:
  uv run --no-project --with grpcio --with protobuf python -m unittest discover -s wow-helper/tests
"""
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, HERE)

try:
    import grpc  # noqa: F401
    HAVE_GRPC = True
except ImportError:
    HAVE_GRPC = False
if HAVE_GRPC:
    import mock_game  # noqa: E402
    from sctelemetry import passphrase  # noqa: E402
    from sctelemetry.client import Telemetry  # noqa: E402
needs_grpc = unittest.skipUnless(HAVE_GRPC, "needs grpcio and protobuf")

PW = "pw-for-tests"


def wait(cond, timeout=5.0):
    end = time.time() + timeout
    while time.time() < end:
        v = cond()
        if v:
            return v
        time.sleep(0.05)
    return cond()


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


@needs_grpc
class PassphraseTest(unittest.TestCase):
    def test_from_xml(self):
        xml = '<Attributes><Attr name="Other" value="x"/><Attr name="GameTelemetryPassphrase" value="ab-12"/></Attributes>'
        self.assertEqual(passphrase.from_xml(xml), "ab-12")

    def test_from_xml_missing_or_bad(self):
        self.assertIsNone(passphrase.from_xml('<Attributes><Attr name="Other" value="x"/></Attributes>'))
        self.assertIsNone(passphrase.from_xml("not xml"))
        self.assertIsNone(passphrase.from_xml('<Attributes><Attr name="GameTelemetryPassphrase" value=""/></Attributes>'))

    def test_find_prefers_file_then_newest_profile(self):
        with tempfile.TemporaryDirectory() as d:
            for i, ch in enumerate(("LIVE", "PTU")):
                prof = os.path.join(d, ch, "USER", "Client", "0", "Profiles", "default")
                os.makedirs(prof)
                f = os.path.join(prof, "attributes.xml")
                with open(f, "w") as fh:
                    fh.write('<Attributes><Attr name="GameTelemetryPassphrase" value="%s"/></Attributes>' % ch.lower())
                os.utime(f, (1000 + i, 1000 + i))
            found = passphrase.find(roots=[d])
            self.assertEqual(found.value, "ptu")
            pf = os.path.join(d, "pp.txt")
            with open(pf, "w") as fh:
                fh.write("from-file\n")
            self.assertEqual(passphrase.find(roots=[d], passphrase_file=pf).value, "from-file")


@needs_grpc
class ClientTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server, cls.port, cls.ship = mock_game.serve(port=0, passphrase=PW, interval_ms=30)
        cls.tmp = tempfile.TemporaryDirectory()
        cls.ppf = os.path.join(cls.tmp.name, "pp.txt")
        with open(cls.ppf, "w") as f:
            f.write(PW)
        cls.t = Telemetry(address="127.0.0.1:%d" % cls.port, roots=[cls.tmp.name], passphrase_file=cls.ppf)
        cls.t.start()
        assert wait(lambda: cls.t.state().get("connected")), cls.t.health()

    @classmethod
    def tearDownClass(cls):
        cls.t.stop()
        cls.server.stop(0)
        cls.tmp.cleanup()

    def test_state(self):
        s = self.t.state()
        self.assertTrue(s["connected"])
        self.assertLess(s["age_ms"], 1000)
        self.assertEqual(s["game"]["state"], "in_game")
        self.assertEqual(s["vehicle"]["state"]["name"], "Cutlass Black")

    def test_cockpit_fields(self):
        s = self.t.state()
        vs = s["vehicle"]["state"]
        self.assertEqual(len(vs["shields"]["faces"]), 4)
        self.assertIn("reserves", vs["flight"]["instruments"]["boost"])
        self.assertEqual(set(vs["annunciators"]), {"pwr", "wpn", "thr", "shld", "cool", "qdrv", "radr", "prox", "hit", "misl"})
        self.assertIn("shield_emitters", vs["power"])
        w = s["weapons"]
        self.assertEqual(w["preset_name"], "All Weapons")
        self.assertEqual(len(w["weapons"]), 4)
        self.assertEqual({c["type"] for c in w["countermeasures"]},
                         {"COUNTERMEASURE_TYPE_DECOY", "COUNTERMEASURE_TYPE_NOISE"})
        self.assertGreater(s["game_time_ms"], 1.6e12)

    def test_countermeasure_count_follows_a_tap(self):
        dec = lambda: [c["amount"] for c in self.t.state()["weapons"]["countermeasures"]  # noqa: E731
                       if c["type"] == "COUNTERMEASURE_TYPE_DECOY"][0]
        n = dec()
        self.assertTrue(self.t.trigger("v_weapon_countermeasure_decoy_launch")["ok"])
        self.assertTrue(wait(lambda: dec() == n - 1))

    def test_alert_inputs(self):
        vs = lambda: self.t.state()["vehicle"]["state"]  # noqa: E731
        try:
            self.ship.misl, self.ship.hit, self.ship.face_down, self.ship.o2 = True, True, True, 12.0
            self.assertTrue(wait(lambda: vs()["annunciators"]["misl"] == "ANNUNCIATOR_STATE_MAJOR_FLASHING"))
            time.sleep(0.1)
            st = self.t.state()
            self.assertEqual(st["vehicle"]["state"]["annunciators"]["hit"], "ANNUNCIATOR_STATE_MAJOR_ON")
            self.assertEqual(st["vehicle"]["state"]["shields"]["faces"][0], 0.0)
            self.assertEqual(st["actor"]["vitals"]["oxygen"]["current"], 12.0)
        finally:
            self.ship.misl, self.ship.hit, self.ship.face_down, self.ship.o2 = False, False, False, 98.0

    def test_events_are_numbered(self):
        n0 = max([e["n"] for e in self.t.state()["events"]] or [0])
        self.ship.events.append(mock_game.T.GameEvent.GAME_EVENT_TYPE_ACTOR_DOWNED)
        ev = wait(lambda: [e for e in self.t.state()["events"] if e["n"] > n0])
        self.assertEqual([e["type"] for e in ev], ["actor_downed"])

    def test_frame_stats_only_when_on(self):
        self.assertNotIn("debug", self.t.state()["game"])        # displayinfo off: no debug sub-frame
        self.ship.debug = True
        try:
            d = wait(lambda: self.t.state()["game"].get("debug"))
            self.assertGreater(d["fps"], 30)
            self.assertIn("frame_time_ms", d)
            self.assertEqual(d["shard_name"], "EUW 042")
            self.assertIn("ping_ms", d["network"])
            self.assertIn("hitch_count", d["server"])
        finally:
            self.ship.debug = False

    def test_seats_and_modes(self):
        st = lambda: self.t.state()["actor"]["state"]  # noqa: E731
        try:
            self.ship.seat = "gunner"
            self.assertTrue(wait(lambda: st().get("crew_role") == "ACTOR_CREW_ROLE_GUNNER"))
            self.ship.seat = "foot"
            self.assertTrue(wait(lambda: st().get("locomotion") == "ACTOR_LOCOMOTION_STATE_ON_FOOT"))
            self.assertNotIn("vehicle", self.t.state())                 # no vehicle sub-frame on foot
            self.ship.seat, self.ship.op = "pilot", mock_game.T.ACTOR_OPERATOR_MODE_MINING
            self.assertTrue(wait(lambda: st().get("operator_mode") == "ACTOR_OPERATOR_MODE_MINING"))
        finally:
            self.ship.seat, self.ship.op = "pilot", mock_game.T.ACTOR_OPERATOR_MODE_FLIGHT

    def test_place_changes_and_death(self):
        chain = lambda: [h["id"] for h in self.t.state()["actor"]["state"]["location"]["hierarchy"]]  # noqa: E731
        self.assertEqual(chain(), ["stanton", "hurston", "lorville"])
        n0 = max([e["n"] for e in self.t.state()["events"]] or [0])
        try:
            self.ship.place = 3
            self.assertTrue(wait(lambda: chain() == ["stanton", "arccorp", "area18"]))
            self.ship.dead = True
            self.ship.events.append(mock_game.T.GameEvent.GAME_EVENT_TYPE_ACTOR_DEAD)
            self.assertTrue(wait(lambda: self.t.state()["actor"]["vitals"]["health"]["current"] == 0))
            self.ship.dead = False
            self.ship.events.append(mock_game.T.GameEvent.GAME_EVENT_TYPE_ACTOR_RESPAWN)
            ev = wait(lambda: [e["type"] for e in self.t.state()["events"] if e["n"] > n0][-2:] == ["actor_dead", "actor_respawn"])
            self.assertTrue(ev)
        finally:
            self.ship.place, self.ship.dead = 0, False

    def test_frozen_stream_ages(self):
        self.ship.frozen = True
        try:
            self.assertTrue(wait(lambda: self.t.state()["age_ms"] > 600))
        finally:
            self.ship.frozen = False
        self.assertTrue(wait(lambda: self.t.state()["age_ms"] < 300))

    def test_contract_kept_then_cleared(self):
        c = lambda: self.t.state()["actor"]["state"].get("tracked_contract", {}).get("details")  # noqa: E731
        self.assertEqual(wait(c)["title"], "Deliver cargo to Area18")
        time.sleep(0.1)   # later frames carry only the revision; the client keeps the details
        self.assertIn("current_objective", c())
        with self.ship.lock:
            self.ship.objective, self.ship.revision = 1, self.ship.revision + 1
        self.assertTrue(wait(lambda: (c() or {}).get("objectives_completed") == 2))
        self.assertEqual(c()["current_objective"]["text"], "Deliver 4 SCU to Area18")
        self.ship.tracking = False
        try:
            self.assertTrue(wait(lambda: "tracked_contract" not in self.t.state()["actor"]["state"]))
        finally:
            self.ship.tracking = True

    def test_health_names_source_not_value(self):
        h = self.t.health()
        self.assertEqual(h["passphrase_from"], self.ppf)
        self.assertNotIn(PW, json.dumps(h))
        self.assertNotIn(PW, json.dumps(self.t.state()))

    def test_actions(self):
        names = {a["name"] for a in self.t.actions(fresh=True)}
        self.assertIn("v_toggle_landing_system", names)

    def test_trigger_and_rate_limit(self):
        gear = lambda: self.t.state()["vehicle"]["state"]["flight"]["state"]["gear"]  # noqa: E731
        before = gear()
        r = self.t.trigger("v_toggle_landing_system")
        self.assertTrue(r["ok"], r)
        self.assertEqual(self.t.trigger("v_toggle_landing_system")["status"], "rate_limited")
        self.assertTrue(wait(lambda: gear() != before))

    def test_refusals(self):
        self.assertEqual(self.t.trigger("v_self_destruct")["status"], "unknown_action")
        self.assertEqual(self.t.trigger("v_lights", hold_ms=500)["status"], "hold_not_allowed")
        self.assertFalse(self.t.trigger("v_invoke_ping", hold_ms=20000)["ok"])
        self.assertTrue(self.t.trigger("v_invoke_ping", hold_ms=500)["ok"])


@needs_grpc
class BackoffTest(unittest.TestCase):
    def test_long_outage_does_not_overflow(self):
        # Freyia, 2026-12-22: hours with telemetry off reached attempt 1025 and killed the thread
        from sctelemetry.client import _backoff, BACKOFF_MAX, JITTER
        for attempt in (0, 1, 5, 1025, 10**6):
            d = _backoff(attempt)
            self.assertLessEqual(d, BACKOFF_MAX * (1 + JITTER))
            self.assertGreater(d, 0)


@needs_grpc
class WrongPassphraseTest(unittest.TestCase):
    def test_unauthenticated_is_explained(self):
        server, port, _ = mock_game.serve(port=0, passphrase="right")
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "pp.txt")
            with open(f, "w") as fh:
                fh.write("wrong")
            t = Telemetry(address="127.0.0.1:%d" % port, roots=[d], passphrase_file=f)
            t.start()
            try:
                h = wait(lambda: t.health() if t.health()["code"] else None)
                self.assertEqual(h["code"], "UNAUTHENTICATED")
                self.assertFalse(h["connected"])
                self.assertTrue(h["error"])
            finally:
                t.stop()
                server.stop(0)


@needs_grpc
class HttpTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server, cls.gport, _ = mock_game.serve(port=0, passphrase=PW, interval_ms=30)
        cls.tmp = tempfile.TemporaryDirectory()
        ppf = os.path.join(cls.tmp.name, "pp.txt")
        keyf = os.path.join(cls.tmp.name, "key.txt")
        with open(ppf, "w") as f:
            f.write(PW)
        with open(keyf, "w") as f:
            f.write("k3y\n")
        cls.port = free_port()
        cls.proc = subprocess.Popen(
            [sys.executable, "-m", "sctelemetry", "--port", str(cls.port), "--game", "127.0.0.1:%d" % cls.gport,
             "--passphrase-file", ppf, "--root", cls.tmp.name, "--key-file", keyf],
            cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        cls.base = "http://127.0.0.1:%d" % cls.port
        assert wait(lambda: cls._get("/sct/health").get("connected"), 10)

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait(5)
        cls.server.stop(0)
        cls.tmp.cleanup()

    @classmethod
    def _get(cls, path):
        try:
            with urllib.request.urlopen(cls.base + path, timeout=2) as r:
                return json.loads(r.read())
        except (OSError, ValueError):
            return {}

    def _post(self, path, body, headers):
        req = urllib.request.Request(self.base + path, data=json.dumps(body).encode(), method="POST", headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=3) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            return e.code, None

    def test_page_and_reads(self):
        with urllib.request.urlopen(self.base + "/sct/", timeout=2) as r:
            self.assertIn("text/html", r.headers["Content-Type"])
            page = r.read()
            self.assertIn(b"X-Helper-Key", page)
            self.assertIn(b'id="default-pages"', page)
        self.assertTrue(self._get("/sct/state.json")["connected"])
        self.assertTrue(self._get("/sct/actions")["actions"])
        s = self._get("/sct/state.json")
        self.assertIn("countermeasures", s["weapons"])
        self.assertIn("quantum_fuel", s["vehicle"]["state"]["flight"]["instruments"])

    def test_post_needs_x_sys_and_key(self):
        body = {"name": "v_lights"}
        self.assertEqual(self._post("/sct/action", body, {})[0], 403)
        self.assertEqual(self._post("/sct/action", body, {"X-Sys": "1"})[0], 401)
        self.assertEqual(self._post("/sct/action", body, {"X-Sys": "1", "X-Helper-Key": "nope"})[0], 401)
        code, r = self._post("/sct/action", body, {"X-Sys": "1", "X-Helper-Key": "k3y"})
        self.assertEqual(code, 200)
        self.assertTrue(r["ok"], r)


if __name__ == "__main__":
    unittest.main()
