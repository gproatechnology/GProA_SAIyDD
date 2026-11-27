#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKEND_DIR="$ROOT_DIR/backend"
DEMO_DIR="$ROOT_DIR/demo"
SECRETS_LUA="$ROOT_DIR/rojo/server/secrets.lua"

echo "==> Inicializando entorno SaIyDD en: $ROOT_DIR"

# 1. Generar backend/.env si no existe
if [[ ! -f "$BACKEND_DIR/.env" ]]; then
  JWT_SECRET="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
  INVITE_TOKEN="$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')"
  cat > "$BACKEND_DIR/.env" <<EOF
APP_NAME=SaIyDD Backend
APP_VERSION=0.1.0
ENVIRONMENT=development
DATABASE_URL=sqlite:///./saiydd.db
CORS_ORIGINS=http://localhost:5174,http://127.0.0.1:5174,http://localhost:8081,http://127.0.0.1:8081
JWT_SECRET=$JWT_SECRET
JWT_ALGORITHM=HS256
ACCESS_TOKEN_EXPIRE_MINUTES=60
ALLOW_PUBLIC_REGISTRATION=true
REGISTRATION_INVITE_TOKEN=$INVITE_TOKEN
RATE_LIMIT_STORAGE_URI=memory://
SESSION_RETENTION_DAYS=90
LOG_LEVEL=INFO
EOF
  chmod 600 "$BACKEND_DIR/.env"
  echo "[OK] Creado backend/.env con JWT_SECRET aleatorio."
else
  echo "[SKIP] backend/.env ya existe."
fi

# 2. Generar demo/.env si no existe
if [[ ! -f "$DEMO_DIR/.env" ]]; then
  DEMO_PIN="$(python3 -c 'import secrets; print(f"{secrets.randbelow(900000) + 100000}")')"
  cat > "$DEMO_DIR/.env" <<EOF
VITE_SAIYDD_PIN=$DEMO_PIN
VITE_SAIYDD_API_URL=http://127.0.0.1:8000
EOF
  chmod 600 "$DEMO_DIR/.env"
  echo "[OK] Creado demo/.env (PIN=$DEMO_PIN)."
else
  echo "[SKIP] demo/.env ya existe."
fi

# 3. Generar rojo/server/secrets.lua si no existe
if [[ ! -f "$SECRETS_LUA" ]]; then
  SERVICE_PASS="$(python3 -c 'import secrets; print(secrets.token_urlsafe(20))')"
  cat > "$SECRETS_LUA" <<EOF
-- Credenciales locales del servicio Roblox (ignorado por git)
return {
	apiUrl = "http://127.0.0.1:8000",
	email = "studio-service@saiydd.local",
	password = "$SERVICE_PASS",
}
EOF
  chmod 600 "$SECRETS_LUA"
  echo "[OK] Creado rojo/server/secrets.lua."
else
  echo "[SKIP] rojo/server/secrets.lua ya existe."
fi

# 4. Configurar entorno Python + migraciones + cuenta de servicio Roblox
if [[ ! -d "$BACKEND_DIR/.venv" ]]; then
  if command -v uv >/dev/null 2>&1; then
    uv venv --seed "$BACKEND_DIR/.venv"
    echo "[OK] Entorno virtual creado con uv en backend/.venv."
  elif python3 -m pip --version >/dev/null 2>&1; then
    python3 -m venv "$BACKEND_DIR/.venv"
    echo "[OK] Entorno virtual creado en backend/.venv."
  fi
fi

if [[ -x "$BACKEND_DIR/.venv/bin/python" ]]; then
  if command -v uv >/dev/null 2>&1; then
    uv pip install --python "$BACKEND_DIR/.venv/bin/python" -r "$BACKEND_DIR/requirements.txt" -r "$BACKEND_DIR/requirements-dev.txt"
  else
    "$BACKEND_DIR/.venv/bin/python" -m pip install --upgrade pip
    "$BACKEND_DIR/.venv/bin/pip" install -r "$BACKEND_DIR/requirements.txt" -r "$BACKEND_DIR/requirements-dev.txt"
  fi

  (
    cd "$BACKEND_DIR"
    set -a
    # shellcheck disable=SC1091
    source "$BACKEND_DIR/.env"
    set +a
    "$BACKEND_DIR/.venv/bin/alembic" upgrade head

    SVC_EMAIL="$(grep -E '^\s*email\s*=' "$SECRETS_LUA" | sed -E 's/.*"([^"]+)".*/\1/' || true)"
    SVC_PASS="$(grep -E '^\s*password\s*=' "$SECRETS_LUA" | sed -E 's/.*"([^"]+)".*/\1/' || true)"
    if [[ -n "${SVC_EMAIL:-}" && -n "${SVC_PASS:-}" ]]; then
      "$BACKEND_DIR/.venv/bin/python" -m app.cli create-user \
        --email "$SVC_EMAIL" \
        --name "Studio Service" \
        --role service \
        --password "$SVC_PASS" || true
    fi
  )
  echo "[OK] Backend listo y migrado."
else
  echo "[AVISO] pip no está disponible en este sistema; instala python3-pip o usa Docker (docker compose up --build)."
fi

# 5. Instalar dependencias de demo web si npm existe
if command -v npm >/dev/null 2>&1; then
  (cd "$DEMO_DIR" && npm ci)
  echo "[OK] Dependencias de demo instaladas."
else
  echo "[AVISO] npm no está disponible; instala Node.js 22+ o usa Docker (docker compose up --build)."
fi

echo "==> Setup completado."
