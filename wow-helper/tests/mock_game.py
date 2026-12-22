"""A stand-in for Star Citizen's telemetry service, for testing without the game.

Same gRPC service and rules as the game (SDK 5.0.0 docs): the Bearer passphrase on every call,
UNAUTHENTICATED on a wrong one, frames every --interval ms, ListTriggerableActions, and
TriggerGameAction with the 200 ms rate limit, holdable check and FILTERED while the menu is open.
Actions change the fake ship (gear, lights, power, QT, modes, countermeasures) so the page's lit
buttons can be seen. It also sends weapons, countermeasures, boost and a tracked contract, and with
--demo it runs a 40 s combat cycle (missile warning, hits, a shield face down, low oxygen, downed)
so the page's alert flashes can be seen. Tests set the same Ship fields directly instead.

  python3 tests/mock_game.py --port 2942 --passphrase test123 [--actions-off] [--menu] [--demo]
"""
import argparse
import math
import os
import sys
import threading
import time
from concurrent import futures

import grpc

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from sctelemetry._pb import api_pb2, api_pb2_grpc, types_pb2 as T  # noqa: E402

ACTIONS = [
    ("v_lights", "lights_controller", False), ("v_flightready", "spaceship_general", False),
    ("v_toggle_landing_system", "spaceship_movement", False), ("v_vtol_toggle", "spaceship_movement", False),
    ("v_power_toggle", "spaceship_power", False), ("v_power_toggle_shields", "spaceship_power", False),
    ("v_power_toggle_thrusters", "spaceship_power", False), ("v_power_toggle_weapons", "spaceship_power", False),
    ("v_master_mode_cycle", "spaceship_movement", False), ("v_toggle_qdrive_engagement", "spaceship_quantum", False),
    ("v_atc_request", "spaceship_movement", False), ("v_toggle_docking_request", "spaceship_docking", False),
    ("v_toggle_all_doors", "seat_general", False), ("v_toggle_all_doorlocks", "seat_general", False),
    ("v_ifcs_speed_limiter_toggle", "spaceship_movement", False),
    ("v_ifcs_vector_decoupling_toggle", "spaceship_movement", False),
    ("v_ifcs_toggle_gforce_safety", "spaceship_movement", False),
    ("v_set_guns_mode", "seat_general", False), ("v_set_mining_mode", "seat_general", False),
    ("v_set_salvage_mode", "seat_general", False), ("v_set_scan_mode", "seat_general", False),
    ("v_set_quantum_mode", "seat_general", False), ("v_invoke_ping", "spaceship_radar", True),
    ("v_weapon_countermeasure_decoy_launch", "spaceship_weapons", False),
    ("v_weapon_countermeasure_noise_launch", "spaceship_weapons", False),
    ("v_weapon_cycle_preset_fwd", "spaceship_weapons", False), ("v_eject", "seat_general", False),
    ("mobiglas", "player", False), ("v_starmap", "player", False), ("toggleEquipHelmet", "player", False),
    ("toggle_flashlight", "player", False), ("visor_wipe", "player", False), ("emote_wave", "player_emotes", False),
]
OPMODE = {"v_set_guns_mode": T.ACTOR_OPERATOR_MODE_COMBAT, "v_set_mining_mode": T.ACTOR_OPERATOR_MODE_MINING,
          "v_set_salvage_mode": T.ACTOR_OPERATOR_MODE_SALVAGE, "v_set_scan_mode": T.ACTOR_OPERATOR_MODE_SCANNING,
          "v_set_quantum_mode": T.ACTOR_OPERATOR_MODE_QUANTUM_NAVIGATION}


class Ship:
    def __init__(self):
        self.lock = threading.Lock()
        self.gear_down, self.lights, self.power, self.shields, self.thr, self.wpn = True, False, True, True, True, True
        self.doors_open, self.locked, self.nav, self.qt, self.qt_t = False, False, False, False, 0.0
        self.limiter, self.decoupled, self.gsafe, self.flightready = True, False, True, True
        self.menu, self.op = False, T.ACTOR_OPERATOR_MODE_FLIGHT
        self.revision = 1
        self.decoys, self.noise, self.preset = 24, 12, 0
        # alert inputs; --demo drives them from the clock, tests set them directly
        self.demo = False
        self.misl, self.hit, self.face_down, self.o2, self.downed = False, False, False, 98.0, False
        self.objective, self.tracking = 0, True
        self.t0 = time.time()
        self.events = []
        self.last = {}


