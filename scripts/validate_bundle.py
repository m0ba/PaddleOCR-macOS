#!/usr/bin/env python3
"""Validate the built app bundle, manifest and DMG without any network access."""
from __future__ import annotations

import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "build" / "PaddleOCR.app"
UNINSTALLER = ROOT / "build" / "卸载 PaddleOCR.app"
VERSION = os.environ.get("PADDLEOCR_VERSION") or (ROOT / "VERSION").read_text("utf-8").strip()
DMG = ROOT / "dist" / f"PaddleOCR-{VERSION}.dmg"
output_dir = os.environ.get("PADDLEOCR_OUTPUT_DIR", "").strip()
OUTPUT_DMG = Path(output_dir) / f"PaddleOCR-{VERSION}.dmg" if output_dir else None


def run(cmd, check=True, capture=True, env=None):
    p = subprocess.run(cmd, text=True, capture_output=capture, env=env)
    if check and p.returncode != 0:
        raise RuntimeError(f"command failed ({p.returncode}): {' '.join(map(str, cmd))}\n{p.stdout}\n{p.stderr}")
    return p


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def check_manifest() -> int:
    manifest_path = ROOT / "helper" / "manifest.json"
    m = json.loads(manifest_path.read_text("utf-8"))
    allowed_hosts = ("https://www.modelscope.cn/", "https://modelscope.cn/", "https://huggingface.co/", "https://paddle-model-ecology.bj.bcebos.com/")
    count = 0
    for name, spec in m["components"].items():
        for source, s in spec["sources"].items():
            url = s["base"]
            if not any(url.startswith(h) for h in allowed_hosts):
                raise RuntimeError(f"unexpected source host: {url}")
        if "files" in spec:
            for f in spec["files"]:
                if len(f["sha256"]) != 64 or f["size"] <= 0:
                    raise RuntimeError(f"bad file entry in {name}: {f}")
                count += 1
        else:
            a = spec["archive"]
            if len(a["sha256"]) != 64 or a["size"] <= 0:
                raise RuntimeError(f"bad archive entry in {name}")
            count += 1
    print(f"[ok] manifest: {len(m['components'])} components, {count} allow-listed files, SHA-256 present")
    return count


def check_app(directory: Path, expected_bundle_id: str, executable: str, allow_precompiled_pyc: bool = False) -> None:
    if not directory.is_dir():
        raise RuntimeError(f"missing app: {directory}")
    info = plistlib.loads((directory / "Contents/Info.plist").read_bytes())
    assert info["CFBundleIdentifier"] == expected_bundle_id, info["CFBundleIdentifier"]
    assert info["CFBundleShortVersionString"] == VERSION, info["CFBundleShortVersionString"]
    assert (directory / "Contents/MacOS" / executable).is_file()
    assert (directory / "Contents/Resources/AppIcon.icns").is_file()
    # Validate signature: any file added after signing (for example runtime bytecode)
    # invalidates the bundle signature and fails this check.
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", str(directory)])
    pyc = list(directory.rglob("*.pyc"))
    pycache = list(directory.rglob("__pycache__"))
    if allow_precompiled_pyc:
        # Only the bundled runtimes may contain deliberately precompiled bytecode;
        # helper scripts and the app binary directory must remain clean.
        bad = [p for p in pyc if "Contents/Resources/Runtime/" not in str(p)]
        if bad:
            raise RuntimeError(f"unexpected bytecode outside Runtime: {bad[:3]}")
        if not pyc:
            raise RuntimeError("expected precompiled runtime bytecode was not bundled")
        print(f"[ok] bundle {directory.name}: info.plist, icon, codesign, {len(pyc)} precompiled runtime modules")
    else:
        if pyc or pycache:
            raise RuntimeError(f"bytecode inside bundle: {len(pyc)} pyc, {len(pycache)} __pycache__")
        print(f"[ok] bundle {directory.name}: info.plist, icon, codesign, clean")


def check_bundle_content() -> None:
    res = APP / "Contents/Resources"
    required = [
        res / "helper/orchestrator.py",
        res / "helper/downloader.py",
        res / "helper/doc_render.py",
        res / "helper/doc_export.py",
        res / "helper/manifest.json",
        res / "Runtime/Python-doc/bin/python3.12",
        res / "Runtime/Python-mlx/bin/python3.12",
    ]
    for p in required:
        if not p.exists():
            raise RuntimeError(f"missing bundled file: {p}")
    # Quick import check from the actual signed bundle. Never write bytecode into the bundle.
    env = os.environ.copy()
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env["PYTHONNOUSERSITE"] = "1"
    out = run([
        str(res / "Runtime/Python-doc/bin/python3.12"), "-c",
        "import paddle, paddleocr, paddlex, docx, reportlab; print(paddle.__version__, paddleocr.__version__, paddlex.__version__)"
    ], env=env).stdout.strip()
    print(f"[ok] bundled doc runtime imports: {out}")
    out = run([
        str(res / "Runtime/Python-mlx/bin/python3.12"), "-c",
        "import importlib.metadata as m, mlx.core as mx; print(m.version('mlx-vlm'), mx.metal.is_available())"
    ], env=env).stdout.strip()
    print(f"[ok] bundled mlx runtime imports: {out}")
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", str(APP)])
    print("[ok] signature still valid after runtime import checks (no writes into bundle)")


def check_dmg() -> None:
    if not DMG.is_file():
        raise RuntimeError(f"missing DMG: {DMG}")
    result = None
    for attempt in range(3):
        try:
            # Let hdiutil pick the mount point. Assigning a mount point inside
            # a per-user temp directory can fail on headless CI runners.
            result = run([
                "/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-plist", str(DMG)
            ])
            break
        except RuntimeError:
            if attempt == 2:
                raise
            time.sleep(2)
    assert result is not None
    info = plistlib.loads(result.stdout.encode("utf-8"))
    mount = None
    for entity in info.get("system-entities", []):
        mount_point = entity.get("mount-point")
        if mount_point:
            mount = Path(mount_point)
            break
    if mount is None:
        raise RuntimeError("hdiutil attach did not return a mount point")
    try:
        names = sorted(p.name for p in mount.iterdir())
        for wanted in ("PaddleOCR.app", "卸载 PaddleOCR.app", "Applications", "安装说明.txt"):
            if wanted not in names:
                raise RuntimeError(f"missing in DMG: {wanted} (found {names})")
        check_app(mount / "PaddleOCR.app", "com.haodoc.paddleocr", "PaddleOCRMac", allow_precompiled_pyc=True)
        check_app(mount / "卸载 PaddleOCR.app", "com.haodoc.paddleocr.uninstaller", "PaddleOCRUninstaller")
        print(f"[ok] DMG mounts correctly: {names}")
    finally:
        subprocess.run(["/usr/bin/hdiutil", "detach", str(mount), "-quiet"], check=False)

def main() -> int:
    check_manifest()
    check_app(APP, "com.haodoc.paddleocr", "PaddleOCRMac", allow_precompiled_pyc=True)
    check_app(UNINSTALLER, "com.haodoc.paddleocr.uninstaller", "PaddleOCRUninstaller")
    check_bundle_content()
    check_dmg()
    digest = sha256(DMG)
    print(f"[ok] DMG sha256: {digest}")
    if OUTPUT_DMG is not None and OUTPUT_DMG.is_file():
        out_digest = sha256(OUTPUT_DMG)
        if digest != out_digest:
            raise RuntimeError("outputs DMG copy does not match dist DMG")
        print(f"[ok] outputs copy matches: {OUTPUT_DMG}")
    print("ALL CHECKS PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
