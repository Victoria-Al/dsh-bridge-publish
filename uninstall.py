#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""卸载 DSH 会话悬浮窗（纯标准库，零第三方依赖）。

只移除 LaunchAgent、插件软链、package.json 里的插件项；
保留数据目录（state.json / 配置 / 日志是用户数据，不替用户删）。
"""
import argparse
import json
import os
import shutil
import subprocess
import sys

HOME = os.path.expanduser("~")
LABEL = "com.local.dsh-session-overlay"
PLUGIN_NAME = "dsh-session-jump"
DSH_PROFILES = os.path.join(HOME, ".dsh", "profiles")


def log(msg):
    print("[uninstall] " + msg)


def run(cmd):
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def find_profiles_with_plugin():
    found = []
    if not os.path.isdir(DSH_PROFILES):
        return found
    for name in sorted(os.listdir(DSH_PROFILES)):
        pj = os.path.join(DSH_PROFILES, name, "package.json")
        if not os.path.isfile(pj):
            continue
        try:
            d = json.load(open(pj, encoding="utf-8"))
        except (OSError, ValueError):
            continue
        deps = d.get("dependencies") or {}
        bundles = d.get("dsh", {}).get("profile", {}).get("bundles") or []
        if PLUGIN_NAME in deps or PLUGIN_NAME in bundles:
            found.append(name)
    return found


def remove_launchagent(dry_run):
    plist_path = os.path.join(HOME, "Library/LaunchAgents", LABEL + ".plist")
    if dry_run:
        log("DRY-RUN: bootout + 删除 " + plist_path)
        return
    uid = os.getuid()
    run(["/bin/launchctl", "bootout", "gui/%d" % uid, plist_path])
    if os.path.exists(plist_path):
        os.unlink(plist_path)
        log("LaunchAgent 已移除：" + plist_path)


def remove_plugin(profile, dry_run):
    pkgdir = os.path.join(DSH_PROFILES, profile)
    pj = os.path.join(pkgdir, "package.json")
    link = os.path.join(pkgdir, "node_modules", PLUGIN_NAME)
    if dry_run:
        log("DRY-RUN: 从 %s 移除 %s" % (pj, PLUGIN_NAME))
        return
    if os.path.islink(link) or os.path.exists(link):
        os.unlink(link)
        log("插件软链已移除：" + link)
    d = json.load(open(pj, encoding="utf-8"))
    deps = d.get("dependencies") or {}
    bundles = d.get("dsh", {}).get("profile", {}).get("bundles") or []
    changed = False
    if PLUGIN_NAME in deps:
        del deps[PLUGIN_NAME]
        changed = True
    if PLUGIN_NAME in bundles:
        bundles = [x for x in bundles if x != PLUGIN_NAME]
        d["dsh"]["profile"]["bundles"] = bundles
        changed = True
    if changed:
        json.dump(d, open(pj, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
        log("package.json 已移除插件项（备份：" + (pj + ".bak-dsh-overlay") + "）")


def main():
    ap = argparse.ArgumentParser(description="卸载 DSH 会话悬浮窗")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    if args.dry_run:
        log("=== DRY-RUN ===")
    remove_launchagent(args.dry_run)
    profiles = find_profiles_with_plugin()
    if not profiles:
        log("未在任何 profile 找到插件依赖，跳过插件清理")
    for name in profiles:
        log("清理 profile：" + name)
        remove_plugin(name, args.dry_run)
    if not args.dry_run:
        log("完成。数据目录已保留；如要彻底清理请手动删除 ~/Library/Application Support/dsh-session-overlay")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:
        print("[uninstall] 错误：" + str(e), file=sys.stderr)
        sys.exit(1)
