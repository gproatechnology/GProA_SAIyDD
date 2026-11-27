#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKEND_DIR="$ROOT_DIR/backend"
DEMO_DIR="$ROOT_DIR/demo"
SUITE_DIR="$ROOT_DIR/tools/educator-suite"

if [[ ! -f "$BACKEND_DIR/.env" ]]; then
  echo "Falta backend/.env. Ejecuta primero: ./scripts/setup.sh" >&2
  exit 1
fi

PIDS=()
cleanup() {
  for pid in "${PIDS[@]}"; do
    kill "$pid" 2>/dev/null || true
  done
}
trap cleanup EXIT INT TERM

if [[ -x "$BACKEND_DIR/.venv/bin/uvicorn" ]]; then
  (
    cd "$BACKEND_DIR"
    set -a
    # shellcheck disable=SC1091
    source "$BACKEND_DIR/.env"
    set +a
    exec "$BACKEND_DIR/.venv/bin/uvicorn" app.main:app --host 127.0.0.1 --port 8000 --reload
  ) &
  PIDS+=($!)
  echo "[UP] Backend FastAPI -> http://127.0.0.1:8000 (docs: /docs)"
else
  echo "[AVISO] No se encontró backend/.venv/bin/uvicorn. Ejecuta ./scripts/setup.sh o usa Docker."
fi

if command -v npm >/dev/null 2>&1 && [[ -d "$DEMO_DIR/node_modules" ]]; then
  (cd "$DEMO_DIR" && exec npm run dev) &
  PIDS+=($!)
  echo "[UP] Demo Web Vite   -> http://localhost:5174"
else
  echo "[AVISO] Demo Vite omitida (falta npm o node_modules)."
fi

(cd "$SUITE_DIR" && exec python3 -m http.server 8081 --bind 127.0.0.1) &
PIDS+=($!)
echo "[UP] Educator Suite  -> http://127.0.0.1:8081"

echo "Presiona Ctrl+C para detener todos los servicios."
wait
