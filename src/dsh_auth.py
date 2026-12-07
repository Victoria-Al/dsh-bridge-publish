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


def make_cookie(authority, secret, days=1):
    name = "dsh-auth-" + b64url(hashlib.sha256(authority.encode()).digest())
    now = int(time.time() * 1000)
    payload = {"version": 1, "authority": authority,
               "issuedAt": now, "expiresAt": now + days * 86400 * 1000}
    body = b64url(json.dumps(payload, separators=(",", ":")).encode())
    sig = b64url(hmac.new(secret, body.encode(), hashlib.sha256).digest())
    return "%s=v1.%s.%s" % (name, body, sig)
