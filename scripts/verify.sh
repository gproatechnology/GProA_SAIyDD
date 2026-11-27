#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKEND_DIR="$ROOT_DIR/backend"
DEMO_DIR="$ROOT_DIR/demo"

echo "==> Verificando backend..."
(
  cd "$BACKEND_DIR"
  if [[ -x ".venv/bin/ruff" ]]; then
    .venv/bin/ruff check .
  else
    ruff check .
  fi
  if [[ -x ".venv/bin/pytest" ]]; then
    .venv/bin/pytest -v
  else
    pytest -v
  fi
)

echo "==> Verificando demo web..."
(
  cd "$DEMO_DIR"
  npm run lint
  npm run format:check
  npm test
  npm run build
)

echo "==> Todas las verificaciones pasaron correctamente."
