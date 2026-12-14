#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""编译 + 部署 + 重启 DSH 悬浮窗（改完 src/overlay.swift 后跑一条命令即可）。

纯 Python 标准库，零第三方依赖。

用法：
    python3 redeploy.py                  # 编译 + 备份 + 同步 + 重启（默认全流程）
    python3 redeploy.py --dry-run        # 只打印将执行的命令，不改动
    python3 redeploy.py --no-restart     # 只编译同步，不重启
    python3 redeploy.py --check          # 只查看当前运行状态
    python3 redeploy.py --python-only    # 只改了 bridge.py 时用：跳过编译，重启即可
"""
import argparse
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "src")
DATA = os.path.join(os.path.expanduser("~"), "Library/Application Support/dsh-session-overlay")
LABEL = "com.local.dsh-session-overlay"
TMP_BIN = "/tmp/overlay-redeploy"


def run(cmd, **kw):
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw)


def log(msg):
    print("[redeploy] " + msg)


def fail(msg):
    print("[redeploy] 错误: " + msg, file=sys.stderr)
    sys.exit(1)


def read_pid():
    r = run(["launchctl", "print", "gui/%d/%s" % (os.getuid(), LABEL)])
    out = (r.stdout or b"").decode("utf-8", "replace")
    for line in out.splitlines():
        line = line.strip()
        if line.startswith("pid = "):
            return line.split("=", 1)[1].strip()
    return ""


def check_status():
    pid = read_pid()
    r = run(["pgrep", "-fl", "dsh-session-overlay/overlay"])
    procs = (r.stdout or b"").decode("utf-8", "replace").strip()
    log("launchctl pid = " + (pid or "(无)"))
    log("进程 = " + (procs.replace("\n", " | ") or "(无)"))
    return bool(pid)


def main():
    ap = argparse.ArgumentParser(description="编译并重启 DSH 悬浮窗 overlay")
    ap.add_argument("--dry-run", action="store_true", help="只预览，不改动")
    ap.add_argument("--no-restart", action="store_true", help="只编译同步，不重启")
    ap.add_argument("--check", action="store_true", help="只查看运行状态")
    ap.add_argument("--python-only", action="store_true", help="只改了 bridge.py：跳过编译，仅重启")
    args = ap.parse_args()

    if args.check:
        check_status()
        return

    if not os.path.isdir(DATA):
        fail("运行目录不存在: " + DATA)

    # --python-only：bridge.py 改动无需 swift 编译，直接重启
    if args.python_only:
        if args.dry_run:
            log("DRY-RUN: launchctl kickstart -k gui/%d/%s" % (os.getuid(), LABEL))
            return
        log("仅重启（bridge.py 改动，跳过编译）...")
        r = run(["launchctl", "kickstart", "-k", "gui/%d/%s" % (os.getuid(), LABEL)])
        if r.returncode != 0:
            fail("重启失败: " + (r.stdout or b"").decode("utf-8", "replace"))
        time.sleep(1)
        check_status()
        return

    swiftc = shutil.which("swiftc")
    if not swiftc:
        fail("找不到 swiftc，请先安装 Xcode Command Line Tools：xcode-select --install")
    srcs = [os.path.join(SRC, f) for f in ("overlay.swift", "jump.swift")]
    for f in srcs:
        if not os.path.isfile(f):
            fail("缺少源码文件: " + f)

    if args.dry_run:
        log("DRY-RUN 将执行:")
        log("  1. %s -O %s -o %s" % (swiftc, " ".join(srcs), TMP_BIN))
        log("  2. 备份 %s/overlay -> overlay.bak-redeploy-<时间戳>" % DATA)
        log("  3. 同步 overlay.swift / overlay 到 %s" % DATA)
        if not args.no_restart:
            log("  4. launchctl kickstart -k gui/%d/%s" % (os.getuid(), LABEL))
        return

    # 1) 编译
    log("编译 overlay.swift + jump.swift ...")
    r = run([swiftc, "-O"] + srcs + ["-o", TMP_BIN])
    out = (r.stdout or b"").decode("utf-8", "replace")
    if r.returncode != 0:
        fail("编译失败:\n" + out)
    # swiftc 的 deprecation warning 不算失败，只提示
    for line in out.splitlines():
        if "warning:" in line:
            log("编译警告: " + line.strip())
    log("编译成功 -> " + TMP_BIN)

    # 2) 备份旧二进制
    stamp = time.strftime("%Y%m%d-%H%M%S")
    bak = os.path.join(DATA, "overlay.bak-redeploy-" + stamp)
    shutil.copy2(os.path.join(DATA, "overlay"), bak)
    log("备份旧二进制 -> " + bak)

    # 3) 同步源码 + 二进制
    shutil.copy2(srcs[0], os.path.join(DATA, "overlay.swift"))
    shutil.copy2(TMP_BIN, os.path.join(DATA, "overlay"))
    os.chmod(os.path.join(DATA, "overlay"), 0o755)
    log("已同步 overlay.swift 与 overlay 二进制到运行目录")

    # 4) 重启
    if args.no_restart:
        log("跳过重启（--no-restart）")
    else:
        log("重启 LaunchAgent " + LABEL + " ...")
        r = run(["launchctl", "kickstart", "-k", "gui/%d/%s" % (os.getuid(), LABEL)])
        if r.returncode != 0:
            fail("重启失败: " + (r.stdout or b"").decode("utf-8", "replace"))
        time.sleep(1)
        log("重启完成")

    # 5) 回读确认
    alive = check_status()
    if alive and not args.no_restart:
        log("完成。悬浮窗已重启，切到副屏确认新样式。")
    elif not alive:
        log("警告：未检测到运行中的 overlay，请手动检查。")


if __name__ == "__main__":
    main()
