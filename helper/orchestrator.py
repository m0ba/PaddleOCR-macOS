#!/usr/bin/env python3
"""PaddleOCR Mac local helper orchestrator.

Speaks newline-delimited JSON over stdin/stdout. All logs go to stderr; the
original stdout fd is reserved exclusively for protocol messages.

The helper owns:
- controlled model downloads into one data root;
- the MLX-VLM server child process bound only to 127.0.0.1;
- PDF page rendering and PP-DocLayoutV4 + PaddleOCR-VL-1.8 processing;
- streaming per-page results and final Markdown/JSON files.
"""
from __future__ import annotations

import argparse
import json
import logging
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import uuid
from pathlib import Path
from typing import Any, Optional

# Reserve fd 1 for JSON protocol messages and send all regular prints to stderr.
_PROTO_FD = os.dup(1)
os.dup2(2, 1)
PROTO = os.fdopen(_PROTO_FD, "w", encoding="utf-8", buffering=1)

SCRIPT_DIR = Path(__file__).resolve().parent


def emit(obj: dict[str, Any]) -> None:
    obj = dict(obj)
    obj.setdefault("ts", time.time())
    try:
        PROTO.write(json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n")
        PROTO.flush()
    except Exception:
        pass


def log_exception(prefix: str) -> None:
    sys.stderr.write(f"[orchestrator] {prefix}\n")
    traceback.print_exc(file=sys.stderr)
    sys.stderr.flush()


class Cancelled(RuntimeError):
    pass


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def dir_size(path: Path) -> int:
    total = 0
    if not path.exists():
        return 0
    for root, dirs, files in os.walk(path):
        for name in files:
            try:
                total += os.path.getsize(os.path.join(root, name))
            except OSError:
                pass
    return total


def file_count(path: Path) -> int:
    count = 0
    if not path.exists():
        return 0
    for _, _, files in os.walk(path):
        count += len(files)
    return count


def safe_join(base: Path, *parts: str) -> Path:
    candidate = base.joinpath(*parts)
    return candidate


class OrcaEngine:
    def __init__(self, args):
        self.args = args
        self.data_root = Path(args.data_root).expanduser().resolve()
        self.manifest_dir = Path(args.manifest_dir).expanduser().resolve()
        self.doc_python = Path(args.doc_python).expanduser().resolve()
        self.mlx_python = Path(args.mlx_python).expanduser().resolve()
        self.doc_script_dir = self.manifest_dir
        self.logs_dir = self.data_root / "logs"
        self.temp_dir = self.data_root / "temp"
        self.cache_dir = self.data_root / "cache"
        self.models_dir = self.data_root / "models"
        self.downloads_dir = self.data_root / "downloads"
        self.outputs_dir = self.data_root / "outputs"

        for d in (
            self.data_root,
            self.logs_dir,
            self.temp_dir / "jobs",
            self.cache_dir,
            self.models_dir,
            self.downloads_dir,
            self.outputs_dir,
            self.data_root / "home",
            self.data_root / "hf" / "hub",
            self.data_root / "modelscope",
            self.data_root / "paddlex",
            self.data_root / "cache" / "mpl",
            self.data_root / "cache" / "metal",
        ):
            d.mkdir(parents=True, exist_ok=True)

        # Force every library cache/temp write into the single data root.
        self.env = os.environ.copy()
        self.env.update(
            {
                "HOME": str(self.data_root / "home"),
                "PYTHONNOUSERSITE": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
                "HF_HOME": str(self.data_root / "hf"),
                "HUGGINGFACE_HUB_CACHE": str(self.data_root / "hf" / "hub"),
                "HF_HUB_CACHE": str(self.data_root / "hf" / "hub"),
                "HF_HUB_DISABLE_TELEMETRY": "1",
                "MODELSCOPE_CACHE": str(self.data_root / "modelscope"),
                "MODELSCOPE_DISABLE_TELEMETRY": "1",
                "PADDLE_PDX_CACHE_HOME": str(self.data_root / "paddlex"),
                "PADDLE_PDX_MODEL_SOURCE": self.load_source_env(),
                "PADDLE_PDX_DISABLE_MODEL_SOURCE_CHECK": "True",
                "PADDLEX_DOC_POSTPROCESS_MODELS": str(self.models_dir / "postprocess"),
                "PADDLEOCR_DOC_POSTPROCESS_MODELS": str(self.models_dir / "postprocess"),
                "XDG_CACHE_HOME": str(self.data_root / "cache"),
                "TMPDIR": str(self.temp_dir) + "/",
                "MPLCONFIGDIR": str(self.cache_dir / "mpl"),
                "MLX_METAL_CACHE": str(self.cache_dir / "metal"),
                "TOKENIZERS_PARALLELISM": "false",
                "NO_PROXY": "127.0.0.1,localhost",
                "no_proxy": "127.0.0.1,localhost",
                "DO_NOT_TRACK": "1",
            }
        )
        os.environ.update(self.env)

        self.current_lock = threading.Lock()
        self.current_job: Optional[dict] = None
        self.cancel_event: Optional[threading.Event] = None
        self.server_proc: Optional[subprocess.Popen] = None
        self.server_url: Optional[str] = None
        self.server_model_dir: Optional[Path] = None
        self.server_num_seqs: int = 1
        self.pipeline = None
        self.pipeline_key = None
        self.pipeline_lock = threading.RLock()
        self.warm_thread: Optional[threading.Thread] = None
        self.warm_cancel_event: Optional[threading.Event] = None
        self.pending_warm_cmd: Optional[dict] = None
        self.warm_key = None
        self.shutdown_event = threading.Event()
        self._pending_shutdown = False

    def load_config(self) -> dict:
        cfg = self.data_root / "config.json"
        if cfg.is_file():
            try:
                data = json.loads(cfg.read_text("utf-8"))
                if isinstance(data, dict):
                    return data
            except Exception:
                pass
        return {}

    def save_config(self, updates: dict) -> dict:
        data = self.load_config()
        data.update(updates)
        cfg = self.data_root / "config.json"
        tmp = cfg.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), "utf-8")
        os.replace(tmp, cfg)
        return data

    def load_source_env(self) -> str:
        source = self.load_config().get("source", "cn")
        return "modelscope" if source == "cn" else "huggingface"

    def save_source(self, source: str) -> None:
        self.save_config({"source": "global" if source == "global" else "cn"})
        os.environ["PADDLE_PDX_MODEL_SOURCE"] = self.load_source_env()

    def profiles(self) -> list[dict]:
        return list(self.manifest.get("profiles") or [])

    def profile_by_id(self, profile_id: Optional[str] = None) -> dict:
        profiles = self.profiles()
        if not profiles:
            raise RuntimeError("模型清单缺少 profiles 配置")
        if profile_id:
            for p in profiles:
                if p.get("id") == profile_id:
                    return p
        active = self.load_config().get("profile")
        for p in profiles:
            if p.get("id") == active:
                return p
        for p in profiles:
            if p.get("recommended"):
                return p
        return profiles[0]

    def active_profile_id(self) -> str:
        return str(self.profile_by_id(None).get("id"))

    @staticmethod
    def profile_component_ids(profile: dict) -> list[str]:
        out: list[str] = []
        for key in ("vlm", "layout", "postprocess"):
            comp = profile.get(key)
            if comp and comp not in out:
                out.append(comp)
        return out

    def profiles_payload(self) -> tuple[list[dict], str]:
        from downloader import installed_status

        status = installed_status(self.data_root, self.manifest)
        active = self.active_profile_id()
        out = []
        for p in self.profiles():
            comps = self.profile_component_ids(p)
            total = sum(int(status.get(c, {}).get("expected_bytes", 0)) for c in comps)
            missing = [c for c in comps if not status.get(c, {}).get("installed")]
            installed_bytes = sum(int(status.get(c, {}).get("expected_bytes", 0)) for c in comps if status.get(c, {}).get("installed"))
            item = dict(p)
            item.update({
                "components": comps,
                "installed": len(missing) == 0,
                "missing": missing,
                "total_bytes": total,
                "installed_bytes": installed_bytes,
                "active": p.get("id") == active,
            })
            out.append(item)
        return out, active

    @property
    def manifest(self) -> dict:
        from downloader import load_manifest

        return load_manifest(self.manifest_dir)

    def emit(self, obj: dict[str, Any]) -> None:
        job = self.current_job
        if job and "job_id" in job and "job_id" not in obj:
            obj["job_id"] = job["job_id"]
        emit(obj)

    def _check_cancel(self):
        if self.cancel_event is not None and self.cancel_event.is_set():
            raise Cancelled()
        if self.warm_cancel_event is not None and self.warm_cancel_event.is_set():
            raise Cancelled()

    def _busy(self) -> bool:
        with self.current_lock:
            return self.current_job is not None

    def _start_job(self, kind: str, job_id: str) -> tuple[threading.Event, threading.Thread]:
        cancel_event = threading.Event()
        with self.current_lock:
            self.current_job = {"kind": kind, "job_id": job_id}
            self.cancel_event = cancel_event
        return cancel_event, threading.current_thread()

    def _finish_job(self) -> None:
        with self.current_lock:
            self.current_job = None
            self.cancel_event = None

    def _server_healthy(self) -> bool:
        if not self.server_proc or self.server_proc.poll() is not None or not self.server_url:
            return False
        try:
            import requests

            base = self.server_url[:-3] if self.server_url.endswith("/v1") else self.server_url.rstrip("/")
            r = requests.get(base.rstrip("/") + "/health", timeout=2)
            if r.status_code != 200:
                return False
            data = r.json()
            return bool(data.get("model_ready") or data.get("loaded_model"))
        except Exception:
            return False

    def start_server(self, vlm_dir: Path, num_seqs: int = 1, vlm_title: str = "") -> str:
        vlm_dir = vlm_dir.resolve()
        num_seqs = max(1, min(4, int(num_seqs or 1)))
        if (
            self._server_healthy()
            and self.server_url
            and self.server_model_dir == vlm_dir
            and self.server_num_seqs == num_seqs
        ):
            return self.server_url
        self.stop_server()
        port = free_port()
        log_path = self.logs_dir / "mlx-server.log"
        log_f = open(log_path, "ab", buffering=0)
        cmd = [
            str(self.mlx_python),
            "-m",
            "mlx_vlm.server",
            "--model",
            str(vlm_dir),
            "--host",
            "127.0.0.1",
            "--port",
            str(port),
            "--max-num-seqs",
            str(num_seqs),
            "--log-level",
            "WARNING",
        ]
        title = vlm_title or "PaddleOCR-VL"
        self.emit(
            {
                "type": "status",
                "phase": "starting_server",
                "message": f"正在启动 Apple MLX 推理服务（{title}）…",
                "port": port,
            }
        )
        self.server_proc = subprocess.Popen(
            cmd,
            cwd=str(self.data_root),
            env=self.env,
            stdin=subprocess.DEVNULL,
            stdout=log_f,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        self.server_model_dir = vlm_dir
        self.server_num_seqs = num_seqs
        server_url = f"http://127.0.0.1:{port}/v1"
        self.server_url = server_url
        deadline = time.time() + 180
        last_note = 0.0
        import requests

        while time.time() < deadline:
            self._check_cancel()
            proc = self.server_proc
            if proc is None:
                raise Cancelled()
            if proc.poll() is not None:
                tail = self.tail_log(log_path, 4000)
                raise RuntimeError(f"MLX 推理服务启动失败（退出码 {proc.returncode}）。\n{tail}")
            try:
                r = requests.get(f"http://127.0.0.1:{port}/health", timeout=2)
                if r.status_code == 200:
                    data = r.json()
                    if data.get("model_ready") or data.get("loaded_model"):
                        self._check_cancel()
                        if self.server_proc is None:
                            raise Cancelled()
                        self.emit(
                            {
                                "type": "status",
                                "phase": "ready",
                                "message": f"{title} 模型已就绪",
                                "port": port,
                                "num_seqs": num_seqs,
                            }
                        )
                        return server_url
            except Cancelled:
                raise
            except Exception:
                pass
            now = time.time()
            if now - last_note >= 2:
                self.emit(
                    {
                        "type": "status",
                        "phase": "loading_model",
                        "message": f"正在加载 {title}（{num_seqs} 路并发）…",
                    }
                )
                last_note = now
            time.sleep(0.5)
        self.stop_server()
        raise RuntimeError("MLX 推理服务启动超时（180 秒）。")

    def stop_server(self) -> None:
        proc = self.server_proc
        self.server_proc = None
        self.server_url = None
        self.server_model_dir = None
        self.server_num_seqs = 1
        if proc is None:
            return
        try:
            proc.poll()
            if proc.returncode is None:
                try:
                    os.killpg(proc.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    proc.wait(timeout=6)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    try:
                        proc.wait(timeout=3)
                    except Exception:
                        pass
        except Exception:
            pass

    def close_pipeline(self) -> None:
        with self.pipeline_lock:
            p = self.pipeline
            self.pipeline = None
            self.pipeline_key = None
        if p is not None:
            try:
                p.close()
            except Exception:
                pass

    def stop_model_runtime(self, clear_pending: bool = True) -> None:
        """Stop the MLX server and PaddleX pipeline; also cancels an in-flight warm-up."""
        if clear_pending:
            self.pending_warm_cmd = None
        ev = self.warm_cancel_event
        if ev is not None:
            ev.set()
        self.close_pipeline()
        self.stop_server()

    def tail_log(self, path: Path, limit: int = 4000) -> str:
        try:
            data = path.read_bytes()
            return data[-limit:].decode("utf-8", "replace")
        except Exception:
            return ""

    def models_payload(self) -> dict:
        from downloader import component_files, installed_status

        manifest = self.manifest
        status = installed_status(self.data_root, manifest)
        for name, spec in manifest["components"].items():
            if "files" in spec:
                status[name]["files"] = len(spec["files"])
            else:
                status[name]["files"] = 1
        return status

    def status_payload(self) -> dict:
        packages: dict[str, str] = {}
        for env_name, python_path, items in (
            ("doc", self.doc_python, ["paddlepaddle", "paddleocr", "paddlex"]),
            ("mlx", self.mlx_python, ["mlx", "mlx-vlm", "transformers"]),
        ):
            py = str(python_path)
            if Path(py).is_file():
                code = (
                    "import importlib.metadata as m, json\n"
                    "out={}\n"
                    f"for p in {items!r}:\n"
                    "  try: out[p]=m.version(p)\n"
                    "  except Exception: out[p]='missing'\n"
                    "print(json.dumps(out))"
                )
                try:
                    out = subprocess.check_output([py, "-c", code], text=True, timeout=30)
                    packages[env_name] = json.loads(out.strip().splitlines()[-1])
                except Exception as e:
                    packages[env_name] = {"error": str(e)}
            else:
                packages[env_name] = {"error": "runtime missing"}

        usage = {
            "models": dir_size(self.models_dir),
            "downloads": dir_size(self.downloads_dir),
            "paddlex": dir_size(self.data_root / "paddlex"),
            "hf": dir_size(self.data_root / "hf"),
            "modelscope": dir_size(self.data_root / "modelscope"),
            "cache": dir_size(self.cache_dir),
            "temp": dir_size(self.temp_dir),
            "logs": dir_size(self.logs_dir),
            "outputs": dir_size(self.outputs_dir),
            "total": dir_size(self.data_root),
            "files": file_count(self.data_root),
        }
        cfg_path = self.data_root / "config.json"
        source = "cn"
        if cfg_path.is_file():
            try:
                source = json.loads(cfg_path.read_text("utf-8")).get("source", "cn")
            except Exception:
                pass
        profiles, active_profile = self.profiles_payload()
        return {
            "type": "status_result",
            "ok": True,
            "app": "PaddleOCR Mac",
            "version": self.args.app_version,
            "data_root": str(self.data_root),
            "source": source,
            "profile": active_profile,
            "profiles": profiles,
            "models": self.models_payload(),
            "packages": packages,
            "server_running": self._server_healthy(),
            "server_url": self.server_url,
            "server_num_seqs": self.server_num_seqs,
            "prewarmed": bool(self.pipeline is not None and self._server_healthy()),
            "usage": usage,
            "runtime_paths": {
                "doc_python": str(self.doc_python),
                "mlx_python": str(self.mlx_python),
            },
        }

    def _ensure_component(self, name: str) -> bool:
        from downloader import installed_status

        st = installed_status(self.data_root, self.manifest)
        return bool(st.get(name, {}).get("installed"))

    def download_worker(self, cmd: dict) -> None:
        from downloader import DownloadCancelled, Progress, download_component

        job_id = str(cmd.get("job_id") or uuid.uuid4().hex[:10])
        source = "global" if cmd.get("source") == "global" else "cn"
        components = cmd.get("components") or list(self.manifest["components"].keys())
        cancel_event = threading.Event()
        with self.current_lock:
            self.current_job = {"kind": "download", "job_id": job_id}
            self.cancel_event = cancel_event
        self.save_source(source)
        emit({"type": "job_started", "job_id": job_id, "kind": "download", "source": source, "components": components})
        try:
            manifest = self.manifest
            overall_total = sum(
                sum(f["size"] for f in (manifest["components"][c].get("files") or [manifest["components"][c]["archive"]]))
                for c in components
                if c in manifest["components"]
            )
            done_by_comp = {}
            for comp in components:
                if comp not in manifest["components"]:
                    raise RuntimeError(f"Unknown component: {comp}")

                def on_progress(p: Progress, comp=comp):
                    if cancel_event.is_set():
                        raise DownloadCancelled()
                    self.emit(
                        {
                            "type": "download_progress",
                            "component": comp,
                            "phase": p.phase,
                            "completed": p.completed,
                            "total": p.total,
                            "current_file": p.current_file,
                            "message": p.message,
                            "overall_completed": sum(done_by_comp.values()) + p.completed,
                            "overall_total": overall_total,
                        }
                    )

                res = download_component(manifest, self.data_root, comp, source, on_progress, cancel_event)
                done_by_comp[comp] = res.get("bytes", 0)
                self.emit({"type": "component_done", "component": comp, "result": res})
            self.emit({"type": "job_finished", "ok": True, "cancelled": False, "job_id": job_id})
        except DownloadCancelled:
            self.emit({"type": "job_finished", "ok": False, "cancelled": True, "job_id": job_id, "message": "已取消下载"})
        except Exception as e:
            log_exception("download failed")
            self.emit({"type": "error", "message": str(e), "detail": traceback.format_exc()[-2000:]})
            self.emit({"type": "job_finished", "ok": False, "cancelled": False, "job_id": job_id, "message": str(e)})
        finally:
            self._finish_job()

    def _prepare_page_images(self, input_path: Path, job_temp: Path, render_scale: float, max_pages: int, job_id: str) -> list[dict]:
        suffix = input_path.suffix.lower()
        image_suffixes = {".png", ".jpg", ".jpeg", ".webp", ".bmp", ".tif", ".tiff"}
        if suffix == ".pdf":
            import pypdfium2 as pdfium

            pdf = pdfium.PdfDocument(str(input_path))
            total = len(pdf)
            if max_pages and max_pages > 0:
                total = min(total, max_pages)
            self.emit({"type": "progress", "phase": "render_pdf", "completed": 0, "total": total, "message": "正在渲染 PDF 页面"})
            pages = []
            for idx in range(total):
                self._check_cancel()
                page = pdf[idx]
                bitmap = page.render(scale=max(1.0, min(float(render_scale), 4.0)))
                pil = bitmap.to_pil()
                name = f"page-{idx + 1:04d}.png"
                out = job_temp / name
                pil.save(out, "PNG")
                bitmap.close()
                page.close()
                pages.append({"index": idx, "number": idx + 1, "path": out, "display": name})
                self.emit({"type": "progress", "phase": "render_pdf", "completed": idx + 1, "total": total, "message": f"已渲染第 {idx + 1}/{total} 页"})
            pdf.close()
            return pages
        if suffix in image_suffixes:
            return [{"index": 0, "number": 1, "path": input_path, "display": input_path.name}]
        raise RuntimeError(f"不支持的文件格式：{suffix or '(无扩展名)'}。当前支持 PDF、PNG、JPG、WEBP、TIFF。")

    def _get_pipeline(self, source: str, max_concurrency: int, profile: Optional[dict] = None):
        profile = profile or self.profile_by_id(None)
        max_concurrency = max(1, min(4, int(max_concurrency or 1)))
        source = "global" if source == "global" else "cn"
        key = (str(profile.get("id")), max_concurrency, source)
        with self.pipeline_lock:
            if self.pipeline is not None and self.pipeline_key == key:
                return self.pipeline
            self._check_cancel()
            # Ensure PaddleX sees the requested source even if the user changed it in settings.
            os.environ["PADDLE_PDX_MODEL_SOURCE"] = "modelscope" if source == "cn" else "huggingface"
            from paddleocr import PaddleOCRVL

            layout_name = profile.get("layout_model_name") or "PP-DocLayoutV4"
            layout_dir = str(self.models_dir / profile["layout"])
            vlm_dir = (self.models_dir / profile["vlm"]).resolve()
            title = str(profile.get("name") or "PaddleOCR-VL")
            if self.pipeline is not None:
                old = self.pipeline
                self.pipeline = None
                self.pipeline_key = None
                try:
                    old.close()
                except Exception:
                    pass
            url = self.start_server(vlm_dir, max_concurrency, title)
            self._check_cancel()
            self.emit(
                {
                    "type": "status",
                    "phase": "loading_pipeline",
                    "message": f"正在加载 {layout_name} 版面分析模型…",
                }
            )
            pipe = PaddleOCRVL(
                pipeline_version=profile.get("pipeline_version", "v1.8"),
                layout_detection_model_dir=layout_dir,
                layout_detection_model_name=layout_name,
                vl_rec_backend="mlx-vlm-server",
                vl_rec_server_url=url,
                vl_rec_api_model_name=str(vlm_dir),
                vl_rec_max_concurrency=max_concurrency,
                use_doc_orientation_classify=False,
                use_doc_unwarping=False,
                use_layout_detection=True,
                use_chart_recognition=False,
                use_seal_recognition=False,
                use_layout_deform=False,
                use_ocr_for_image_block=False,
                merge_layout_blocks=True,
            )
            try:
                self._check_cancel()
            except Cancelled:
                try:
                    pipe.close()
                except Exception:
                    pass
                self.stop_server()
                raise
            with self.pipeline_lock:
                self.pipeline = pipe
                self.pipeline_key = key
            return pipe

    def _launch_prepare(self, cmd: dict) -> None:
        self.pending_warm_cmd = None
        t = threading.Thread(target=self.prepare_worker, args=(cmd,), daemon=True)
        self.warm_thread = t
        t.start()

    def prepare_worker(self, cmd: dict) -> None:
        """Warm the MLX server and PaddleOCR pipeline in the background."""
        from downloader import installed_status

        source = "global" if cmd.get("source") == "global" else "cn"
        max_concurrency = max(1, min(4, int(cmd.get("max_concurrency", 2) or 2)))
        profile = self.profile_by_id(cmd.get("profile_id"))
        job_started = time.time()
        key = (str(profile.get("id")), max_concurrency, source)
        self.warm_cancel_event = threading.Event()
        try:
            if self._busy():
                return
            st = installed_status(self.data_root, self.manifest)
            missing = [c for c in self.profile_component_ids(profile) if not st.get(c, {}).get("installed")]
            if missing:
                emit(
                    {
                        "type": "warm_status",
                        "phase": "skipped",
                        "message": "模型尚未下载，暂不预热",
                        "profile": profile.get("id"),
                    }
                )
                return
            if self.pipeline is not None and self.pipeline_key == key and self._server_healthy():
                emit(
                    {
                        "type": "warm_status",
                        "phase": "ready",
                        "message": "模型已预热",
                        "profile": profile.get("id"),
                        "elapsed": 0.0,
                    }
                )
                return
            emit(
                {
                    "type": "warm_status",
                    "phase": "prewarming",
                    "message": f"正在后台预热 {profile.get('name', '本地模型')}…",
                    "profile": profile.get("id"),
                }
            )
            self._get_pipeline(source, max_concurrency, profile)
            emit(
                {
                    "type": "warm_status",
                    "phase": "ready",
                    "message": "模型已预热，解析可立即开始",
                    "profile": profile.get("id"),
                    "elapsed": round(time.time() - job_started, 2),
                    "max_concurrency": max_concurrency,
                }
            )
        except Cancelled:
            self.close_pipeline()
            self.stop_server()
            emit({"type": "warm_status", "phase": "skipped", "message": "模型启动已取消"})
        except Exception as e:
            log_exception("warmup failed")
            emit(
                {
                    "type": "warm_status",
                    "phase": "error",
                    "message": f"启动失败：{e}",
                    "profile": profile.get("id") if profile else None,
                }
            )
        finally:
            self.warm_cancel_event = None
            self.warm_thread = None
            # A newer start request arrived while the previous warm-up was being cancelled.
            pending = self.pending_warm_cmd
            self.pending_warm_cmd = None
            if pending is not None and not self.shutdown_event.is_set():
                self._launch_prepare(pending)

    def process_worker(self, cmd: dict) -> None:
        from pathlib import Path as P

        job_id = str(cmd.get("job_id") or uuid.uuid4().hex[:10])
        input_path = P(cmd.get("input_path", "")).expanduser()
        output_dir = P(cmd.get("output_dir", "")).expanduser()
        source = "global" if cmd.get("source") == "global" else "cn"
        profile = self.profile_by_id(cmd.get("profile_id"))
        options = dict(cmd.get("options") or {})
        render_scale = float(options.get("render_scale", 2.0))
        use_layout_detection = bool(options.get("use_layout_detection", True))
        max_pages = int(options.get("max_pages", 0) or 0)
        merge_pages = bool(options.get("merge_pages", True))
        max_concurrency = int(options.get("max_concurrency", 1) or 1)
        use_chart = bool(options.get("use_chart_recognition", False))
        use_seal = bool(options.get("use_seal_recognition", False))
        use_deform = bool(options.get("use_layout_deform", False))

        cancel_event = threading.Event()
        with self.current_lock:
            self.current_job = {"kind": "process", "job_id": job_id}
            self.cancel_event = cancel_event
        started = time.time()
        job_dir = self.temp_dir / "jobs" / job_id
        job_dir.mkdir(parents=True, exist_ok=True)
        cleanup_job = True
        emit(
            {
                "type": "job_started",
                "job_id": job_id,
                "kind": "process",
                "input_path": str(input_path),
                "output_dir": str(output_dir),
                "source": source,
                "profile_id": profile.get("id"),
                "profile_name": profile.get("name"),
                "use_layout_detection": use_layout_detection,
            }
        )
        try:
            if not input_path.is_file():
                raise RuntimeError(f"输入文件不存在：{input_path}")
            required = self.profile_component_ids(profile)
            missing = [comp for comp in required if not self._ensure_component(comp)]
            if missing:
                raise RuntimeError("模型尚未下载：" + ", ".join(missing) + "。请先在模型页面下载当前方案所需模型。")
            self.save_source(source)
            self.save_config({"profile": profile.get("id")})
            output_dir.mkdir(parents=True, exist_ok=True)

            pages = self._prepare_page_images(input_path, job_dir, render_scale, max_pages, job_id)
            total = len(pages)
            self.emit({"type": "progress", "phase": "prepare", "completed": 0, "total": total, "message": f"准备处理 {total} 页"})

            pipeline = self._get_pipeline(source, max_concurrency, profile)
            results = []
            page_markdowns = []
            for page_info in pages:
                self._check_cancel()
                idx = int(page_info["index"])
                page_started = time.time()
                self.emit(
                    {
                        "type": "progress",
                        "phase": "recognize",
                        "page": idx + 1,
                        "completed": idx,
                        "total": total,
                        "message": f"正在识别第 {idx + 1}/{total} 页…",
                    }
                )
                last_res = None
                for res in pipeline.predict_iter(
                    str(page_info["path"]),
                    use_doc_orientation_classify=False,
                    use_doc_unwarping=False,
                    use_layout_detection=use_layout_detection,
                    use_chart_recognition=bool(use_chart and use_layout_detection),
                    use_seal_recognition=bool(use_seal and use_layout_detection),
                    use_layout_deform=bool(
                        use_deform
                        and use_layout_detection
                        and profile.get("supports_layout_deform")
                    ),
                    use_ocr_for_image_block=False,
                    merge_layout_blocks=True,
                ):
                    self._check_cancel()
                    last_res = res
                if last_res is None:
                    raise RuntimeError(f"第 {idx + 1} 页没有返回结果")
                results.append(last_res)
                try:
                    last_res.save_to_markdown(save_path=str(output_dir))
                    last_res.save_to_json(save_path=str(output_dir))
                except Exception:
                    log_exception("save page output failed (non-fatal)")
                md_obj = last_res.markdown or {}
                md_text = md_obj.get("markdown_texts", "") if isinstance(md_obj, dict) else str(md_obj)
                page_markdowns.append(md_text)
                elapsed = time.time() - page_started
                self.emit(
                    {
                        "type": "page_done",
                        "page": idx + 1,
                        "total": total,
                        "elapsed": elapsed,
                        "display": page_info["display"],
                        "markdown": md_text,
                        "output_dir": str(output_dir),
                    }
                )

            final_markdown = "\n\n".join(page_markdowns).strip()
            final_json_path = output_dir / "result.json"
            final_md_path = output_dir / "result.md"
            used_postprocess = False

            post_comp = profile.get("postprocess")
            has_postprocess = bool(post_comp) and self._ensure_component(post_comp)
            if total > 1 and merge_pages and use_layout_detection:
                try:
                    self._check_cancel()
                    self.emit({"type": "progress", "phase": "restructure", "completed": total, "total": total, "message": "正在进行跨页表格合并与标题层级整理…"})
                    inner_pipeline = getattr(pipeline, "paddlex_pipeline", pipeline)
                    kwargs = dict(
                        merge_tables=True,
                        relevel_titles=True,
                        concatenate_pages=True,
                        doc_name=input_path.stem,
                    )
                    if has_postprocess and profile.get("pipeline_version") == "v1.8":
                        kwargs["use_doc_postprocess"] = True
                    combined = list(inner_pipeline.restructure_pages(results, **kwargs))
                    if combined:
                        final_res = combined[0]
                        final_md_obj = final_res.markdown or {}
                        final_markdown = final_md_obj.get("markdown_texts", final_markdown) if isinstance(final_md_obj, dict) else str(final_md_obj)
                        final_res.save_to_markdown(save_path=str(final_md_path))
                        final_res.save_to_json(save_path=str(final_json_path))
                        used_postprocess = has_postprocess and profile.get("pipeline_version") == "v1.8"
                except Cancelled:
                    raise
                except Exception:
                    log_exception("multi-page restructure failed; falling back to concatenation")
                    final_markdown = "\n\n".join(page_markdowns).strip()

            if not final_md_path.exists():
                final_md_path.write_text(final_markdown + "\n", encoding="utf-8")
            if not final_json_path.exists():
                payload = {
                    "document": str(input_path),
                    "page_count": total,
                    "model": f"{profile.get('name', 'PaddleOCR-VL')} + {profile.get('layout_model_name', 'PP-DocLayoutV4')}",
                    "profile_id": profile.get("id"),
                    "elapsed_seconds": round(time.time() - started, 3),
                    "use_layout_detection": use_layout_detection,
                    "render_scale": render_scale,
                    "max_concurrency": max_concurrency,
                    "markdown_file": "result.md",
                    "html_file": "result.html",
                    "page_results": [r.json for r in results],
                }
                final_json_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")

            total_elapsed = time.time() - started
            final_html_path = output_dir / "result.html"
            try:
                from doc_render import render_document_html

                engine_label = f"{profile.get('name', 'PaddleOCR-VL')} · {profile.get('layout_model_name', 'PP-DocLayoutV4')}"
                html_doc = render_document_html(
                    final_markdown,
                    output_dir,
                    page_count=total,
                    elapsed=total_elapsed,
                    engine=engine_label,
                    title=input_path.stem,
                )
                final_html_path.write_text(html_doc, encoding="utf-8")
            except Exception:
                log_exception("HTML generation failed (non-fatal)")
            self.emit(
                {
                    "type": "result",
                    "output_dir": str(output_dir),
                    "markdown_path": str(final_md_path),
                    "json_path": str(final_json_path),
                    "html_path": str(final_html_path) if final_html_path.is_file() else "",
                    "markdown": final_markdown,
                    "pages": total,
                    "elapsed": total_elapsed,
                    "postprocessed": used_postprocess,
                    "profile_id": profile.get("id"),
                    "profile_name": profile.get("name"),
                    "layout_model": profile.get("layout_model_name"),
                    "use_layout_detection": use_layout_detection,
                    "render_scale": render_scale,
                    "max_concurrency": max_concurrency,
                }
            )
            self.emit({"type": "job_finished", "ok": True, "cancelled": False, "job_id": job_id, "elapsed": total_elapsed})
        except Cancelled:
            self.close_pipeline()
            self.stop_server()
            self.emit({"type": "job_finished", "ok": False, "cancelled": True, "job_id": job_id, "message": "已取消处理"})
        except Exception as e:
            log_exception("process failed")
            self.emit({"type": "error", "message": str(e), "detail": traceback.format_exc()[-2500:]})
            self.emit({"type": "job_finished", "ok": False, "cancelled": False, "job_id": job_id, "message": str(e)})
        finally:
            if cleanup_job:
                shutil.rmtree(job_dir, ignore_errors=True)
            self._finish_job()

    def handle_command(self, cmd: dict) -> None:
        c = cmd.get("command") or cmd.get("type")
        if c == "status":
            threading.Thread(target=lambda: emit(self.status_payload()), daemon=True).start()
            return
        if c == "ping":
            emit({"type": "pong", "ok": True})
            return
        if c == "download":
            if self._busy():
                emit({"type": "error", "message": "已有任务正在运行", "code": "busy"})
                return
            threading.Thread(target=self.download_worker, args=(cmd,), daemon=True).start()
            return
        if c == "process":
            if self._busy():
                emit({"type": "error", "message": "已有任务正在运行", "code": "busy"})
                return
            threading.Thread(target=self.process_worker, args=(cmd,), daemon=True).start()
            return
        if c == "cancel":
            with self.current_lock:
                ev = self.cancel_event
            if ev is not None:
                ev.set()
                emit({"type": "status", "phase": "cancelling", "message": "正在取消…"})
                # Interrupt a blocked model call quickly.
                if self.current_job and self.current_job.get("kind") == "process":
                    self.stop_server()
            else:
                emit({"type": "status", "phase": "idle", "message": "当前没有运行中的任务"})
            return
        if c == "set_source":
            source = "global" if cmd.get("source") == "global" else "cn"
            self.save_source(source)
            emit({"type": "source_changed", "ok": True, "source": source})
            return
        if c == "set_profile":
            try:
                profile = self.profile_by_id(cmd.get("profile_id"))
            except Exception as e:
                emit({"type": "error", "message": f"无法切换模型方案：{e}"})
                return
            if self._busy():
                emit({"type": "error", "message": "已有任务正在运行，暂不能切换模型方案", "code": "busy"})
                return
            self.save_config({"profile": profile.get("id")})
            self.stop_model_runtime(clear_pending=True)
            emit({"type": "profile_changed", "ok": True, "profile": profile.get("id")})
            return
        if c == "prepare":
            if self._busy():
                return
            if self.warm_thread is not None and self.warm_thread.is_alive():
                # If the previous warm-up is cancelling, queue the newest request
                # so an off→on toggle never leaves the UI stuck in “starting”.
                if self.warm_cancel_event is not None and self.warm_cancel_event.is_set():
                    self.pending_warm_cmd = dict(cmd)
                return
            self._launch_prepare(dict(cmd))
            return
        if c == "stop_model":
            self.stop_model_runtime(clear_pending=True)
            emit({"type": "model_stopped", "ok": True})
            return
        if c == "delete_component":
            comp = str(cmd.get("component", ""))
            if comp not in self.manifest["components"]:
                emit({"type": "error", "message": f"未知模型组件：{comp}"})
                return
            if self._busy():
                emit({"type": "error", "message": "已有任务正在运行", "code": "busy"})
                return
            self.stop_model_runtime(clear_pending=True)
            shutil.rmtree(self.models_dir / comp, ignore_errors=True)
            shutil.rmtree(self.downloads_dir / comp, ignore_errors=True)
            state = {}
            try:
                from downloader import load_state, save_state
                state = load_state(self.data_root)
            except Exception:
                state = {"components": {}}
            state.setdefault("components", {}).pop(comp, None)
            try:
                from downloader import save_state
                save_state(self.data_root, state)
            except Exception:
                pass
            emit({"type": "component_deleted", "ok": True, "component": comp})
            return
        if c == "clear_temp":
            self.stop_model_runtime(clear_pending=True)
            for d in (self.temp_dir, self.cache_dir):
                try:
                    shutil.rmtree(d, ignore_errors=True)
                except Exception:
                    pass
            for d in (self.temp_dir / "jobs", self.cache_dir / "mpl", self.cache_dir / "metal"):
                d.mkdir(parents=True, exist_ok=True)
            emit({"type": "temp_cleared", "ok": True})
            return
        if c == "delete_downloads":
            cancel = self.cancel_event
            if cancel is not None and cancel.is_set():
                emit({"type": "error", "message": "任务正在取消，请稍后再试"})
                return
            if self._busy():
                emit({"type": "error", "message": "已有任务正在运行", "code": "busy"})
                return
            shutil.rmtree(self.downloads_dir, ignore_errors=True)
            self.downloads_dir.mkdir(parents=True, exist_ok=True)
            emit({"type": "downloads_deleted", "ok": True})
            return
        if c == "shutdown":
            emit({"type": "shutting_down", "ok": True})
            self.shutdown_event.set()
            return
        emit({"type": "error", "message": f"未知命令：{c}"})

    def serve_forever(self) -> None:
        for line in sys.stdin:
            if self.shutdown_event.is_set():
                break
            line = line.strip()
            if not line:
                continue
            try:
                cmd = json.loads(line)
            except Exception as e:
                emit({"type": "error", "message": f"无效 JSON：{e}"})
                continue
            try:
                self.handle_command(cmd)
            except Exception as e:
                log_exception("command failed")
                emit({"type": "error", "message": str(e)})
            if self.shutdown_event.is_set():
                break
        # stdin closed: clean up
        with self.current_lock:
            ev = self.cancel_event
        if ev is not None:
            ev.set()
        self.stop_model_runtime(clear_pending=True)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--data-root", default=str(Path.home() / "Library" / "Application Support" / "PaddleOCR"))
    parser.add_argument("--manifest-dir", default=str(SCRIPT_DIR))
    parser.add_argument("--doc-python", required=True)
    parser.add_argument("--mlx-python", required=True)
    parser.add_argument("--app-version", default="1.5.3")
    args = parser.parse_args()

    # Make manifest-dir importable for downloader.py
    sys.path.insert(0, str(Path(args.manifest_dir).resolve()))
    try:
        engine = OrcaEngine(args)
        engine.serve_forever()
    except Exception:
        log_exception("fatal orchestrator error")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
