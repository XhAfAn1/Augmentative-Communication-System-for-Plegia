#!/usr/bin/env python3
"""
session_logger.py
=================
Benchmark session logging on the tracker side (result analysis/BENCHMARK_SESSION_PLAN.md).
The AAC app creates the session folder and calls POST /benchmark/start {dir}; until /benchmark/stop this writes:

  gaze.csv     one row per gaze-engine frame (~30/s): calibrated gaze before / after the local auto re-centre
               correction, final cursor, pupils, confidences, fusion mode, mouse on/off
  status.csv   once per second: camera fps, detection fps and latency per eye, tracker CPU % and RAM
  input.csv    every Space press, left/right mouse button press anywhere in Windows (polled 100x/s, no hooks), and
               every EMG click / long squeeze / ignored twitch (from the EMG sensor, exact time)
  emg.csv      written by emg_sensor.py into the same folder while the session runs (emg_meta.json at the end)
  tracker_meta.json   settings at the start, clock, calibrations / eye recordings made during the session
  calibration/<name>  copies of every calibration saved during the session

Time in every file = wall clock (time.time(), seconds), the same clock the app writes in events.jsonl.
Files are flushed once per second, so a power cut loses at most ~1 s. Nothing here runs when no session is active.
"""

import os
import json
import time
import ctypes
import shutil
import threading
from typing import Any, Dict, Optional

_THIS_DIR = os.path.dirname(os.path.abspath(__file__))
CALIB_DIR = os.path.join(_THIS_DIR, "data", "calibrations")
REC_DIR = os.path.join(_THIS_DIR, "recordings")
FLUSH_S = 1.0
INPUT_POLL_S = 0.01
VK = {"space": 0x20, "left": 0x01, "right": 0x02}


def _f(v, nd=1):
    return "" if v is None else f"{float(v):.{nd}f}"


class _ProcStats:
    """CPU % (of the whole machine) and working-set RAM of this process, via kernel32 / psapi (no extra package)."""

    class _FT(ctypes.Structure):
        _fields_ = [("lo", ctypes.c_uint32), ("hi", ctypes.c_uint32)]

    class _PMC(ctypes.Structure):
        _fields_ = [("cb", ctypes.c_uint32), ("PageFaultCount", ctypes.c_uint32),
                    ("PeakWorkingSetSize", ctypes.c_size_t), ("WorkingSetSize", ctypes.c_size_t),
                    ("QuotaPeakPagedPoolUsage", ctypes.c_size_t), ("QuotaPagedPoolUsage", ctypes.c_size_t),
                    ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t), ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
                    ("PagefileUsage", ctypes.c_size_t), ("PeakPagefileUsage", ctypes.c_size_t)]

    def __init__(self):
        self.ncpu = os.cpu_count() or 1
        self._last = None
        self._h = None
        try:
            k = ctypes.windll.kernel32
            k.GetCurrentProcess.restype = ctypes.c_void_p        # pseudo-handle -1: must stay 64-bit
            k.GetProcessTimes.argtypes = [ctypes.c_void_p] + [ctypes.c_void_p] * 4
            ctypes.windll.psapi.GetProcessMemoryInfo.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32]
            self._h = k.GetCurrentProcess()
        except Exception:
            pass

    def _cpu_s(self) -> Optional[float]:
        try:
            k = ctypes.windll.kernel32
            c, e, kt, ut = self._FT(), self._FT(), self._FT(), self._FT()
            if not k.GetProcessTimes(self._h, ctypes.byref(c), ctypes.byref(e),
                                     ctypes.byref(kt), ctypes.byref(ut)):
                return None
            return (((kt.hi << 32) | kt.lo) + ((ut.hi << 32) | ut.lo)) / 1e7
        except Exception:
            return None

    def sample(self):
        now, cpu = time.perf_counter(), self._cpu_s()
        pct = None
        if cpu is not None and self._last is not None and now > self._last[0]:
            pct = 100.0 * (cpu - self._last[1]) / (now - self._last[0]) / self.ncpu
        if cpu is not None:
            self._last = (now, cpu)
        ram = None
        try:
            pmc = self._PMC()
            pmc.cb = ctypes.sizeof(pmc)
            if ctypes.windll.psapi.GetProcessMemoryInfo(self._h,
                                                        ctypes.byref(pmc), pmc.cb):
                ram = pmc.WorkingSetSize / 1e6
        except Exception:
            pass
        return pct, ram


