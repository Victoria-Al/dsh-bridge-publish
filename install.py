#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""一键安装 DSH 会话悬浮窗（纯 Python 标准库，零第三方依赖）。

用法：
    python3 install.py              # 安装
    python3 install.py --dry-run    # 只预览，不改动
    python3 install.py --profile web   # 指定 DSH profile（默认自动发现 desktop）

做四件事：
  1. swiftc 编译悬浮窗（overlay.swift + jump.swift）
  2. 复制运行文件到数据目录（独立于敲敲猫目录）
  3. 把 dsh-session-jump 插件以软链装进当前 DSH profile，并改 package.json
  4. 生成并加载 LaunchAgent，让 bridge 常驻
"""
import argparse
import json
import os
import plistlib
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.path.expanduser("~")
DEFAULT_DATA = os.path.join(HOME, "Library/Application Support/dsh-session-overlay")
LABEL = "com.local.dsh-session-overlay"
PLUGIN_NAME = "dsh-session-jump"
PLUGIN_ID = "session-jump"

DSH_PROFILES = os.path.join(HOME, ".dsh", "profiles")


def run(cmd, **kw):
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, **kw)


def log(msg):
    print("[install] " + msg)


def discover_profile(preferred=None):
    """扫描 ~/.dsh/profiles/*/package.json，返回含 dsh.profile.bundles 的 profile 名。"""
    candidates = []
    if not os.path.isdir(DSH_PROFILES):
        return None
    for name in sorted(os.listdir(DSH_PROFILES)):
        pj = os.path.join(DSH_PROFILES, name, "package.json")
        if not os.path.isfile(pj):
            continue
        try:
            d = json.load(open(pj, encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if isinstance(d.get("dsh", {}).get("profile", {}).get("bundles"), list):
            candidates.append(name)
    if preferred:
        if preferred in candidates:
            return preferred
        pj = os.path.join(DSH_PROFILES, preferred, "package.json")
        if os.path.isfile(pj):
            return preferred
        return None
    return "desktop" if "desktop" in candidates else (candidates[0] if candidates else None)


def compile_overlay(data_dir, dry_run):
    swiftc = shutil.which("swiftc")
    if not swiftc:
        raise RuntimeError("找不到 swiftc —— 请先安装 Xcode Command Line Tools：xcode-select --install")
    src = [os.path.join(HERE, "src", f) for f in ("overlay.swift", "jump.swift")]
    out = os.path.join(data_dir, "overlay")
    if dry_run:
        log("DRY-RUN: swiftc -O overlay.swift jump.swift -o " + out)
        return
    log("编译悬浮窗 ...")
    r = run([swiftc, "-O"] + src + ["-o", out])
    if r.returncode != 0:
        raise RuntimeError("Swift 编译失败：\n" + r.stderr.decode("utf-8", "replace")[-1500:])
    os.chmod(out, 0o755)
    log("编译完成：" + out)


def copy_runtime(data_dir, dry_run):
    files = ("bridge.py", "dsh_auth.py", "overlay-config.py")
    if dry_run:
        for f in files:
            log("DRY-RUN: 复制 src/%s -> %s" % (f, data_dir))
        return
    os.makedirs(data_dir, exist_ok=True)
    for f in files:
        src = os.path.join(HERE, "src", f)
        dst = os.path.join(data_dir, f)
        shutil.copy2(src, dst)
    cfg = os.path.join(data_dir, "overlay-config.json")
    if not os.path.exists(cfg):
        json.dump({"width": 380, "anchor": "topRight", "style": "border",
                   "lockPosition": False, "edgeCollapse": True, "collapsed": False},
                  open(cfg, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
    log("运行文件已就位：" + data_dir)


def install_plugin(profile, dry_run):
    pkgdir = os.path.join(DSH_PROFILES, profile)
    pj = os.path.join(pkgdir, "package.json")
    nmdir = os.path.join(pkgdir, "node_modules")
    link = os.path.join(nmdir, PLUGIN_NAME)
    src_plugin = os.path.join(HERE, "plugin")
    if not os.path.isfile(pj):
        raise RuntimeError("找不到 profile package.json：" + pj)

    if dry_run:
        log("DRY-RUN: 软链 %s -> %s" % (link, src_plugin))
        log("DRY-RUN: 在 %s 增加 dependencies[%s] + bundles" % (pj, PLUGIN_NAME))
        return

    os.makedirs(nmdir, exist_ok=True)
    if os.path.islink(link) or os.path.exists(link):
        if os.path.realpath(link) == os.path.realpath(src_plugin):
            log("插件软链已存在，跳过")
        else:
            raise RuntimeError("目标已存在且不是本插件，拒绝覆盖：" + link)
    else:
        os.symlink(src_plugin, link)
        log("插件软链已建立：" + link)

    d = json.load(open(pj, encoding="utf-8"))
    deps = d.setdefault("dependencies", {})
    bundles = d.setdefault("dsh", {}).setdefault("profile", {}).setdefault("bundles", [])
    changed = False
    if PLUGIN_NAME not in deps:
        deps[PLUGIN_NAME] = "link:" + src_plugin
        changed = True
    if PLUGIN_NAME not in bundles:
        bundles.append(PLUGIN_NAME)
        changed = True
    if changed:
        # 按项增删，绝不整份覆盖（profile 常有其它插件，整份覆盖会丢）
        backup = pj + ".bak-dsh-overlay"
        if not os.path.exists(backup):
            shutil.copy2(pj, backup)
        json.dump(d, open(pj, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
        log("package.json 已更新（备份：" + backup + "）")
    else:
        log("package.json 已含插件，跳过")
    log("提示：插件需重启 DSH 才会加载")
    log("回滚：python3 uninstall.py")


def install_launchagent(data_dir, dry_run):
    py = sys.executable or "/usr/bin/python3"
    plist_path = os.path.join(HOME, "Library/LaunchAgents", LABEL + ".plist")
    plist = {
        "Label": LABEL,
        "ProgramArguments": [py, os.path.join(data_dir, "bridge.py")],
        "EnvironmentVariables": {
            "DSH_OVERLAY_HOME": data_dir,
            "DSH_OVERLAY_LABEL": LABEL,
            "DSH_OVERLAY_PY": py,
        },
        "RunAtLoad": True, "KeepAlive": True, "ThrottleInterval": 10,
        "StandardOutPath": os.path.join(data_dir, "launchd.out.log"),
        "StandardErrorPath": os.path.join(data_dir, "launchd.err.log"),
    }
    if dry_run:
        log("DRY-RUN: 写 LaunchAgent " + plist_path)
        return
    os.makedirs(os.path.dirname(plist_path), exist_ok=True)
    with open(plist_path, "wb") as fh:
        plistlib.dump(plist, fh)
    log("LaunchAgent 已写：" + plist_path)
    uid = os.getuid()
    r = run(["/bin/launchctl", "bootout", "gui/%d" % uid, plist_path])
    r2 = run(["/bin/launchctl", "bootstrap", "gui/%d" % uid, plist_path])
    if r2.returncode != 0 and run(["/bin/launchctl", "print", "gui/%d/%s" % (uid, LABEL)]).returncode == 0:
        run(["/bin/launchctl", "kickstart", "-k", "gui/%d/%s" % (uid, LABEL)])
        log("LaunchAgent 已重启")
    elif r2.returncode != 0:
        log("警告：launchctl bootstrap 失败，可手动运行 python3 " + os.path.join(data_dir, "bridge.py"))
    else:
        log("LaunchAgent 已加载")


def main():
    ap = argparse.ArgumentParser(description="安装 DSH 会话悬浮窗")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--profile", default=None, help="DSH profile 名（默认自动发现）")
    ap.add_argument("--data-dir", default=None, help="数据目录（默认 ~/Library/Application Support/dsh-session-overlay）")
    args = ap.parse_args()

    data_dir = os.path.expanduser(args.data_dir or DEFAULT_DATA)
    profile = discover_profile(args.profile)
    if not profile:
        raise RuntimeError("未找到 DSH profile（~/.dsh/profiles/*/package.json 含 dsh.profile.bundles）")

    log("数据目录：" + data_dir)
    log("DSH profile：" + profile)
    log("插件源码：" + os.path.join(HERE, "plugin"))
    if args.dry_run:
        log("=== DRY-RUN，以下操作不会执行 ===")

    compile_overlay(data_dir, args.dry_run)
    copy_runtime(data_dir, args.dry_run)
    install_plugin(profile, args.dry_run)
    install_launchagent(data_dir, args.dry_run)

    if not args.dry_run:
        log("完成。请重启 DSH 一次以加载插件。")
        log("卸载：python3 uninstall.py")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:
        print("[install] 错误：" + str(e), file=sys.stderr)
        sys.exit(1)
