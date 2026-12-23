"""Client of Star Citizen's own telemetry service (GameTelemetryService, gRPC, SDK 5.0.0).

One background thread holds the TelemetryStream open, reconnects with backoff, and keeps the
latest frame. Nothing is stored or logged: the newest frame replaces the last one. Values the
game sends only on change (the tracked contract's details) are kept until they change.

The passphrase is used in place and never returned, logged or sent anywhere but the game.
"""
import random
import threading
import time
from collections import deque

import grpc
from google.protobuf.json_format import MessageToDict

from ._pb import api_pb2, api_pb2_grpc, types_pb2
from . import passphrase as pp

DEFAULT_ADDRESS = "127.0.0.1:2942"
BACKOFF_MIN, BACKOFF_MAX, JITTER = 1.0, 30.0, 0.2
ACTIONS_TTL = 60.0          # seconds the action list is trusted before it is asked again
MAX_HOLD_MS = 10000
EVENTS_KEPT = 20


def _dict(msg):
    try:   # protobuf < 5.26
        return MessageToDict(msg, preserving_proto_field_name=True, including_default_value_fields=True)
    except TypeError:
        return MessageToDict(msg, preserving_proto_field_name=True, always_print_fields_with_no_presence=True)


def _short(enum_name, prefix):
    """GAME_STATE_IN_GAME -> in_game."""
    if isinstance(enum_name, str) and enum_name.startswith(prefix):
        return enum_name[len(prefix):].lower()
    return enum_name


