#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PY_VERSION="${PADDLEOCR_PYTHON_VERSION:-3.12.14}"
PY_FALLBACK="3.12"
PADDLE_INDEX="https://www.paddlepaddle.org.cn/packages/stable/cpu/"

DOCPY="$ROOT/runtime/Python-doc/bin/python3.12"
MLXPY="$ROOT/runtime/Python-mlx/bin/python3.12"

if [[ -x "$DOCPY" && -x "$MLXPY" ]] && \
   "$DOCPY" -c 'import paddle, paddleocr, paddlex, docx, reportlab, pypdfium2, requests' >/dev/null 2>&1 && \
   "$MLXPY" -c 'import mlx.core, mlx_vlm' >/dev/null 2>&1; then
  echo "[ok] existing runtime is complete"
  exit 0
fi

if ! command -v uv >/dev/null 2>&1; then
  echo "[runtime] installing uv"
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
fi

if ! uv python find "$PY_VERSION" >/dev/null 2>&1; then
  echo "[runtime] installing Python $PY_VERSION"
  uv python install "$PY_VERSION" || uv python install "$PY_FALLBACK"
fi
PYBIN="$(uv python find "$PY_VERSION" 2>/dev/null || uv python find "$PY_FALLBACK")"
BASE="$(cd "$(dirname "$PYBIN")/.." && pwd -P)"
echo "[runtime] using $PYBIN"

rm -rf "$ROOT/runtime/Python-doc" "$ROOT/runtime/Python-mlx"
mkdir -p "$ROOT/runtime"
cp -R "$BASE" "$ROOT/runtime/Python-doc"
cp -R "$BASE" "$ROOT/runtime/Python-mlx"

echo "[runtime] installing PaddleOCR document runtime"
uv pip install --break-system-packages --python "$DOCPY" \
  --index-strategy unsafe-best-match \
  --extra-index-url "$PADDLE_INDEX" \
  "paddlepaddle==3.3.1"
uv pip install --break-system-packages --python "$DOCPY" \
  --index-strategy unsafe-best-match \
  --extra-index-url "$PADDLE_INDEX" \
  -r scripts/requirements-doc.txt

echo "[runtime] installing MLX-VLM runtime"
uv pip install --break-system-packages --python "$MLXPY" -r scripts/requirements-mlx.txt

"$DOCPY" -c 'import paddle, paddleocr, paddlex, docx, reportlab, pypdfium2, requests; print("doc runtime", paddle.__version__, paddleocr.__version__, paddlex.__version__)'
"$MLXPY" -c 'import mlx.core as mx, mlx_vlm, importlib.metadata as m; print("mlx runtime", m.version("mlx-vlm"), mx.metal.is_available())'
echo "[ok] runtime ready"