class Service(api_pb2_grpc.GameTelemetryServiceServicer):
    def __init__(self, ship, passphrase, interval_ms, actions_on):
        self.s, self.pp, self.iv, self.on = ship, passphrase, interval_ms / 1000.0, actions_on

    def _auth(self, ctx):
        md = dict(ctx.invocation_metadata())
        if md.get("authorization") != "Bearer " + self.pp:
            ctx.abort(grpc.StatusCode.UNAUTHENTICATED, "missing or wrong passphrase")

    def TelemetryStream(self, req, ctx):
        self._auth(ctx)
        seq, sent_rev = 0, None
        self.s.events.append(T.GameEvent.GAME_EVENT_TYPE_ACTOR_ENTER_SEAT)
        while ctx.is_active():
            seq += 1
            yield self.frame(seq, sent_rev != self.s.revision)
            sent_rev = self.s.revision
            time.sleep(self.iv)

    def frame(self, seq, contract_details):
        s, t = self.s, time.time() - self.s.t0
        with s.lock:
            if s.demo:
                c = t % 40
                s.misl, s.hit, s.face_down = 10 <= c < 16, 13 <= c < 15, 14 <= c < 22
                s.o2 = 15.0 if 24 <= c < 30 else 98.0
                if 32 <= c < 32.1 and not s.downed:
                    s.events.append(T.GameEvent.GAME_EVENT_TYPE_ACTOR_DOWNED)
                s.downed = 32 <= c < 33
            f = api_pb2.TelemetryStreamResponse()
            f.header.sequence = seq
            f.header.game_time_unix_ms = int(time.time() * 1000)
            f.game.state = T.GAME_STATE_IN_GAME
            f.game.menu_open = s.menu
            f.game.game_mode = "SC_Default"
            vs = f.vehicle.state
            vs.type = T.VEHICLE_TYPE_SPACESHIP
            vs.name, vs.class_name, vs.manufacturer = "Cutlass Black", "DRAK_Cutlass_Black", "Drake Interplanetary"
            vs.lights_enabled = s.lights
            vs.health = 0.92
            fl = vs.flight
            fl.state.is_landed = s.gear_down and not s.qt
            fl.state.gear = T.VEHICLE_COMPONENT_DEPLOYMENT_STATE_DEPLOYED if s.gear_down else T.VEHICLE_COMPONENT_DEPLOYMENT_STATE_RETRACTED
            D = T.VehicleDoorState
            vs.doors.open_state = D.DOOR_OPEN_STATE_OPENED if s.doors_open else D.DOOR_OPEN_STATE_CLOSED
            vs.doors.lock_state = D.DOOR_LOCK_STATE_LOCKED if s.locked else D.DOOR_LOCK_STATE_UNLOCKED
            se = fl.settings
            for av, on in ((se.ifcs_coupled, not s.decoupled), (se.ifcs_speed_limiter, s.limiter),
                           (se.ifcs_g_safe, s.gsafe), (se.ifcs_core, True), (se.ifcs_stability, True)):
                av.enabled, av.active = True, on
            ins = fl.instruments
            ins.speed = 0.0 if s.gear_down else 180 + 40 * math.sin(t / 3)
            ins.hydrogen_fuel = 0.74
            ins.quantum_fuel = 0.58
            ins.altitude = 1200 + 300 * math.sin(t / 7)
            ins.radar_altitude = max(0.0, 400 + 300 * math.sin(t / 5))
            ins.vertical_speed_indicator = 30 * math.cos(t / 5)
            ins.heading = (t * 6) % 360
            ins.atmospheric_density = 0.9
            ins.g_meter.current, ins.g_meter.max = 1.0 + 0.4 * math.sin(t), 6.0
            p = vs.power
            p.powerplants = p.engines = p.coolers = p.life_support = p.gravity_generators = p.sensors = s.power
            p.shield_generators = p.shield_emitters = s.power and s.shields
            p.weapons = s.power and s.wpn
            sh = vs.shields
            sh.level = (0.8 + 0.2 * math.sin(t / 4)) if p.shield_generators else 0.0
            sh.faces.extend([0.0 if s.face_down else sh.level, sh.level * 0.9, sh.level * 0.7, sh.level])
            if s.face_down:
                sh.level = sum(sh.faces) / 4
            b = ins.boost
            b.engaged = not s.gear_down and math.sin(t / 2) > 0.8
            b.output = 1.0 if b.engaged else 0.0
            b.reserves = 0.5 + 0.5 * math.cos(t / 9)
            b.critical = b.reserves < 0.1
            mm = vs.master_mode
            mm.mode = T.VEHICLE_MASTER_MODE_NAVIGATION if s.nav else T.VEHICLE_MASTER_MODE_SCM
            mm.spooled = True
            an = vs.annunciators
            an.pwr = T.VehicleAnnunciator.ANNUNCIATOR_STATE_NOMINAL if s.power else T.VehicleAnnunciator.ANNUNCIATOR_STATE_OFF
            an.shld = an.pwr if s.shields else T.VehicleAnnunciator.ANNUNCIATOR_STATE_OFF
            an.prox = T.VehicleAnnunciator.ANNUNCIATOR_STATE_MINOR_FLASHING if ins.radar_altitude < 150 and not s.gear_down else T.VehicleAnnunciator.ANNUNCIATOR_STATE_NOMINAL
            A = T.VehicleAnnunciator
            nom = A.ANNUNCIATOR_STATE_NOMINAL if s.power else A.ANNUNCIATOR_STATE_OFF
            an.wpn = nom if s.wpn else A.ANNUNCIATOR_STATE_OFF
            an.thr = nom if s.thr else A.ANNUNCIATOR_STATE_OFF
            an.cool = an.radr = an.qdrv = nom
            if s.face_down:
                an.shld = A.ANNUNCIATOR_STATE_MINOR_ON
            an.misl = A.ANNUNCIATOR_STATE_MAJOR_FLASHING if s.misl else nom
            an.hit = A.ANNUNCIATOR_STATE_MAJOR_ON if s.hit else nom
            w = f.weapons
            w.preset_index = s.preset
            w.preset_name = ("All Weapons", "Guns", "Missiles")[s.preset % 3]
            w.settings.staggered_fire, w.settings.gimbals_locked = False, False
            for i, wn in enumerate(("CF-337 Panther Repeater", "CF-337 Panther Repeater",
                                    "M5A Laser Cannon", "M5A Laser Cannon")):
                ws = w.weapons.add()
                ws.name, ws.is_powered = wn, s.power and s.wpn
                ws.ready_to_fire = ws.is_powered and not s.gear_down
                ws.contained_in_preset = s.preset % 3 == 0 or (s.preset % 3 == 1 and i < 4)
            for ct, n in ((T.Countermeasures.COUNTERMEASURE_TYPE_DECOY, s.decoys),
                          (T.Countermeasures.COUNTERMEASURE_TYPE_NOISE, s.noise)):
                cm = w.countermeasures.add(); cm.type, cm.amount = ct, n
            if s.qt:
                q = vs.quantum_travel
                el = time.time() - s.qt_t
                q.state = T.QUANTUM_TRAVEL_STATE_TRAVELING if el > 4 else T.QUANTUM_TRAVEL_STATE_ALIGNING
                q.spool_ratio = min(1.0, el / 4)
                q.calibration_ratio = min(1.0, el / 3)
                q.destination.id, q.destination.display_name = "ArcCorp", "ArcCorp"
                q.eta_seconds = max(0.0, 60 - el)
                q.remaining_distance_m = max(0.0, 9.1e9 * (1 - el / 60))
            a = f.actor
            a.vitals.health.current, a.vitals.health.max = 92, 100
            a.vitals.oxygen.current, a.vitals.oxygen.max = s.o2, 100
            a.vitals.hunger.current, a.vitals.hunger.max = 61, 100
            a.vitals.thirst.current, a.vitals.thirst.max = 44, 100
            a.vitals.body_temperature.current, a.vitals.body_temperature.max = 36.8, 42
            a.vitals.heart_rate = 72 + 6 * math.sin(t)
            st = a.state
            st.locomotion, st.crew_role, st.operator_mode = T.ACTOR_LOCOMOTION_STATE_SEATED, T.ACTOR_CREW_ROLE_PILOT, s.op
            st.seat_name, st.uec_balance, st.crime_stat, st.player_name = "Pilot", 1234567, 0, "Ryi"
            for i, (pid, name) in enumerate((("stanton", "Stanton"), ("hurston", "Hurston"), ("lorville", "Lorville"))):
                h = st.location.hierarchy.add(); h.id, h.display_name = pid, name
            st.location.jurisdiction.id, st.location.jurisdiction.display_name = "hurston_dynamics", "Hurston Dynamics"
            st.location.armistice_zone = s.gear_down
            if s.tracking:
                st.tracked_contract.revision = s.revision
            if s.tracking and contract_details:
                d = st.tracked_contract.details
                d.contract_id, d.title, d.giver_name = "c-1", "Deliver cargo to Area18", "Covalex"
                d.current_objective.text = ("Pick up 4 SCU at Lorville", "Deliver 4 SCU to Area18",
                                            "Return to Covalex")[s.objective % 3]
                d.objectives_completed, d.objectives_total = 1 + s.objective % 3, 3
                d.ends_at_unix_ms = int((s.t0 + 3600) * 1000)
            a.environment.external_temperature, a.environment.breathable_atmosphere = 21.0, True
            a.environment.ambient_radiation_rate = 0.02
            if s.downed:
                a.vitals.health.current = 8
            while s.events:
                f.events.events.add().type = s.events.pop(0)
            return f

    def ListTriggerableActions(self, req, ctx):
        self._auth(ctx)
        r = api_pb2.ListTriggerableActionsResponse()
        for n, c, h in ACTIONS:
            a = r.actions.add(); a.action_name, a.category, a.holdable = n, c, h
        return r

    def TriggerGameAction(self, req, ctx):
        self._auth(ctx)
        S, s, n = api_pb2, self.s, req.action_name
        R = lambda st, m="": api_pb2.TriggerGameActionResponse(status=st, message=m)  # noqa: E731
        if not self.on:
            return R(S.TRIGGER_GAME_ACTION_STATUS_FAILED, "trigger actions are disabled")
        acts = {a[0]: a for a in ACTIONS}
        if n not in acts:
            return R(S.TRIGGER_GAME_ACTION_STATUS_UNKNOWN_ACTION)
        if req.HasField("hold_ms") and req.hold_ms and not acts[n][2]:
            return R(S.TRIGGER_GAME_ACTION_STATUS_HOLD_NOT_ALLOWED)
        now = time.time()
        with s.lock:
            if now - s.last.get(n, 0) < 0.2:
                return R(S.TRIGGER_GAME_ACTION_STATUS_RATE_LIMITED)
            s.last[n] = now
            if s.menu:
                return R(S.TRIGGER_GAME_ACTION_STATUS_FILTERED, "menu open")
            if n == "v_toggle_landing_system": s.gear_down = not s.gear_down
            elif n == "v_lights": s.lights = not s.lights
            elif n == "v_power_toggle": s.power = not s.power
            elif n == "v_power_toggle_shields": s.shields = not s.shields
            elif n == "v_power_toggle_thrusters": s.thr = not s.thr
            elif n == "v_power_toggle_weapons": s.wpn = not s.wpn
            elif n == "v_master_mode_cycle": s.nav = not s.nav
            elif n == "v_toggle_qdrive_engagement": s.qt, s.qt_t = (not s.qt), now
            elif n == "v_toggle_all_doors": s.doors_open = not s.doors_open
            elif n == "v_toggle_all_doorlocks": s.locked = not s.locked
            elif n == "v_ifcs_speed_limiter_toggle": s.limiter = not s.limiter
            elif n == "v_ifcs_vector_decoupling_toggle": s.decoupled = not s.decoupled
            elif n == "v_ifcs_toggle_gforce_safety": s.gsafe = not s.gsafe
            elif n == "v_flightready": s.flightready = not s.flightready
            elif n in OPMODE: s.op = OPMODE[n]
            elif n == "v_weapon_countermeasure_decoy_launch": s.decoys = max(0, s.decoys - 1)
            elif n == "v_weapon_countermeasure_noise_launch": s.noise = max(0, s.noise - 1)
            elif n == "v_weapon_cycle_preset_fwd": s.preset += 1
        return R(S.TRIGGER_GAME_ACTION_STATUS_OK)


def serve(port=2942, passphrase="test123", interval_ms=50, actions_on=True, menu=False, bind="127.0.0.1",
          demo=False):
    ship = Ship(); ship.menu = menu; ship.demo = demo
    server = grpc.server(futures.ThreadPoolExecutor(max_workers=16))
    api_pb2_grpc.add_GameTelemetryServiceServicer_to_server(Service(ship, passphrase, interval_ms, actions_on), server)
    port = server.add_insecure_port("%s:%d" % (bind, port))
    server.start()
    return server, port, ship


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=2942)
    ap.add_argument("--passphrase", default="test123")
    ap.add_argument("--interval", type=int, default=50)
    ap.add_argument("--actions-off", action="store_true")
    ap.add_argument("--menu", action="store_true")
    ap.add_argument("--demo", action="store_true", help="cycle missile, hit, shield, oxygen and downed alerts")
    a = ap.parse_args()
    srv, port, _ = serve(a.port, a.passphrase, a.interval, not a.actions_off, a.menu, demo=a.demo)
    print("mock game telemetry on 127.0.0.1:%d" % port, flush=True)
    srv.wait_for_termination()