class Telemetry:
    def __init__(self, address=DEFAULT_ADDRESS, roots=None, passphrase_file=None, clock=time.time):
        self.address = address
        self.roots = roots
        self.passphrase_file = passphrase_file
        self.clock = clock
        self._lock = threading.Lock()
        self._stop = threading.Event()
        self._thread = None
        self._call = None
        self._channel = None
        self._frame = None            # latest TelemetryStreamResponse
        self._frame_at = None
        self._contract = {}           # revision -> details kept
        self._events = deque(maxlen=EVENTS_KEPT)
        self._event_n = 0             # counts events taken, so a page can tell new ones from old
        self._actions = None
        self._actions_at = 0.0
        self._status = {"connected": False, "error": None, "code": None, "since": None,
                        "passphrase": None, "attempt": 0}
        self._last_trigger = None

    # ---- lifecycle -------------------------------------------------------------------------
    def start(self):
        if self._thread and self._thread.is_alive():
            return self
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, name="sctelemetry", daemon=True)
        self._thread.start()
        return self

    def stop(self):
        self._stop.set()
        call = self._call
        if call is not None:
            call.cancel()
        if self._thread:
            self._thread.join(timeout=3)
        if self._channel is not None:
            self._channel.close()

    def _stub(self):
        if self._channel is None:
            self._channel = grpc.insecure_channel(self.address)
        return api_pb2_grpc.GameTelemetryServiceStub(self._channel)

    def _metadata(self):
        found = pp.find(self.roots, self.passphrase_file)
        with self._lock:
            self._status["passphrase"] = found.source if found else None
        if not found:
            return None
        return (("authorization", "Bearer " + found.value),)

    def _set(self, **kw):
        with self._lock:
            self._status.update(kw)

    def _run(self):
        attempt = 0
        while not self._stop.is_set():
            md = self._metadata()
            if md is None:
                self._set(connected=False, error="No passphrase: turn on Game Telemetry in the game, "
                          "or put it in the passphrase file", code="NO_PASSPHRASE")
            else:
                try:
                    self._call = self._stub().TelemetryStream(api_pb2.TelemetryStreamRequest(), metadata=md)
                    for frame in self._call:
                        if attempt or not self._status["connected"]:
                            self._set(connected=True, error=None, code=None, since=self.clock(), attempt=0)
                        attempt = 0
                        self._take(frame)
                        if self._stop.is_set():
                            break
                    if not self._stop.is_set():
                        self._set(connected=False, error="The game closed the stream", code="CLOSED")
                except grpc.RpcError as e:
                    code = e.code().name if hasattr(e, "code") and e.code() else "UNKNOWN"
                    if code == "CANCELLED" and self._stop.is_set():
                        break
                    self._set(connected=False, code=code, error=_explain(code, e))
                finally:
                    self._call = None
            if self._stop.is_set():
                break
            attempt += 1
            self._set(attempt=attempt)
            self._stop.wait(_backoff(attempt))
        self._set(connected=False)

    def _take(self, frame):
        now = self.clock()
        with self._lock:
            self._frame, self._frame_at = frame, now
            if frame.HasField("actor") and frame.actor.state.HasField("tracked_contract"):
                tc = frame.actor.state.tracked_contract
                if tc.HasField("details"):
                    self._contract = {"revision": tc.revision, "details": _dict(tc.details)}
                elif tc.revision != self._contract.get("revision"):
                    self._contract = {"revision": tc.revision, "details": None}
            elif frame.HasField("actor"):
                self._contract = {}       # no longer tracking one: don't show the last one
            for ev in frame.events.events if frame.HasField("events") else ():
                self._event_n += 1
                self._events.append({"n": self._event_n, "t": int(now * 1000), "type": _event_name(ev.type)})

    # ---- reading ---------------------------------------------------------------------------
    def state(self):
        """Compact snapshot for the page. Sub-frames are absent when they don't apply."""
        with self._lock:
            frame, at = self._frame, self._frame_at
            contract = dict(self._contract)
            events = list(self._events)
            status = dict(self._status)
        out = {"connected": status["connected"], "error": status["error"], "code": status["code"],
               "age_ms": None if at is None else int((self.clock() - at) * 1000)}
        if frame is None:
            return out
        d = _dict(frame)
        game = d.get("game", {})
        game["state"] = _short(game.get("state"), "GAME_STATE_")
        out["seq"] = int(d.get("header", {}).get("sequence", 0))
        out["game_time_ms"] = int(d.get("header", {}).get("game_time_unix_ms", 0))
        out["game"] = game
        for k in ("vehicle", "weapons", "actor", "turret"):
            if frame.HasField(k):
                out[k] = d[k]
        if "actor" in out:
            st = out["actor"].get("state", {})
            if "tracked_contract" in st and contract.get("details") is not None:
                st["tracked_contract"]["details"] = contract["details"]
        out["events"] = events
        return out

    def health(self):
        with self._lock:
            status = dict(self._status)
            at = self._frame_at
            frame = self._frame
            last = self._last_trigger
        return {"address": self.address,
                "connected": status["connected"],
                "code": status["code"], "error": status["error"],
                "passphrase_from": status["passphrase"],      # where it came from, never the value
                "attempt": status["attempt"],
                "frame_age_ms": None if at is None else int((self.clock() - at) * 1000),
                "game_state": _short(types_pb2.GameState.Name(frame.game.state), "GAME_STATE_") if frame else None,
                "last_trigger": last}

    # ---- actions ---------------------------------------------------------------------------
    def actions(self, fresh=False):
        """[{name, category, holdable}] the game accepts now. Cached for ACTIONS_TTL."""
        now = self.clock()
        if not fresh and self._actions is not None and now - self._actions_at < ACTIONS_TTL:
            return self._actions
        md = self._metadata()
        if md is None:
            raise RuntimeError("No passphrase")
        r = self._stub().ListTriggerableActions(api_pb2.ListTriggerableActionsRequest(), metadata=md, timeout=3)
        acts = [{"name": a.action_name, "category": a.category, "holdable": a.holdable} for a in r.actions]
        self._actions, self._actions_at = acts, now
        return acts

    def trigger(self, name, hold_ms=0):
        """Press one game action (or hold it). Only a listed action is sent.
        Returns {ok, status, message}; status is the game's word, e.g. ok, rate_limited, filtered."""
        name = str(name)
        hold_ms = int(hold_ms or 0)
        if hold_ms < 0 or hold_ms > MAX_HOLD_MS:
            return {"ok": False, "status": "bad_hold", "message": "hold_ms must be 0..%d" % MAX_HOLD_MS}
        try:
            known = {a["name"]: a for a in self.actions()}
        except Exception as e:
            return {"ok": False, "status": "unavailable", "message": _explain_exc(e)}
        if name not in known:
            return {"ok": False, "status": "unknown_action", "message": "The game doesn't offer %s now" % name}
        if hold_ms and not known[name]["holdable"]:
            return {"ok": False, "status": "hold_not_allowed", "message": "%s can't be held" % name}
        req = api_pb2.TriggerGameActionRequest(action_name=name)
        if hold_ms:
            req.hold_ms = hold_ms
        try:
            r = self._stub().TriggerGameAction(req, metadata=self._metadata(), timeout=3)
            status = _short(api_pb2.TriggerGameActionStatus.Name(r.status), "TRIGGER_GAME_ACTION_STATUS_")
            out = {"ok": status == "ok", "status": status, "message": r.message}
        except grpc.RpcError as e:
            code = e.code().name if e.code() else "UNKNOWN"
            out = {"ok": False, "status": code.lower(), "message": _explain(code, e)}
        with self._lock:
            self._last_trigger = {"name": name, "status": out["status"], "t": int(self.clock() * 1000)}
        return out


def _event_name(n):
    return _short(types_pb2.GameEvent.GameEventType.Name(n), "GAME_EVENT_TYPE_")


def _backoff(attempt):
    # cap the exponent: hours of retries (game closed) reach attempt 1025, and 2**1024 overflows a float
    base = min(BACKOFF_MIN * 2 ** min(max(attempt - 1, 0), 16), BACKOFF_MAX)
    return base * (1 + JITTER * (2 * random.random() - 1))


def _explain(code, e=None):
    return {
        "UNAVAILABLE": "Game not reachable on the telemetry port: is Star Citizen running with Game Telemetry on?",
        "UNAUTHENTICATED": "The game refused the passphrase (regenerated?)",
        "RESOURCE_EXHAUSTED": "Too many wrong passphrases; the game is waiting a second",
        "DEADLINE_EXCEEDED": "The game didn't answer in time",
    }.get(code, (e.details() if e is not None and hasattr(e, "details") else None) or code)


def _explain_exc(e):
    if isinstance(e, grpc.RpcError) and e.code():
        return _explain(e.code().name, e)
    return str(e)