class SessionLogger:
    def __init__(self, controller, engine, emg, activity=lambda: None):
        self.controller, self.engine, self.emg, self.activity = controller, engine, emg, activity
        self._lock = threading.Lock()
        self.active = False
        self.dir = ""
        self.started = 0.0
        self.gaze_rows = 0
        self._gaze = self._status = self._input = None
        self._flush_t = 0.0
        self._threads = []
        self._prev_record = None

    # ------------------------------------------------------------------ start / stop (HTTP / Tk thread)
    def start(self, folder: str, app_time: Optional[float] = None) -> Dict[str, Any]:
        if self.active:
            self.stop()
        os.makedirs(folder, exist_ok=True)
        self.dir = folder
        self.started = time.time()
        self.gaze_rows = 0
        op = lambda n: open(os.path.join(folder, n), "a", encoding="utf-8", newline="")
        new = lambda n: not os.path.exists(os.path.join(folder, n))     # a resumed session appends
        hdr = {"gaze.csv": "t,seq_l,seq_r,gaze_x,gaze_y,corr_x,corr_y,cursor_x,cursor_y,mouse_on,mode,"
                           "pupil_lx,pupil_ly,pupil_rx,pupil_ry,conf_l,conf_r\n",
               "status.csv": "t,cam_fps_l,cam_fps_r,det_fps_l,det_fps_r,det_ms_l,det_ms_r,gaze_fps,cpu_pct,ram_mb,"
                             "activity,emg_state\n",
               "input.csv": "t,event,x,y\n"}
        files = {}
        for n, h in hdr.items():
            write_hdr = new(n)
            files[n] = op(n)
            if write_hdr:
                files[n].write(h)
        with self._lock:
            self._gaze, self._status, self._input = files["gaze.csv"], files["status.csv"], files["input.csv"]
            self.active = True
        cfg = self.controller.cfg
        self._prev_record = bool(cfg.get("record_calibration", False))
        self.controller.set_mouse_settings(record_calibration=True)          # eye video of every calibration
        self.emg.event_hook = self.input_event
        self.emg.session_dir = folder
        self._write_meta({"started": self.started, "app_time": app_time,
                          "settings": {k: v for k, v in cfg.items() if not isinstance(v, (bytes, bytearray))}})
        self._threads = [threading.Thread(target=self._status_loop, daemon=True, name="SessionStatus"),
                         threading.Thread(target=self._input_loop, daemon=True, name="SessionInput")]
        for t in self._threads:
            t.start()
        print(f"[Session] logging -> {folder}", flush=True)
        return {"ok": True, "tracker_time": time.time(), "dir": folder}

    def stop(self) -> Dict[str, Any]:
        if not self.active:
            return {"ok": True, "active": False}
        with self._lock:
            self.active = False
            files = (self._gaze, self._status, self._input)
            self._gaze = self._status = self._input = None
        for t in self._threads:
            t.join(timeout=1.0)
        self._threads = []
        for f in files:
            try:
                f.close()
            except Exception:
                pass
        self.emg.event_hook = None
        self.emg.session_dir = None                    # the EMG thread closes emg.csv with its next value
        if self._prev_record is not None:
            self.controller.set_mouse_settings(record_calibration=self._prev_record)
        copied, recs = self._collect()
        self._write_meta({"stopped": time.time(), "gaze_rows": self.gaze_rows,
                          "calibrations": copied, "recordings": recs})
        print(f"[Session] stopped: {self.gaze_rows} gaze rows, calibrations {copied}, recordings {recs}", flush=True)
        return {"ok": True, "gaze_rows": self.gaze_rows, "calibrations": copied, "recordings": recs}

    def info(self) -> Dict[str, Any]:
        return {"active": self.active, "dir": self.dir, "gaze_rows": self.gaze_rows}

    def _write_meta(self, update: Dict[str, Any]):
        p = os.path.join(self.dir, "tracker_meta.json")
        try:
            d = {}
            if os.path.exists(p):
                with open(p, "r", encoding="utf-8") as f:
                    d = json.load(f)
            d.update(update)
            with open(p, "w", encoding="utf-8") as f:
                json.dump(d, f, indent=2, default=str)
        except Exception as e:
            print(f"[Session] meta not written: {e}", flush=True)

    def _collect(self):
        """Calibrations and eye recordings made since the session started (folder names start with the time)."""
        since = time.strftime("%Y%m%d_%H%M%S", time.localtime(self.started - 1))
        copied, recs = [], []
        try:
            for n in sorted(os.listdir(CALIB_DIR)):
                if n[:15] >= since:
                    src, dst = os.path.join(CALIB_DIR, n), os.path.join(self.dir, "calibration", n)
                    os.makedirs(os.path.dirname(dst), exist_ok=True)
                    if os.path.isdir(src):
                        shutil.copytree(src, dst, dirs_exist_ok=True)
                    else:
                        shutil.copy2(src, dst)
                    copied.append(n)
        except Exception as e:
            print(f"[Session] copying calibrations failed: {e}", flush=True)
        try:
            recs = [n for n in sorted(os.listdir(REC_DIR)) if n[:15] >= since and not n.endswith("_emg")]
        except Exception:
            pass
        return copied, recs

    # ------------------------------------------------------------------ writers (any thread)
    def gaze(self, seq_l, seq_r, gaze, corr, cursor, mouse_on, mode, lp, rp, lc, rc):
        """Gaze engine thread, once per frame."""
        if not self.active:
            return
        g = gaze or (None, None)
        c = corr or (None, None)
        k = cursor or (None, None)
        lp = lp or (None, None)
        rp = rp or (None, None)
        line = (f"{time.time():.3f},{seq_l},{seq_r},{_f(g[0])},{_f(g[1])},{_f(c[0])},{_f(c[1])},"
                f"{'' if k[0] is None else int(k[0])},{'' if k[1] is None else int(k[1])},{int(bool(mouse_on))},"
                f"{str(mode).replace(',', ' ')},{_f(lp[0], 2)},{_f(lp[1], 2)},{_f(rp[0], 2)},{_f(rp[1], 2)},"
                f"{_f(lc, 3)},{_f(rc, 3)}\n")
        with self._lock:
            if self._gaze is None:
                return
            self._gaze.write(line)
            self.gaze_rows += 1
            now = time.perf_counter()
            if now - self._flush_t >= FLUSH_S:
                self._flush_t = now
                for f in (self._gaze, self._input):
                    f.flush()

    def input_event(self, event: str, t: Optional[float] = None, x=None, y=None):
        if not self.active:
            return
        with self._lock:
            if self._input is not None:
                self._input.write(f"{(t or time.time()):.3f},{event},{'' if x is None else x},{'' if y is None else y}\n")

    def _input_loop(self):
        u = ctypes.windll.user32

        class _PT(ctypes.Structure):
            _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]
        last = {k: False for k in VK}
        pt = _PT()
        while self.active:
            for name, code in VK.items():
                down = bool(u.GetAsyncKeyState(code) & 0x8000)
                if down != last[name]:
                    last[name] = down
                    x = y = None
                    if u.GetCursorPos(ctypes.byref(pt)):
                        x, y = pt.x, pt.y
                    self.input_event(f"{name}_{'down' if down else 'up'}", x=x, y=y)
            time.sleep(INPUT_POLL_S)

    def _status_loop(self):
        ps = _ProcStats()
        ps.sample()
        while self.active:
            time.sleep(1.0)
            if not self.active:
                break
            try:
                st = self.controller.get_status()
                tel = self.engine.get_telemetry()
                cpu, ram = ps.sample()
                L, R = st.get("left", {}), st.get("right", {})
                line = (f"{time.time():.3f},{_f(L.get('fps'))},{_f(R.get('fps'))},{_f(L.get('det_fps'))},"
                        f"{_f(R.get('det_fps'))},{_f(L.get('latency_ms'), 2)},{_f(R.get('latency_ms'), 2)},"
                        f"{_f(tel.get('fps'))},{_f(cpu)},{_f(ram)},{self.activity() or ''},"
                        f"{self.emg.conn}\n")
                with self._lock:
                    if self._status is not None:
                        self._status.write(line)
                        self._status.flush()
            except Exception as e:
                print(f"[Session] status row failed: {e}", flush=True)
