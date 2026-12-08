#!/usr/bin/env python3
"""
Installer / uninstaller for dc-rclone-router in Double Commander.

Patches:
  1. shortcuts.scf  -> binds F5 (copy) and F6 (move) in <Form Name="Main"> to dc_rclone_router.lua
  2. doublecmd.xml  -> points <Lua><PathToLibrary> to an installed liblua5.x.so* library

Double Commander must be closed before running this script so it does not overwrite
changes on exit.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
import xml.etree.ElementTree as ET


SCRIPT_DIR = Path(__file__).resolve().parent
ROUTER_PATH = SCRIPT_DIR / "dc_rclone_router.lua"
HELPER_PATH = SCRIPT_DIR / "dc_rclone_transfer.sh"
COPY_ICON_PATH = SCRIPT_DIR / "icons" / "rclone_copy.png"
MOVE_ICON_PATH = SCRIPT_DIR / "icons" / "rclone_move.png"


def atomic_write(path: Path, text: str) -> None:
    mode = path.stat().st_mode & 0o777
    fd, tmp = tempfile.mkstemp(dir="/tmp", prefix="dc_rclone_patch_")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, mode)
        shutil.move(tmp, path)
    except Exception:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def is_doublecmd_running() -> bool:
    try:
        res = subprocess.run(
            ["pgrep", "-x", "doublecmd"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        return res.returncode == 0
    except FileNotFoundError:
        return False


def detect_lua_library() -> str | None:
    preferred = [
        "liblua5.4.so.0",
        "liblua5.3.so.0",
        "liblua5.2.so.0",
        "liblua5.1.so.0",
        "liblua.so.5.4",
        "liblua.so.5.3",
        "liblua.so.5.2",
        "liblua.so.5.1",
        "liblua.so",
    ]
    available: set[str] = set()
    try:
        out = subprocess.check_output(["ldconfig", "-p"], text=True, stderr=subprocess.DEVNULL)
        for line in out.splitlines():
            name = line.strip().split(" ", 1)[0]
            if name.startswith("liblua"):
                available.add(name)
    except Exception:
        pass

    for candidate in preferred:
        if candidate in available:
            return candidate
    for name in sorted(available, reverse=True):
        if "c++" not in name:
            return name
    return None


def replace_hotkey_in_main(xml_text: str, shortcut: str, new_block: str) -> tuple[str, bool]:
    form_match = re.search(r'(<Form\s+Name="Main">)(.*?)(</Form>)', xml_text, flags=re.S)
    if not form_match:
        raise RuntimeError('<Form Name="Main"> block not found in shortcuts.scf')

    form_body = form_match.group(2)
    hk_pat = re.compile(
        r"([ \t]*)<Hotkey>\s*<Shortcut>" + re.escape(shortcut) + r"</Shortcut>.*?</Hotkey>",
        flags=re.S,
    )
    m = hk_pat.search(form_body)
    if not m:
        raise RuntimeError(f"<Shortcut>{shortcut}</Shortcut> not found inside <Form Name=\"Main\">")

    indent = m.group(1)
    indented = "\n".join(indent + line if line else "" for line in new_block.splitlines())
    new_body = form_body[: m.start()] + indented + form_body[m.end() :]
    if new_body == form_body:
        return xml_text, False

    updated = xml_text[: form_match.start(2)] + new_body + xml_text[form_match.end(2) :]
    ET.fromstring(updated)  # validate XML well-formedness before writing
    return updated, True


def make_router_hotkey(shortcut: str, mode: str, router: Path) -> str:
    return (
        "<Hotkey>\n"
        f"  <Shortcut>{shortcut}</Shortcut>\n"
        "  <Command>cm_ExecuteScript</Command>\n"
        f"  <Param>{router}</Param>\n"
        f"  <Param>{mode}</Param>\n"
        '  <Param>%"0%Ds</Param>\n'
        '  <Param>%"0%Dt</Param>\n'
        '  <Param>%"0%L</Param>\n'
        "</Hotkey>"
    )


def make_native_hotkey(shortcut: str, cmd: str) -> str:
    return (
        "<Hotkey>\n"
        f"  <Shortcut>{shortcut}</Shortcut>\n"
        f"  <Command>{cmd}</Command>\n"
        "</Hotkey>"
    )


def patch_lua_library(xml_text: str, lib_name: str) -> tuple[str, bool, str]:
    pat = re.compile(r"(<Lua>\s*<PathToLibrary>)(.*?)(</PathToLibrary>)", flags=re.S)
    m = pat.search(xml_text)
    if not m:
        raise RuntimeError("<Lua><PathToLibrary> not found in doublecmd.xml")
    old = m.group(2).strip()
    if old == lib_name:
        return xml_text, False, old
    updated = xml_text[: m.start(2)] + lib_name + xml_text[m.end(2) :]
    ET.fromstring(updated)
    return updated, True, old


def patch_middle_bar_layout(xml_text: str, uninstall: bool = False) -> tuple[str, bool]:
    """Ensure <MiddleBar> uses legible 28px icons / 34px button height for F5/F6 badges."""
    mb_pat = re.compile(r"(<MiddleBar\b[^>]*>)(.*?)(</MiddleBar>)", flags=re.S)
    m = mb_pat.search(xml_text)
    if not m:
        return xml_text, False
    body = m.group(2)
    target_icon = "16" if uninstall else "28"
    target_btn = "24" if uninstall else "34"
    new_body = re.sub(r"<IconSize>\d+</IconSize>", f"<IconSize>{target_icon}</IconSize>", body, count=1)
    new_body = re.sub(r"<ButtonHeight>\d+</ButtonHeight>", f"<ButtonHeight>{target_btn}</ButtonHeight>", new_body, count=1)
    if new_body == body:
        return xml_text, False
    updated = xml_text[: m.start(2)] + new_body + xml_text[m.end(2) :]
    ET.fromstring(updated)
    return updated, True


def patch_toolbar_buttons(xml_text: str, router: Path, uninstall: bool = False) -> tuple[str, int]:
    """Patch (or restore) cm_Copy / cm_Rename toolbar buttons inside <Toolbars> with high-contrast F5/F6 icons."""
    tb_match = re.search(r"(<Toolbars>)(.*?)(</Toolbars>)", xml_text, flags=re.S)
    if not tb_match:
        return xml_text, 0

    tb_body = tb_match.group(2)
    count = 0

    btn_pat = re.compile(
        r"([ \t]*)<Command>(?:\s*<(?:ID|Icon|Command|Hint|Param|StartPath|Options)>[^<]*</(?:ID|Icon|Command|Hint|Param|StartPath|Options)>)+[ \t\r\n]*</Command>",
    )

    if not uninstall:
        def repl_install(m: re.Match[str]) -> str:
            nonlocal count
            block = m.group(0)
            indent = m.group(1)
            mode = ""
            cmd_m = re.search(r"<Command>(cm_Copy|cm_Rename)</Command>", block)
            if cmd_m and "<Param>" not in block:
                mode = "copy" if cmd_m.group(1) == "cm_Copy" else "move"
            elif "dc_rclone_router.lua" in block:
                pm = re.search(r"<Param>(copy|move)</Param>", block)
                if pm:
                    mode = pm.group(1)
            if not mode:
                return block

            icon_file = COPY_ICON_PATH if mode == "copy" else MOVE_ICON_PATH
            icon_val = str(icon_file) if icon_file.is_file() else ("cm_copy" if mode == "copy" else "cm_rename")
            hint = (
                "F5 Copy (rclone terminal on cloud mounts / native DC locally)"
                if mode == "copy"
                else "F6 Move (rclone terminal on cloud mounts / native DC locally)"
            )
            id_m = re.search(r"<ID>[^<]*</ID>", block)
            id_line = id_m.group(0) if id_m else "<ID>{00000000-0000-0000-0000-000000000000}</ID>"
            inner = indent + "  "
            new_block = (
                f"{indent}<Command>\n"
                f"{inner}{id_line}\n"
                f"{inner}<Icon>{icon_val}</Icon>\n"
                f"{inner}<Command>cm_ExecuteScript</Command>\n"
                f"{inner}<Hint>{hint}</Hint>\n"
                f"{inner}<Param>{router}</Param>\n"
                f"{inner}<Param>{mode}</Param>\n"
                f'{inner}<Param>%"0%Ds</Param>\n'
                f'{inner}<Param>%"0%Dt</Param>\n'
                f'{inner}<Param>%"0%L</Param>\n'
                f"{indent}</Command>"
            )
            if new_block == block:
                return block
            count += 1
            return new_block

        new_body = btn_pat.sub(repl_install, tb_body)
    else:
        def repl_uninstall(m: re.Match[str]) -> str:
            nonlocal count
            block = m.group(0)
            indent = m.group(1)
            if "dc_rclone_router.lua" not in block:
                return block
            mode_m = re.search(r"<Param>(copy|move)</Param>", block)
            if not mode_m:
                return block
            is_copy = mode_m.group(1) == "copy"
            native_cmd = "cm_Copy" if is_copy else "cm_Rename"
            native_icon = "cm_copy" if is_copy else "cm_rename"
            id_m = re.search(r"<ID>[^<]*</ID>", block)
            id_line = id_m.group(0) if id_m else "<ID>{00000000-0000-0000-0000-000000000000}</ID>"
            inner = indent + "  "
            new_block = (
                f"{indent}<Command>\n"
                f"{inner}{id_line}\n"
                f"{inner}<Icon>{native_icon}</Icon>\n"
                f"{inner}<Command>{native_cmd}</Command>\n"
                f"{indent}</Command>"
            )
            count += 1
            return new_block

        new_body = btn_pat.sub(repl_uninstall, tb_body)

    if count == 0:
        return xml_text, 0
    updated = xml_text[: tb_match.start(2)] + new_body + xml_text[tb_match.end(2) :]
    ET.fromstring(updated)
    return updated, count


def ensure_backup(path: Path, dry_run: bool) -> None:
    bak = path.with_suffix(path.suffix + ".dc-rclone.bak")
    if not bak.exists():
        if dry_run:
            print(f"[dry-run] would create backup: {bak}")
        else:
            shutil.copy2(path, bak)
            print(f"Backup created: {bak}")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Install or uninstall dc-rclone-router hooks in Double Commander."
    )
    parser.add_argument(
        "--config",
        type=Path,
        default=Path.home() / ".config" / "doublecmd",
        help="Path to Double Commander config directory (default: ~/.config/doublecmd)",
    )
    parser.add_argument(
        "--lua-lib",
        help="Override Lua shared library name for doublecmd.xml (auto-detected by default)",
    )
    parser.add_argument(
        "--uninstall",
        action="store_true",
        help="Restore native F5 (cm_Copy) and F6 (cm_Rename) hotkeys",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Preview changes without modifying config files",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Proceed even if Double Commander is currently running (not recommended)",
    )
    args = parser.parse_args()

    if not args.force and is_doublecmd_running():
        print(
            "ERROR: Double Commander is running. Close it first (otherwise it overwrites config on exit),\n"
            "       or pass --force if you know what you are doing.",
            file=sys.stderr,
        )
        return 1

    cfg_dir = args.config.expanduser().resolve()
    shortcuts_path = cfg_dir / "shortcuts.scf"
    dc_xml_path = cfg_dir / "doublecmd.xml"

    if not shortcuts_path.is_file() or not dc_xml_path.is_file():
        print(
            f"ERROR: Double Commander config files not found in {cfg_dir}\n"
            "       Expected shortcuts.scf and doublecmd.xml.",
            file=sys.stderr,
        )
        return 1

    if not args.uninstall:
        if not ROUTER_PATH.is_file() or not HELPER_PATH.is_file():
            print(f"ERROR: Missing script files next to install.py in {SCRIPT_DIR}", file=sys.stderr)
            return 1
        if not args.dry_run:
            os.chmod(HELPER_PATH, HELPER_PATH.stat().st_mode | 0o111)

    shortcuts_text = shortcuts_path.read_text(encoding="utf-8")
    dc_xml_text = dc_xml_path.read_text(encoding="utf-8")

    if args.uninstall:
        shortcuts_text, f5_changed = replace_hotkey_in_main(
            shortcuts_text, "F5", make_native_hotkey("F5", "cm_Copy")
        )
        shortcuts_text, f6_changed = replace_hotkey_in_main(
            shortcuts_text, "F6", make_native_hotkey("F6", "cm_Rename")
        )
        if f5_changed or f6_changed:
            if args.dry_run:
                print("[dry-run] shortcuts.scf: would restore F5 -> cm_Copy and F6 -> cm_Rename")
            else:
                atomic_write(shortcuts_path, shortcuts_text)
                print("shortcuts.scf: restored F5 -> cm_Copy and F6 -> cm_Rename")
        else:
            print("shortcuts.scf: already using native F5/F6")

        dc_xml_text, tb_restored = patch_toolbar_buttons(dc_xml_text, ROUTER_PATH, uninstall=True)
        dc_xml_text, mb_restored = patch_middle_bar_layout(dc_xml_text, uninstall=True)
        if tb_restored or mb_restored:
            if args.dry_run:
                print(f"[dry-run] doublecmd.xml: would restore {tb_restored} toolbar button(s) and MiddleBar size")
            else:
                atomic_write(dc_xml_path, dc_xml_text)
                print(f"doublecmd.xml: restored {tb_restored} toolbar button(s) and MiddleBar size")
        else:
            print("doublecmd.xml: toolbar buttons already native")
        return 0

    shortcuts_text, f5_changed = replace_hotkey_in_main(
        shortcuts_text, "F5", make_router_hotkey("F5", "copy", ROUTER_PATH)
    )
    shortcuts_text, f6_changed = replace_hotkey_in_main(
        shortcuts_text, "F6", make_router_hotkey("F6", "move", ROUTER_PATH)
    )

    lua_lib = args.lua_lib or detect_lua_library()
    lua_changed = False
    old_lua = ""
    if lua_lib:
        dc_xml_text, lua_changed, old_lua = patch_lua_library(dc_xml_text, lua_lib)
    else:
        print(
            "WARNING: No liblua5.x shared library found via ldconfig.\n"
            "         Install liblua5.4-0 (Debian/Ubuntu/Mint) or lua (Arch/Fedora) for Double Commander Lua hooks.",
            file=sys.stderr,
        )

    dc_xml_text, tb_patched = patch_toolbar_buttons(dc_xml_text, ROUTER_PATH, uninstall=False)
    dc_xml_text, mb_patched = patch_middle_bar_layout(dc_xml_text, uninstall=False)

    if f5_changed or f6_changed:
        ensure_backup(shortcuts_path, args.dry_run)
        if args.dry_run:
            print(f"[dry-run] shortcuts.scf: would route F5 & F6 -> {ROUTER_PATH}")
        else:
            atomic_write(shortcuts_path, shortcuts_text)
            print(f"shortcuts.scf: routed F5 (copy) & F6 (move) -> {ROUTER_PATH}")
    else:
        print("shortcuts.scf: already configured")

    if lua_changed or tb_patched or mb_patched:
        ensure_backup(dc_xml_path, args.dry_run)
        if args.dry_run:
            if lua_changed:
                print(f"[dry-run] doublecmd.xml: would switch Lua library {old_lua} -> {lua_lib}")
            if tb_patched:
                print(f"[dry-run] doublecmd.xml: would update {tb_patched} toolbar Copy/Move button(s) + F5/F6 icons")
            if mb_patched:
                print("[dry-run] doublecmd.xml: would enlarge MiddleBar icons to 28px (height 34px)")
        else:
            atomic_write(dc_xml_path, dc_xml_text)
            if lua_changed:
                print(f"doublecmd.xml: Lua library {old_lua} -> {lua_lib}")
            if tb_patched:
                print(f"doublecmd.xml: updated {tb_patched} toolbar Copy/Move button(s) + F5/F6 icons -> {ROUTER_PATH}")
            if mb_patched:
                print("doublecmd.xml: enlarged MiddleBar icons to 28px (height 34px)")
    else:
        if lua_lib:
            print(f"doublecmd.xml: Lua library ({lua_lib}) and toolbar buttons already configured")

    print("Done. Start Double Commander to use F5/F6 keys or toolbar Copy/Move buttons.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
