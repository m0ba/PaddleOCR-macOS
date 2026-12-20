#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
DIST = ROOT / "dist"
ARTIFACTS = ROOT / "artifacts"
VERSION = os.environ.get("PADDLEOCR_VERSION") or (ROOT / "VERSION").read_text("utf-8").strip()
BUNDLE_ID = "com.haodoc.paddleocr"
UNINSTALLER_ID = "com.haodoc.paddleocr.uninstaller"
APP_NAME = "PaddleOCR"
UNINSTALLER_NAME = "卸载 PaddleOCR"


def run(cmd, cwd=None, check=True, capture=False):
    print("+", " ".join(str(x) for x in cmd), flush=True)
    kwargs = dict(cwd=str(cwd) if cwd else None, check=check)
    if capture:
        kwargs["capture_output"] = True
        kwargs["text"] = True
    else:
        kwargs["stdout"] = None
        kwargs["stderr"] = None
    return subprocess.run(cmd, **kwargs)


def make_icns(source_png: Path, out_icns: Path, tmp: Path) -> None:
    iconset = tmp / (out_icns.stem + ".iconset")
    if iconset.exists():
        shutil.rmtree(iconset)
    iconset.mkdir(parents=True)
    mapping = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]
    for name, size in mapping:
        run(["/usr/bin/sips", "-z", str(size), str(size), str(source_png), "--out", str(iconset / name)], capture=True)
    out_icns.parent.mkdir(parents=True, exist_ok=True)
    run(["/usr/bin/iconutil", "-c", "icns", str(iconset), "-o", str(out_icns)])


def rsync_dir(src: Path, dst: Path, extra_excludes=()) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        "/usr/bin/rsync", "-a",
        "--exclude", "__pycache__",
        "--exclude", "*.pyc",
        "--exclude", ".DS_Store",
    ]
    for e in extra_excludes:
        cmd += ["--exclude", e]
    cmd += [str(src) + "/", str(dst) + "/"]
    run(cmd, capture=True)


