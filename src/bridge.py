#!/usr/bin/python3
# -*- coding: utf-8 -*-
"""DSH bridge v2: multi-session state + approvals.

与 TYPINCAT 完全解耦；鉴权内联于 dsh_auth.py，无外部脚本依赖。
"""
import argparse
import fcntl
import glob
import importlib.util
import json
import os
import plistlib
import signal
import subprocess
import sys
import tempfile
import time
import threading
import traceback
import urllib.error
import urllib.request
import uuid

# 路径全部由环境变量 DSH_OVERLAY_HOME 决定（install.py 会设置）；
# 默认值不再绑定敲敲猫的 Application Support 目录，做到与 TYPINCAT 完全解耦。
HOME = os.path.expanduser("~")
BASE = os.environ.get("DSH_OVERLAY_HOME") or os.path.join(
    HOME, "Library/Application Support/dsh-session-overlay")
STATE_FILE = os.path.join(BASE, "state.json")
ACTION_FILE = os.path.join(BASE, "action.json")
ACTION_RESULT = os.path.join(BASE, "action-result.json")
LOG_FILE = os.path.join(BASE, "bridge.log")
LOCK_FILE = os.path.join(BASE, "bridge.lock")
LABEL = os.environ.get("DSH_OVERLAY_LABEL") or "com.local.dsh-session-overlay"
# 信号文件保留在数据目录内（与敲敲猫 claude-signal.txt 解耦）
SIGNAL_FILE = os.path.join(BASE, "claude-signal.txt")
PLIST_PATH = os.path.join(HOME, "Library/LaunchAgents", LABEL + ".plist")
PY = os.environ.get("DSH_OVERLAY_PY") or "/usr/bin/python3"
OVERLAY = os.path.join(BASE, "overlay")


def _find_zstd():
    """zstd 可能来自 PATH 或 Homebrew，运行时查找，不写死 /opt/homebrew。"""
    import shutil
    found = shutil.which("zstd")
    if found:
        return found
    for cand in ("/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"):
        if os.path.isfile(cand):
            return cand
    return None


ZSTD = _find_zstd()

# 内联鉴权（不再依赖 ~/bin/dsh-session-rename.py）
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dsh_auth  # noqa: E402

STALE_MS = 120000
POLL_SEC = 1.0
REFRESH_FLAG = os.path.join(BASE, "refresh.flag")
# 插件模式开关：client 心跳写时间戳；新鲜(<15s)时 bridge 让出采集/写state/读action。
# 容忍渲染进程忙时 400ms tick 的抖动，避免 bridge 抢写空状态覆盖插件会话。
PLUGIN_FLAG = os.path.join(BASE, "plugin-mode.flag")
PLUGIN_FLAG_STALE = 15
HOLDS = {"start": 0.0, "work": 1.5, "ask": 2.0, "done": 3.0, "fail": 1.0, "end": 5.0}

_HELPERS = None
PENDING_A = {}                 # UI A: approval/asked keyed by id
RECENT_DECIDED_A = {}          # id -> (timestamp, entry) short display after decision
PENDING_B = {}                 # UI B: ACP permission/request keyed by requestId
_ZSTD_CACHE = {}               # path -> {"offset": int, "partial": bytes}
_APPROVAL_LOCK = threading.Lock()
_SSE_THREAD = None
_SEEN = {}
_WORD = None
_CAND = None
_SINCE = 0.0
_LAST_SESSION = None
_LOCK_FH = None
_OVERLAY_PROC = None


def log(msg):
    line = "%s %s" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg)
    try:
        if os.path.getsize(LOG_FILE) > 1024 * 1024:
            with open(LOG_FILE, "rb") as fh:
                tail = fh.read()[-200000:]
            with open(LOG_FILE, "wb") as fh:
                fh.write(tail)
    except OSError:
        pass
    with open(LOG_FILE, "a", encoding="utf-8") as fh:
        fh.write(line + "\n")
    print(line)


