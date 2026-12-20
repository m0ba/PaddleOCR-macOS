#!/usr/bin/env python3
"""Controlled, resumable model downloader for PaddleOCR Mac.

All files are allow-listed in manifest.json and verified with SHA-256.
Nothing is written outside the configured data root.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import tarfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional

import requests

CHUNK = 1024 * 1024
USER_AGENT = "PaddleOCRMac/1.0 (+local)"


class DownloadCancelled(Exception):
    pass


class DownloadError(RuntimeError):
    pass


@dataclass
class Progress:
    component: str
    phase: str
    completed: int
    total: int
    current_file: str = ""
    message: str = ""

    def as_dict(self) -> dict:
        return {
            "component": self.component,
            "phase": self.phase,
            "completed": self.completed,
            "total": self.total,
            "current_file": self.current_file,
            "message": self.message,
        }


def load_manifest(base_dir: Path) -> dict:
    with open(base_dir / "manifest.json", "r", encoding="utf-8") as f:
        return json.load(f)


def sha256_file(path: Path, cancel_check: Optional[Callable[[], None]] = None) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            if cancel_check:
                cancel_check()
            chunk = f.read(CHUNK)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _version_hash(payload_obj) -> str:
    payload = json.dumps(payload_obj, sort_keys=True, ensure_ascii=False).encode("utf-8")
    return hashlib.sha256(payload).hexdigest()[:16]


def component_version(spec: dict) -> str:
    """Stable content fingerprint: ignores titles/notes/source URLs."""
    return _version_hash({k: spec[k] for k in ("repo", "files", "archive") if k in spec})


def legacy_component_version(spec: dict) -> str:
    """v1.0 hash (whole spec) so existing installations remain recognized."""
    return _version_hash(spec)


def valid_component_versions(spec: dict) -> set[str]:
    return {component_version(spec), legacy_component_version(spec)}


def _state_path(data_root: Path) -> Path:
    return data_root / "models" / "installed.json"


def load_state(data_root: Path) -> dict:
    path = _state_path(data_root)
    if not path.is_file():
        return {"components": {}}
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        if not isinstance(data, dict):
            return {"components": {}}
        data.setdefault("components", {})
        return data
    except Exception:
        return {"components": {}}


def save_state(data_root: Path, state: dict) -> None:
    path = _state_path(data_root)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".json.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(state, f, ensure_ascii=False, indent=2, sort_keys=True)
    os.replace(tmp, path)


def component_files(spec: dict) -> list[dict]:
    if "files" in spec:
        return list(spec["files"])
    archive = spec.get("archive")
    if archive:
        return [{"path": archive["name"], "size": archive["size"], "sha256": archive["sha256"]}]
    return []


def component_dir(data_root: Path, name: str) -> Path:
    return data_root / "models" / name


def _all_files_present(data_root: Path, name: str, spec: dict) -> bool:
    root = component_dir(data_root, name)
    if "files" in spec:
        for item in spec["files"]:
            p = root / item["path"]
            if not p.is_file() or p.stat().st_size != item["size"]:
                return False
        return True
    # tarball component
    return (root / "bundle.json").is_file()


def installed_status(data_root: Path, manifest: dict) -> dict:
    state = load_state(data_root)
    out = {}
    for name, spec in manifest["components"].items():
        rec = state["components"].get(name, {})
        version = component_version(spec)
        versions = valid_component_versions(spec)
        files_present = _all_files_present(data_root, name, spec)
        installed = bool(rec.get("version") in versions and files_present)
        out[name] = {
            "title": spec.get("title", name),
            "installed": installed,
            "version": version,
            "installed_version": rec.get("version"),
            "source": rec.get("source"),
            "installed_at": rec.get("installed_at"),
            "path": str(component_dir(data_root, name)),
            "expected_bytes": sum(f["size"] for f in component_files(spec)),
        }
    return out


def _download_file(
    url: str,
    dest: Path,
    part_dir: Path,
    expected_size: int,
    expected_sha: str,
    component: str,
    total: int,
    base_completed: int,
    emit: Callable[[Progress], None],
    cancel_event,
) -> int:
    """Download a single file with resume, verify hash, and atomically install it."""
    part_dir.mkdir(parents=True, exist_ok=True)
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = part_dir / (dest.name + ".part")

    def check_cancel():
        if cancel_event is not None and cancel_event.is_set():
            raise DownloadCancelled()

    # Fast path: already installed with the right size and hash.
    if dest.is_file() and dest.stat().st_size == expected_size:
        emit(Progress(component, "verify", base_completed + expected_size, total, dest.name))
        if sha256_file(dest, check_cancel) == expected_sha:
            emit(Progress(component, "already", base_completed + expected_size, total, dest.name))
            return expected_size

    existing = part.stat().st_size if part.is_file() else 0
    if existing > expected_size:
        part.unlink(missing_ok=True)
        existing = 0

    if existing == expected_size and existing > 0:
        if sha256_file(part, check_cancel) == expected_sha:
            os.replace(part, dest)
            emit(Progress(component, "verify", base_completed + expected_size, total, dest.name))
            return expected_size
        part.unlink(missing_ok=True)
        existing = 0

    headers = {"User-Agent": USER_AGENT}
    if existing:
        headers["Range"] = f"bytes={existing}-"

    with requests.get(url, headers=headers, stream=True, timeout=(20, 180), allow_redirects=True) as r:
        if r.status_code == 416 and existing == expected_size:
            pass
        elif r.status_code not in (200, 206):
            raise DownloadError(f"HTTP {r.status_code} while downloading {url}")
        elif existing and r.status_code != 206:
            # Server ignored Range: start over.
            part.unlink(missing_ok=True)
            existing = 0
        mode = "ab" if existing else "wb"
        downloaded = existing
        last_emit = 0.0
        with open(part, mode) as f:
            for chunk in r.iter_content(CHUNK):
                check_cancel()
                if not chunk:
                    continue
                f.write(chunk)
                downloaded += len(chunk)
                now = time.monotonic()
                if now - last_emit >= 0.25 or downloaded >= expected_size:
                    emit(Progress(component, "download", base_completed + min(downloaded, expected_size), total, dest.name))
                    last_emit = now

    check_cancel()
    if part.stat().st_size != expected_size:
        raise DownloadError(
            f"Size mismatch for {dest.name}: expected {expected_size}, got {part.stat().st_size}"
        )
    emit(Progress(component, "verify", base_completed + expected_size, total, dest.name))
    actual = sha256_file(part, check_cancel)
    if actual != expected_sha:
        part.unlink(missing_ok=True)
        raise DownloadError(
            f"SHA-256 mismatch for {dest.name}: expected {expected_sha}, got {actual}"
        )
    os.replace(part, dest)
    return expected_size


def _safe_extract_tar(archive_path: Path, dest_root: Path, strip_components: int, cancel_event) -> None:
    dest_root.mkdir(parents=True, exist_ok=True)
    tmp_root = dest_root.with_name(dest_root.name + ".extracting")
    if tmp_root.exists():
        shutil.rmtree(tmp_root)
    tmp_root.mkdir(parents=True)

    allowed_suffixes = {".json", ".safetensors"}
    try:
        with tarfile.open(archive_path, "r:gz") as tf:
            for member in tf:
                if cancel_event is not None and cancel_event.is_set():
                    raise DownloadCancelled()
                parts = Path(member.name).parts
                if not parts or member.name.startswith("/") or ".." in parts:
                    raise DownloadError(f"Unsafe path in archive: {member.name}")
                rel_parts = parts[strip_components:]
                if not rel_parts:
                    continue
                if not (member.isdir() or member.isfile()):
                    raise DownloadError(f"Unsupported archive entry: {member.name}")
                if member.isfile() and Path(rel_parts[-1]).suffix not in allowed_suffixes:
                    continue
                target = tmp_root.joinpath(*rel_parts)
                if member.isdir():
                    target.mkdir(parents=True, exist_ok=True)
                else:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    src = tf.extractfile(member)
                    if src is None:
                        raise DownloadError(f"Unable to read {member.name}")
                    with open(target, "wb") as out:
                        shutil.copyfileobj(src, out)
        if not (tmp_root / "bundle.json").is_file():
            raise DownloadError("Post-processing bundle is missing bundle.json")
        if dest_root.exists():
            shutil.rmtree(dest_root)
        os.replace(tmp_root, dest_root)
    finally:
        if tmp_root.exists():
            shutil.rmtree(tmp_root, ignore_errors=True)


def download_component(
    manifest: dict,
    data_root: Path,
    name: str,
    source: str,
    emit: Callable[[Progress], None],
    cancel_event=None,
) -> dict:
    if name not in manifest["components"]:
        raise DownloadError(f"Unknown component: {name}")
    if source not in ("cn", "global"):
        raise DownloadError(f"Unknown source: {source}")
    spec = manifest["components"][name]
    src_spec = spec["sources"][source]
    files = component_files(spec)
    total = sum(f["size"] for f in files)
    installed_dir = component_dir(data_root, name)
    download_dir = data_root / "downloads" / name
    download_dir.mkdir(parents=True, exist_ok=True)

    # If everything is already installed (and state says current), skip hashing the big files.
    state = load_state(data_root)
    rec = state["components"].get(name, {})
    version = component_version(spec)
    if rec.get("version") in valid_component_versions(spec) and _all_files_present(data_root, name, spec):
        emit(Progress(name, "already", total, total, message="already installed"))
        return {"component": name, "installed": True, "skipped": True, "bytes": total}

    emit(Progress(name, "start", 0, total, message=f"source={source}"))
    completed_base = 0

    if src_spec.get("type") == "model_files":
        base = src_spec["base"].rstrip("/") + "/"
        for item in files:
            rel = item["path"]
            dest = installed_dir / rel
            url = base + rel
            _download_file(
                url=url,
                dest=dest,
                part_dir=download_dir,
                expected_size=item["size"],
                expected_sha=item["sha256"],
                component=name,
                total=total,
                base_completed=completed_base,
                emit=emit,
                cancel_event=cancel_event,
            )
            completed_base += item["size"]
    elif src_spec.get("type") == "tarball":
        archive = spec["archive"]
        dest_archive = download_dir / archive["name"]
        _download_file(
            url=src_spec["base"],
            dest=dest_archive,
            part_dir=download_dir,
            expected_size=archive["size"],
            expected_sha=archive["sha256"],
            component=name,
            total=total,
            base_completed=0,
            emit=emit,
            cancel_event=cancel_event,
        )
        emit(Progress(name, "extract", total, total, message="extracting post-processing bundle"))
        _safe_extract_tar(dest_archive, installed_dir, int(src_spec.get("strip_components", 0)), cancel_event)
        dest_archive.unlink(missing_ok=True)
    else:
        raise DownloadError(f"Unsupported source type: {src_spec.get('type')}")

    state = load_state(data_root)
    state["components"][name] = {
        "version": version,
        "title": spec.get("title", name),
        "source": source,
        "installed_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "bytes": total,
    }
    save_state(data_root, state)
    emit(Progress(name, "done", total, total, message="installed"))
    return {"component": name, "installed": True, "skipped": False, "bytes": total}


def verify_component(manifest: dict, data_root: Path, name: str, emit=None, cancel_event=None) -> dict:
    spec = manifest["components"][name]
    total = sum(f["size"] for f in component_files(spec))
    completed = 0
    if "files" in spec:
        for item in spec["files"]:
            p = component_dir(data_root, name) / item["path"]
            if not p.is_file():
                return {"component": name, "ok": False, "error": f"missing {item['path']}"}
            if p.stat().st_size != item["size"]:
                return {"component": name, "ok": False, "error": f"size mismatch {item['path']}"}
            actual = sha256_file(p, (lambda: (_ for _ in ()).throw(DownloadCancelled())) if (cancel_event and cancel_event.is_set()) else None)
            if actual != item["sha256"]:
                return {"component": name, "ok": False, "error": f"hash mismatch {item['path']}"}
            completed += item["size"]
            if emit:
                emit(Progress(name, "verify", completed, total, item["path"]))
        return {"component": name, "ok": True, "bytes": total}
    root = component_dir(data_root, name)
    if not (root / "bundle.json").is_file():
        return {"component": name, "ok": False, "error": "missing bundle.json"}
    return {"component": name, "ok": True, "bytes": total}