def write_plist(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        plistlib.dump(data, f, sort_keys=False)


def warm_bytecode(app: Path, tmp_dir: Path) -> None:
    """Precompile only the Python modules needed on the hot startup path.
    This saves ~6 s at first launch. The resulting `.pyc` files are created
    before signing; the app runs with PYTHONDONTWRITEBYTECODE=1 so it never
    writes into its signed bundle later.
    """
    res = app / "Contents" / "Resources" / "Runtime"
    env = os.environ.copy()
    env.pop("PYTHONDONTWRITEBYTECODE", None)
    env.pop("PYTHONPYCACHEPREFIX", None)
    env["PYTHONNOUSERSITE"] = "1"
    env["TMPDIR"] = str(tmp_dir) + "/"
    env["HOME"] = str(tmp_dir)
    for rel, code in (
        ("Python-doc/bin/python3.12", "from paddleocr import PaddleOCRVL; import pypdfium2, requests"),
        ("Python-mlx/bin/python3.12", "import mlx_vlm.server; import mlx_vlm.generate"),
    ):
        py = res / rel
        print(f"+ precompile {py}", flush=True)
        cp = subprocess.run([str(py), "-c", code], env=env, text=True, capture_output=True)
        if cp.returncode != 0:
            raise RuntimeError(f"bytecode precompile failed for {py}:\n{cp.stdout}\n{cp.stderr}")
    pyc_count = sum(1 for _ in res.rglob("*.pyc"))
    pyc_bytes = sum(p.stat().st_size for p in res.rglob("*.pyc"))
    print(f"  precompiled {pyc_count} modules, {pyc_bytes / 1e6:.1f} MB", flush=True)


def make_main_app(tmp_icons: Path) -> Path:
    app = BUILD / f"{APP_NAME}.app"
    if app.exists():
        shutil.rmtree(app)
    contents = app / "Contents"
    macos = contents / "MacOS"
    resources = contents / "Resources"
    macos.mkdir(parents=True)
    resources.mkdir(parents=True)

    # SwiftPM release executable
    exe_src = ROOT / "swift/.build/release/PaddleOCRMac"
    if not exe_src.is_file():
        raise RuntimeError("Swift executable is missing; run `swift build -c release` first")
    shutil.copy2(exe_src, macos / "PaddleOCRMac")
    os.chmod(macos / "PaddleOCRMac", 0o755)

    make_icns(ARTIFACTS / "icons/AppIcon_1024.png", resources / "AppIcon.icns", tmp_icons)

    # Helper scripts and manifest (keep only allow-listed runtime files)
    helper_dst = resources / "helper"
    helper_dst.mkdir(parents=True)
    for name in ("orchestrator.py", "downloader.py", "doc_render.py", "doc_export.py", "manifest.json"):
        shutil.copy2(ROOT / "helper" / name, helper_dst / name)

    # Relocatable Python runtime copies, installed only inside the app bundle.
    runtime_dst = resources / "Runtime"
    rsync_dir(ROOT / "runtime/Python-doc", runtime_dst / "Python-doc")
    rsync_dir(ROOT / "runtime/Python-mlx", runtime_dst / "Python-mlx")

    # Ensure Python entrypoints remain executable.
    for pyrel in ("Python-doc/bin/python3.12", "Python-mlx/bin/python3.12"):
        p = runtime_dst / pyrel
        if not p.exists():
            raise RuntimeError(f"Missing runtime entrypoint: {p}")
        os.chmod(p, 0o755)

    info = {
        "CFBundleDevelopmentRegion": "zh_CN",
        "CFBundleDisplayName": APP_NAME,
        "CFBundleExecutable": "PaddleOCRMac",
        "CFBundleIconFile": "AppIcon",
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": APP_NAME,
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": VERSION,
        "CFBundleVersion": "1",
        "LSApplicationCategoryType": "public.app-category.productivity",
        "LSMinimumSystemVersion": "14.0",
        "NSHighResolutionCapable": True,
        "NSPrincipalClass": "NSApplication",
        "NSCameraUsageDescription": "PaddleOCR 使用摄像头或网络视频拍摄待识别文档；画面只在本机处理，不会上传或录制。",
        "NSCameraUseExternalDeviceType": True,
        "NSCameraUseContinuityCameraDeviceType": True,
        "NSAppTransportSecurity": {
            "NSAllowsArbitraryLoads": True,
            "NSAllowsLocalNetworking": True,
        },
        "NSHumanReadableCopyright": "PaddleOCR-VL-1.8 (Apache-2.0). Local macOS UI © 2026. Author: Hao.",
        "CFBundleDocumentTypes": [
            {
                "CFBundleTypeName": "PDF Document",
                "CFBundleTypeRole": "Viewer",
                "LSHandlerRank": "Alternate",
                "LSItemContentTypes": ["com.adobe.pdf"],
            },
            {
                "CFBundleTypeName": "Image",
                "CFBundleTypeRole": "Viewer",
                "LSHandlerRank": "Alternate",
                "LSItemContentTypes": ["public.png", "public.jpeg", "public.tiff", "org.webmproject.webp", "com.microsoft.bmp"],
            },
        ],
    }
    write_plist(contents / "Info.plist", info)
    (contents / "PkgInfo").write_text("APPL????", encoding="ascii")

    # Do not ship dev/build artifacts inside the app.
    for junk in contents.rglob(".DS_Store"):
        junk.unlink(missing_ok=True)
    warm_bytecode(app, tmp_icons)
    return app


def make_uninstaller_app(tmp_icons: Path) -> Path:
    app = BUILD / f"{UNINSTALLER_NAME}.app"
    if app.exists():
        shutil.rmtree(app)
    contents = app / "Contents"
    macos = contents / "MacOS"
    resources = contents / "Resources"
    macos.mkdir(parents=True)
    resources.mkdir(parents=True)

    exe_src = ROOT / "swift/.build/release/PaddleOCRUninstaller"
    if not exe_src.is_file():
        raise RuntimeError("Uninstaller executable missing")
    shutil.copy2(exe_src, macos / "PaddleOCRUninstaller")
    os.chmod(macos / "PaddleOCRUninstaller", 0o755)

    make_icns(ARTIFACTS / "icons/Uninstaller_1024.png", resources / "AppIcon.icns", tmp_icons)

    info = {
        "CFBundleDevelopmentRegion": "zh_CN",
        "CFBundleDisplayName": UNINSTALLER_NAME,
        "CFBundleExecutable": "PaddleOCRUninstaller",
        "CFBundleIconFile": "AppIcon",
        "CFBundleIdentifier": UNINSTALLER_ID,
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "PaddleOCR Uninstaller",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": VERSION,
        "CFBundleVersion": "1",
        "LSApplicationCategoryType": "public.app-category.utilities",
        "LSMinimumSystemVersion": "14.0",
        "NSHighResolutionCapable": True,
        "NSPrincipalClass": "NSApplication",
    }
    write_plist(contents / "Info.plist", info)
    (contents / "PkgInfo").write_text("APPL????", encoding="ascii")
    return app


def sign_app(app: Path) -> None:
    # Ad-hoc signing is required for Apple Silicon. For public distribution a
    # Developer ID + notarization can be substituted without changing layout.
    run(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(app)], capture=False)
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app)], capture=True)