def atomic_write(path, text):
    d = os.path.dirname(path)
    if d and not os.path.isdir(d):
        os.makedirs(d)
    fd, tmp = tempfile.mkstemp(dir=d or ".", prefix=".twl-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def plugin_active():
    """插件 client 是否仍在心跳（新鲜 flag）。"""
    try:
        age = time.time() - os.path.getmtime(PLUGIN_FLAG)
        return age < PLUGIN_FLAG_STALE
    except OSError:
        return False


def plugin_state_grace():
    """插件心跳刚断的宽限期内，不让它刚写好的非空状态被空采集覆盖。"""
    try:
        grace = PLUGIN_FLAG_STALE + 20
        flag_age = time.time() - os.path.getmtime(PLUGIN_FLAG)
        st = read_json(STATE_FILE) or {}
        st_age = time.time() - (st.get("writeTime") or 0) / 1000.0
        return flag_age < grace and st_age < grace and bool(st.get("sessions"))
    except (OSError, TypeError):
        return False


def read_json(path, default=None):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return default


def helpers():
    """鉴权已内联为 dsh_auth，直接返回。"""
    return dsh_auth


def rpc(method, args):
    h = helpers()
    port = h.detect_port()
    authority = "127.0.0.1:%d" % port
    body = json.dumps({
        "type": "client-request", "rpcId": str(uuid.uuid4()),
        "method": method, "payload": {"args": args},
    }).encode("utf-8")
    req = urllib.request.Request(
        "http://%s/api/%s" % (authority, method), data=body, method="POST",
        headers={"Content-Type": "application/json",
                 "Cookie": h.make_cookie(authority, h.read_secret())})
    try:
        with urllib.request.urlopen(req, timeout=8) as resp:
            return json.loads(resp.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as err:
        return {"result": {"ok": False, "error": {"code": "http/%d" % err.code,
                "message": err.read().decode("utf-8", "replace")[:300]}}}


def rpc_session_list():
    data = rpc("session/list", {"_request": {}})
    result = data.get("result") or {}
    if not result.get("ok"):
        raise RuntimeError("session/list: %s" % (result.get("error") or {}))
    h = helpers()
    return (result.get("value") or {}).get("items") or [], h.detect_port()


def rpc_answer(agent_id, call_id, answer):
    return rpc("userQuestions/answer",
               {"agentId": agent_id, "callId": call_id, "answer": answer})


def _questions_of(value):
    out = []
    for pq in ((value.get("userQuestions") or {}).get("active") or []):
        for item in (pq.get("questions") or []):
            options = [{"label": o.get("label", ""), "description": o.get("description", "")}
                       for o in (item.get("options") or [])][:6]
            out.append({
                "callId": pq.get("callId") or "", "state": pq.get("state") or "open",
                "id": item.get("id") or "", "question": item.get("question") or "",
                "header": item.get("header") or "", "detail": (item.get("detail") or "")[:400],
                "multiSelect": bool(item.get("multiSelect")), "options": options,
                "intent": item.get("intent") or None,
            })
    return out[:4]


def _session_entry(it, now):
    proj = it.get("projections") or {}
    v = proj.get("values") or {}
    q = _questions_of(v)
    model = ((v.get("modelSelection") or {}).get("lastUsed") or {}).get("model") or ""
    inbox = v.get("inbox") or {}
    error = bool(v.get("error") or v.get("lastError") or inbox.get("error"))
    running = bool(it.get("running"))
    if q:
        state = "waiting"
    elif error:
        state = "error"
    elif running:
        state = "running"
    else:
        state = "idle"
    return {
        "id": it.get("sessionId") or "",
        "title": v.get("title") or (os.path.basename(it.get("cwd") or "") or "untitled"),
        "model": model, "source": "dsh-rpc", "running": running, "state": state,
        "seq": proj.get("asOfSeq", 0),
        "tokens": (v.get("tokenUsage") or {}).get("outputTokens", 0),
        "cwd": it.get("cwd") or "", "updatedAt": it.get("updatedAt", 0),
        "questions": q, "error": error,
    }


def fallback_heartbeat():
    now = int(time.time() * 1000)
    best = None
    for path in glob.glob(os.path.join(HOME, ".codebuddy/sessions/*.json")):
        if path.endswith(".tmp"):
            continue
        hb = read_json(path)
        if not hb or not hb.get("sessionId"):
            continue
        last = hb.get("lastHeartbeat", 0)
        if now - last > STALE_MS:
            continue
        if best is None or last > best.get("lastHeartbeat", 0):
            best = hb
    if best is None:
        return None
    cwd = best.get("cwd") or ""
    return {
        "id": best["sessionId"], "title": os.path.basename(cwd) or "untitled",
        "model": "", "source": "heartbeat", "running": True, "state": "running",
        "seq": 0, "tokens": 0, "cwd": cwd, "updatedAt": best.get("lastHeartbeat", 0),
        "questions": [], "error": False,
    }


def _decode_zstd(data):
    if not ZSTD:
        return b""
    try:
        proc = subprocess.run([ZSTD, "-d", "-c"], input=data,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=15)
        return proc.stdout
    except (OSError, subprocess.SubprocessError):
        return b""


def _event_time(obj):
    t = obj.get("time") or 0
    return t / 1000.0 if t > 1e12 else (t or time.time())


def _apply_audit_event(obj):
    et = obj.get("type")
    data = obj.get("data") or {}
    ev_ts = _event_time(obj)
    if et == "approval/asked":
        rid = data.get("id")
        if rid and time.time() - ev_ts < 900:  # only asks from last 15 min
            PENDING_A[rid] = {
                "toolName": data.get("toolName") or "", "callId": data.get("callId") or "",
                "reason": data.get("reason") or "", "sessionId": obj.get("sessionId") or "",
                "since": ev_ts,
            }
    elif et == "approval/decided":
        rid = data.get("id")
        if rid:
            entry = PENDING_A.pop(rid, None)
            if entry and time.time() - ev_ts < 900:
                RECENT_DECIDED_A[rid] = (ev_ts, dict(entry))


def tail_approval_logs():
    """Incrementally decode appended zstd frames for approval/asked|decided events."""
    cutoff = time.time() - 86400
    logs = []
    for path in glob.glob(os.path.join(HOME, ".dsh/sessions/*/*/session.v4.jsonl.zstd")):
        try:
            if os.path.getmtime(path) >= cutoff:
                logs.append(path)
        except OSError:
            pass
    logs.sort(key=lambda x: os.path.getmtime(x), reverse=True)
    for path in logs[:24]:
        try:
            size = os.path.getsize(path)
        except OSError:
            continue
        cache = _ZSTD_CACHE.get(path)
        if cache is None:
            cache = {"offset": max(0, size - 131072), "partial": b""}
        with _APPROVAL_LOCK:
            _ZSTD_CACHE[path] = cache
        if cache["offset"] > size:
            cache["offset"] = 0
            cache["partial"] = b""
        if cache["offset"] == size and cache["offset"] > 0:
            continue
        try:
            with open(path, "rb") as fh:
                fh.seek(cache["offset"])
                chunk = fh.read()
        except OSError:
            continue
        data = cache["partial"] + chunk
        magic = b"\x28\xb5\x2f\xfd"
        parts = data.split(magic)
        # parts[0] is leading junk/partial from before first magic of this chunk
        frames = [magic + part for i, part in enumerate(parts) if i > 0]
        # Decode every frame candidate, including the LAST segment: a freshly
        # appended complete frame must be processed immediately, otherwise an
        # approval/asked stays invisible until the next event arrives.
        decoded = []
        bad_middle = False
        for i, candidate in enumerate(frames):
            out = _decode_zstd(candidate)
            if out:
                decoded.append(out)
            elif i < len(frames) - 1:
                bad_middle = True
                break
            else:
                cache["partial"] = candidate
        if not bad_middle:
            for out in decoded:
                for line in out.decode("utf-8", "replace").splitlines():
                    if not line.strip():
                        continue
                    try:
                        obj = json.loads(line)
                    except ValueError:
                        continue
                    _apply_audit_event(obj)
            cache["offset"] = size
        else:
            out = _decode_zstd(open(path, "rb").read())
            for line in out.decode("utf-8", "replace").splitlines():
                try:
                    obj = json.loads(line)
                except ValueError:
                    continue
                _apply_audit_event(obj)
            cache["offset"] = size
            cache["partial"] = b""
    # prune stale
    now = time.time()
    with _APPROVAL_LOCK:
        for rid in [k for k, v in PENDING_A.items() if now - v.get("since", 0) > 7200]:
            PENDING_A.pop(rid, None)


def _sse_cookie():
    h = helpers()
    port = h.detect_port()
    authority = "127.0.0.1:%d" % port
    return authority, h.make_cookie(authority, h.read_secret())


def _handle_acp_event(obj):
    et = obj.get("type")
    with _APPROVAL_LOCK:
        if et == "permission/request":
            rid = obj.get("requestId")
            if rid:
                PENDING_B[rid] = {
                    "requestId": rid, "sessionId": obj.get("sessionId") or "",
                    "toolName": obj.get("toolName") or "", "reason": obj.get("reason") or "",
                    "options": [{"optionId": o.get("optionId") or "", "name": o.get("name") or ""}
                                for o in (obj.get("options") or [])][:6],
                    "deadlineAt": obj.get("deadlineAt"), "since": time.time(),
                }
        elif et == "permission/resolved":
            rid = obj.get("requestId")
            if rid:
                PENDING_B.pop(rid, None)
        elif et == "permission/expired":
            # no requestId: drop entries older than now
            now = time.time()
            for k, v in list(PENDING_B.items()):
                dl = v.get("deadlineAt")
                if dl and dl <= now * 1000:
                    PENDING_B.pop(k, None)
        elif et == "permission/synced":
            live = set(obj.get("requestIds") or [])
            for k in list(PENDING_B):
                if k not in live:
                    PENDING_B.pop(k, None)


def sse_loop():
    while True:
        try:
            authority, cookie = _sse_cookie()
            req = urllib.request.Request("http://%s/api/acp/stream" % authority,
                                         headers={"Cookie": cookie, "Accept": "text/event-stream"})
            resp = urllib.request.urlopen(req, timeout=45)
            log("SSE 已连接 %s" % authority)
            buf = b""
            while True:
                chunk = resp.read(1)
                if not chunk:
                    break
                buf += chunk
                if buf.endswith(b"\n\n"):
                    for line in buf.decode("utf-8", "replace").splitlines():
                        if not line.startswith("data: "):
                            continue
                        try:
                            obj = json.loads(line[6:])
                        except ValueError:
                            continue
                        _handle_acp_event(obj)
                    buf = b""
        except Exception as exc:
            log("SSE 断开: %s" % str(exc)[:120])
        time.sleep(2)


def start_sse_thread():
    global _SSE_THREAD
    if _SSE_THREAD and _SSE_THREAD.is_alive():
        return
    _SSE_THREAD = threading.Thread(target=sse_loop, name="dsh-sse", daemon=True)
    _SSE_THREAD.start()


def snapshot_approvals():
    out = []
    now = time.time()
    with _APPROVAL_LOCK:
        for rid, v in PENDING_A.items():
            out.append({
                "key": "A:" + rid, "ui": "A", "answerVia": "keys", "answered": False,
                "sessionId": v.get("sessionId") or "", "toolName": v.get("toolName") or "",
                "reason": v.get("reason") or "", "displayReason": v.get("reason") or "",
                "callId": v.get("callId") or "", "options": [], "requestId": rid,
            })
        for rid, (ts, v) in RECENT_DECIDED_A.items():
            if now - ts < 12:
                out.append({
                    "key": "A:" + rid, "ui": "A", "answerVia": "keys", "answered": True,
                    "sessionId": v.get("sessionId") or "", "toolName": v.get("toolName") or "",
                    "reason": v.get("reason") or "", "displayReason": v.get("reason") or "",
                    "callId": v.get("callId") or "", "options": [], "requestId": rid,
                })
        for rid in [k for k, (ts, _) in RECENT_DECIDED_A.items() if now - ts >= 12]:
            RECENT_DECIDED_A.pop(rid, None)
        for rid, v in PENDING_B.items():
            out.append({
                "key": "B:" + rid, "ui": "B", "answerVia": "rpc",
                "sessionId": v.get("sessionId") or "", "toolName": v.get("toolName") or "",
                "reason": v.get("reason") or "", "displayReason": v.get("reason") or "",
                "callId": "", "options": v.get("options") or [], "requestId": rid,
                "deadlineAt": v.get("deadlineAt"),
            })
    return out[:8]


def rpc_acp(method, payload):
    h = helpers()
    port = h.detect_port()
    authority = "127.0.0.1:%d" % port
    body = json.dumps({"type": "client-request", "rpcId": str(uuid.uuid4()),
                       "method": method, "payload": payload}).encode("utf-8")
    req = urllib.request.Request("http://%s/acp/%s" % (authority, method), data=body,
                                 method="POST", headers={"Content-Type": "application/json",
                                 "Cookie": h.make_cookie(authority, h.read_secret())})
    try:
        with urllib.request.urlopen(req, timeout=8) as resp:
            return json.loads(resp.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as err:
        return {"result": {"ok": False, "error": {"code": "http/%d" % err.code,
                "message": err.read().decode("utf-8", "replace")[:300]}}}
    except Exception as exc:
        return {"result": {"ok": False, "error": {"code": "client", "message": str(exc)[:200]}}}


def collect():
    now = int(time.time() * 1000)
    items, port, source = [], None, "dsh-rpc"
    try:
        items, port = rpc_session_list()
    except Exception as exc:
        log("RPC 不可用，降级心跳: %s" % str(exc)[:150])
        source = "heartbeat"

    sessions = []
    if items:
        for it in items:
            if it.get("blank"):
                continue
            entry = _session_entry(it, now)
            if not entry["running"] and now - entry["updatedAt"] > STALE_MS:
                continue
            sessions.append(entry)
        # running first, then waiting, then most recent
        sessions.sort(key=lambda s: (s["running"], s["state"] == "waiting", s["updatedAt"]), reverse=True)
        sessions = sessions[:12]
        if not sessions:
            source = "idle"
    if not sessions:
        hb = fallback_heartbeat()
        if hb:
            sessions = [hb]
        else:
            source = "none"

    for s in sessions:
        sid = s["id"]
        rec = _SEEN.get(sid) or {"first": time.time(), "first_seq": s.get("seq", 0),
                                 "first_tokens": s.get("tokens", 0)}
        _SEEN[sid] = rec
        s["elapsed"] = max(0, int(time.time() - rec["first"]))
        s["seq_growth"] = max(0, s.get("seq", 0) - rec["first_seq"])
        s["token_growth"] = max(0, s.get("tokens", 0) - rec["first_tokens"])

    primary = sessions[0] if sessions else None
    # offline 表示「采集通道断连」而非「无会话」：overlay 仅在 DSH 进程存活时显示，
    # 采不到会话只代表空闲；真正的断连由插件 collect() 在拿不到 sessions 服务时上报。
    return {"source": source, "port": port, "sessions": sessions,
            "primary": primary, "offline": False, "approvals": snapshot_approvals()}


def decide_word(primary, approvals=None):
    global _LAST_SESSION
    if approvals:
        return "ask"
    if not primary:
        return "end"
    sid = primary["id"]
    is_new = (sid != _LAST_SESSION)
    _LAST_SESSION = sid
    if primary.get("questions"):
        return "ask"
    if primary.get("error"):
        return "fail"
    if is_new and primary.get("running"):
        return "start"
    if primary.get("running"):
        return "work"
    return "done"


def commit(data):
    global _WORD, _CAND, _SINCE
    primary = data.get("primary")
    word = decide_word(primary, data.get("approvals"))
    hold = HOLDS.get(word, 1.0)
    now = time.monotonic()
    emit = None
    if word != _CAND:
        _CAND, _SINCE = word, now
        if hold <= 0 and word != _WORD:
            emit = word
    if emit is None and now - _SINCE >= hold and word != _WORD:
        emit = word
    if emit:
        _WORD = word
        try:
            atomic_write(SIGNAL_FILE, "%s %d" % (word, int(time.time())))
        except OSError:
            pass
        log("signal -> %s  (session=%s)" % (word, (primary or {}).get("id")))

    out = read_json(STATE_FILE) or {}
    out.update(data)
    out["signal"] = _WORD or ""
    out["writeTime"] = int(time.time() * 1000)
    atomic_write(STATE_FILE, json.dumps(out, ensure_ascii=False, indent=2))
    return data


def handle_action():
    if not os.path.exists(ACTION_FILE):
        return
    try:
        action = json.load(open(ACTION_FILE, encoding="utf-8"))
        os.unlink(ACTION_FILE)
    except (OSError, ValueError):
        return
    atype = action.get("type")
    if atype == "acp":
        rid = action.get("requestId", "")
        payload = {"requestId": rid}
        if action.get("optionId"):
            payload["optionId"] = action["optionId"]
        result = rpc_acp("permission/respond", payload)
        res = result.get("result") or {}
        ok = bool(res.get("ok"))
        msg = "" if ok else json.dumps(res.get("error") or {}, ensure_ascii=False)
        atomic_write(ACTION_RESULT, json.dumps({"at": int(time.time() * 1000), "ok": ok,
                                                "message": msg}, ensure_ascii=False))
        log("acp respond %s ok=%s %s" % (rid, ok, msg[:160]))
        return
    if atype != "answer":
        return
    result = rpc_answer(action.get("agentId", ""), action.get("callId", ""),
                        action.get("answer") or {"answers": []})
    res = result.get("result") or {}
    ok = bool(res.get("ok")) and bool(res.get("value"))
    if ok:
        msg = ""
    elif res.get("ok"):
        msg = "问题不存在或已处理（value=false）"
    else:
        msg = json.dumps(res.get("error") or {}, ensure_ascii=False)
    atomic_write(ACTION_RESULT, json.dumps({"at": int(time.time() * 1000), "ok": ok,
                                            "message": msg}, ensure_ascii=False))
    log("answer %s ok=%s %s" % (action.get("callId"), ok, msg[:160]))


def acquire_lock():
    global _LOCK_FH
    _LOCK_FH = open(LOCK_FILE, "a+")
    try:
        fcntl.flock(_LOCK_FH, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except IOError:
        return False
    _LOCK_FH.seek(0)
    _LOCK_FH.truncate()
    _LOCK_FH.write(str(os.getpid()))
    _LOCK_FH.flush()
    return True


def spawn_overlay():
    global _OVERLAY_PROC
    if not os.path.isfile(OVERLAY) or not os.access(OVERLAY, os.X_OK):
        return
    if _OVERLAY_PROC is None or _OVERLAY_PROC.poll() is not None:
        try:
            _OVERLAY_PROC = subprocess.Popen([OVERLAY], stdin=subprocess.DEVNULL,
                                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            log("overlay 已启动 pid=%s" % _OVERLAY_PROC.pid)
        except Exception as exc:
            log("overlay 启动失败: %s" % exc)


def stop_overlay():
    if _OVERLAY_PROC and _OVERLAY_PROC.poll() is None:
        _OVERLAY_PROC.terminate()
        try:
            _OVERLAY_PROC.wait(timeout=3)
        except Exception:
            _OVERLAY_PROC.kill()


def _term(signum, frame):
    stop_overlay()
    sys.exit(0)


def run():
    if not acquire_lock():
        log("已有守护进程在运行，退出")
        return 0
    signal.signal(signal.SIGTERM, _term)
    signal.signal(signal.SIGINT, _term)
    log("bridge v2 启动 pid=%d python=%s" % (os.getpid(), sys.version.split()[0]))
    start_sse_thread()
    try:
        while True:
            try:
                if os.path.exists(REFRESH_FLAG):
                    try: os.unlink(REFRESH_FLAG)
                    except OSError: pass
                if plugin_active():
                    # 插件 client 正在写 state.json / 处理 action.json，bridge 只保活 overlay
                    spawn_overlay()
                    if int(time.time()) % 15 == 0:
                        log("plugin-mode: 让出采集/代答，仅保活 overlay")
                else:
                    tail_approval_logs()
                    data = collect()
                    if not data["sessions"] and plugin_state_grace():
                        # 插件心跳刚断或采集瞬间为空：保留插件状态，不回退成空列表
                        handle_action()
                        spawn_overlay()
                        time.sleep(POLL_SEC)
                        continue
                    data = commit(data)
                    handle_action()
                    spawn_overlay()
                    p = data.get("primary") or {}
                    log("sessions=%d primary=%s state=%s seq=%s tok=%s q=%d" % (
                        len(data.get("sessions") or []), (p.get("id") or "")[:14],
                        p.get("state"), p.get("seq"), p.get("tokens"), len(p.get("questions") or [])))
            except Exception:
                log("poll 异常:\n%s" % traceback.format_exc()[-1000:])
            time.sleep(0.4 if os.path.exists(REFRESH_FLAG) else POLL_SEC)
    finally:
        stop_overlay()
    return 0


def launchctl(*args):
    try:
        return subprocess.run(["/bin/launchctl"] + list(args),
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE).returncode
    except OSError:
        return 1


def install():
    os.makedirs(BASE, exist_ok=True)
    os.makedirs(os.path.dirname(PLIST_PATH), exist_ok=True)
    plist = {
        "Label": LABEL, "ProgramArguments": [PY, __file__],
        "RunAtLoad": True, "KeepAlive": True, "ThrottleInterval": 10,
        "StandardOutPath": os.path.join(BASE, "launchd.out.log"),
        "StandardErrorPath": os.path.join(BASE, "launchd.err.log"),
    }
    with open(PLIST_PATH, "wb") as fh:
        plistlib.dump(plist, fh)
    uid = os.getuid()
    rc = launchctl("bootstrap", "gui/%d" % uid, PLIST_PATH)
    if rc != 0:
        if launchctl("print", "gui/%d/%s" % (uid, LABEL)) == 0:
            launchctl("kickstart", "-k", "gui/%d/%s" % (uid, LABEL))
        else:
            out = open(os.path.join(BASE, "launchd.out.log"), "a")
            err = open(os.path.join(BASE, "launchd.err.log"), "a")
            proc = subprocess.Popen([PY, __file__], stdout=out, stderr=err,
                                    start_new_session=True, cwd=BASE)
            print("launchctl bootstrap 失败(rc=%d)，已用独立进程启动 pid=%d" % (rc, proc.pid))
    print("已安装 LaunchAgent=%s（与敲敲猫完全解耦，独立运行）" % PLIST_PATH)
    return 0


def uninstall():
    uid = os.getuid()
    launchctl("bootout", "gui/%d/%s" % (uid, LABEL))
    if os.path.exists(PLIST_PATH):
        os.unlink(PLIST_PATH)
    try:
        with open(LOCK_FILE, encoding="utf-8") as fh:
            pid = int(fh.read().strip() or 0)
        if pid and pid != os.getpid():
            os.kill(pid, signal.SIGTERM)
    except (OSError, ValueError):
        pass
    print("已卸载；脚本保留在 %s" % BASE)
    return 0


def status():
    data = collect()
    print(json.dumps(data, ensure_ascii=False, indent=2))
    return 0


def once():
    print(json.dumps(collect(), ensure_ascii=False, indent=2))
    return 0


def answer_cli(session_id, call_id, label, question_id=""):
    ans = {"answers": [{"id": question_id or "0", "selected": [label]}]}
    print(json.dumps(rpc_answer(session_id, call_id, ans), ensure_ascii=False, indent=2))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description="DSH bridge v2")
    parser.add_argument("--install", action="store_true")
    parser.add_argument("--uninstall", action="store_true")
    parser.add_argument("--status", action="store_true")
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--answer", nargs=3, metavar=("SESSION", "CALL", "LABEL"))
    parser.add_argument("--question-id", default="")
    args = parser.parse_args(argv)
    if args.install:
        return install()
    if args.uninstall:
        return uninstall()
    if args.status:
        return status()
    if args.once:
        return once()
    if args.answer:
        return answer_cli(*args.answer, question_id=args.question_id)
    return run()


if __name__ == "__main__":
    sys.exit(main())
