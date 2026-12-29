#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""DSH 本地 HTTP API 鉴权（纯标准库，零第三方依赖）。

从 DSH 自身的 ~/.dsh/.credentials.yaml 读取 browser-session secret，
构造签名 Cookie。协议来自 dsh-session-rename.py，内联到这里以便独立分发。
"""
import base64
import hashlib
import hmac
import json
import os
import re
import subprocess
import tempfile
import time

DSH_HOME = os.environ.get("DSH_HOME") or os.path.expanduser("~/.dsh")
CREDENTIALS = os.path.join(DSH_HOME, ".credentials.yaml")
DEFAULT_PORTS = (19387, 3080, 3000)


def b64url(raw):
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def b64url_decode(text):
    pad = "=" * ((4 - len(text) % 4) % 4)
    return base64.urlsafe_b64decode(text + pad)


def read_secret(path=None):
    path = path or CREDENTIALS
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    at = text.find("client-connection/browser-session:")
    if at < 0:
        raise RuntimeError("未在 %s 找到 client-connection/browser-session 记录" % path)
    found = re.search(r"^\s+secret:\s*(\S+)\s*$", text[at:], re.M)
    if not found:
        raise RuntimeError("browser-session 记录里没有 secret 字段")
    secret = b64url_decode(found.group(1))
    if len(secret) != 32:
        raise RuntimeError("secret 长度异常：%d 字节（应为 32）" % len(secret))
    return secret


def detect_port(explicit=None, host="127.0.0.1"):
    if explicit:
        return int(explicit)
    env = os.environ.get("DSH_WEB_PORT")
    if env and env.isdigit():
        return int(env)
    try:
        out = subprocess.run(["lsof", "-nP", "-iTCP", "-sTCP:LISTEN"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.decode("utf-8", "replace")
        for line in out.splitlines():
            if "DeepSeek" in line or "dsh" in line.lower():
                found = re.search(r"%s:(\d+)\s" % re.escape(host), line)
                if found:
                    return int(found.group(1))
    except (OSError, subprocess.SubprocessError):
        pass
    return DEFAULT_PORTS[0]


COOKIE_CACHE_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".cookie-cache.json")
_COOKIE_CACHE = None
_CACHE_MARGIN_MS = 60000


def _cache_key(authority, secret, days):
    return "%s|%d|%s" % (authority, days, hashlib.sha256(secret).hexdigest()[:16])


def _load_cache():
    global _COOKIE_CACHE
    if _COOKIE_CACHE is not None:
        return _COOKIE_CACHE
    cache = {}
    now = int(time.time() * 1000)
    try:
        with open(COOKIE_CACHE_FILE, encoding="utf-8") as handle:
            data = json.load(handle)
        if isinstance(data, dict):
            for key, item in data.items():
                if (isinstance(item, dict) and isinstance(item.get("expiresAt"), int)
                        and isinstance(item.get("cookie"), str)
                        and item["expiresAt"] - _CACHE_MARGIN_MS > now):
                    cache[key] = (item["expiresAt"], item["cookie"])
    except (OSError, ValueError):
        pass
    _COOKIE_CACHE = cache
    return cache


def _save_cache(cache):
    now = int(time.time() * 1000)
    data = {key: {"expiresAt": value[0], "cookie": value[1]}
            for key, value in cache.items() if value[0] - _CACHE_MARGIN_MS > now}
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(COOKIE_CACHE_FILE), prefix=".cookie-cache.tmp-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(data, handle, separators=(",", ":"))
        os.chmod(tmp, 0o600)
        os.replace(tmp, COOKIE_CACHE_FILE)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def make_cookie(authority, secret, days=1):
    """复用同一 authority 的 Cookie（持久化跨进程），避免每次生成新 nonce 导致 host 端凭据台账膨胀。"""
    name = "dsh-auth-" + b64url(hashlib.sha256(authority.encode()).digest())
    cache = _load_cache()
    key = _cache_key(authority, secret, days)
    now = int(time.time() * 1000)
    cached = cache.get(key)
    if cached and cached[0] - _CACHE_MARGIN_MS > now:
        return cached[1]
    expires_at = now + days * 86400 * 1000
    payload = {"version": 1, "authority": authority,
               "issuedAt": now, "expiresAt": expires_at}
    body = b64url(json.dumps(payload, separators=(",", ":")).encode())
    sig = b64url(hmac.new(secret, body.encode(), hashlib.sha256).digest())
    cookie = "%s=v1.%s.%s" % (name, body, sig)
    cache[key] = (expires_at, cookie)
    _save_cache(cache)
    return cookie