def make_dmg(app: Path, uninstaller: Path) -> Path:
    staging = BUILD / "dmg-staging"
    if staging.exists():
        shutil.rmtree(staging)
    staging.mkdir(parents=True)
    run(["/usr/bin/ditto", str(app), str(staging / app.name)])
    run(["/usr/bin/ditto", str(uninstaller), str(staging / uninstaller.name)])
    notes = (ROOT / "packaging/安装说明.txt").read_text("utf-8")
    notes = re.sub(r"(版本 )\d+\.\d+\.\d+", rf"\g<1>{VERSION}", notes, count=1)
    (staging / "安装说明.txt").write_text(notes, encoding="utf-8")
    os.symlink("/Applications", staging / "Applications")
    DIST.mkdir(parents=True, exist_ok=True)
    dmg = DIST / f"PaddleOCR-{VERSION}.dmg"
    if dmg.exists():
        dmg.unlink()
    run([
        "/usr/bin/hdiutil", "create",
        "-volname", "PaddleOCR",
        "-srcfolder", str(staging),
        "-ov", "-format", "UDZO",
        str(dmg),
    ])
    return dmg


def main() -> int:
    t0 = time.time()
    # 1. Swift release build
    run(["/usr/bin/env", "swift", "build", "-c", "release"], cwd=ROOT / "swift")
    # Make sure icons exist
    if not (ARTIFACTS / "icons/AppIcon_1024.png").is_file():
        run(["/usr/bin/env", "swift", "scripts/make_icons.swift", str(ARTIFACTS / "icons/AppIcon_1024.png"), "app"], cwd=ROOT)
    if not (ARTIFACTS / "icons/Uninstaller_1024.png").is_file():
        run(["/usr/bin/env", "swift", "scripts/make_icons.swift", str(ARTIFACTS / "icons/Uninstaller_1024.png"), "uninstall"], cwd=ROOT)

    tmp_icons = BUILD / "icons-work"
    if tmp_icons.exists():
        shutil.rmtree(tmp_icons)
    tmp_icons.mkdir(parents=True)

    print("== Building app bundle ==", flush=True)
    app = make_main_app(tmp_icons)
    print("== Building uninstaller bundle ==", flush=True)
    uninstaller = make_uninstaller_app(tmp_icons)

    print("== Signing (ad-hoc) ==", flush=True)
    sign_app(app)
    sign_app(uninstaller)

    print("== Creating DMG ==", flush=True)
    dmg = make_dmg(app, uninstaller)
    shutil.rmtree(BUILD / "dmg-staging", ignore_errors=True)
    shutil.rmtree(tmp_icons, ignore_errors=True)

    total_size = sum(p.stat().st_size for p in app.rglob("*") if p.is_file())
    summary = {
        "version": VERSION,
        "app": str(app),
        "uninstaller": str(uninstaller),
        "dmg": str(dmg),
        "dmg_bytes": dmg.stat().st_size,
        "app_bytes": total_size,
        "elapsed_seconds": round(time.time() - t0, 2),
    }
    (ARTIFACTS / "build_summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2), "utf-8")
    print(json.dumps(summary, ensure_ascii=False, indent=2), flush=True)
    # Optionally copy the DMG to an explicit output directory (used by local
    # release scripts or downstream packaging pipelines).
    override = os.environ.get("PADDLEOCR_OUTPUT_DIR", "").strip()
    if override:
        outputs = Path(override)
        outputs.mkdir(parents=True, exist_ok=True)
        final_dmg = outputs / dmg.name
        shutil.copy2(dmg, final_dmg)
        print("OUTPUT", final_dmg, flush=True)
    else:
        print("OUTPUT", dmg, flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
