#!/usr/bin/env bash
# Gestor interactivo de Rojo y backend para SAIyDD (Linux)
# Equivalente a rojo-manager.ps1

set -euo pipefail

# Add npm global bin to PATH (for rojo CLI)
export PATH="/home/ruben/.local/node/bin:$PATH"

SAIYDD_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROJO_PROJECT="${SAIYDD_ROOT}/rojo/default.project.json"
ROJO_PORT=34872
BACKEND_PORT=8000
BACKEND_DIR="${SAIYDD_ROOT}/backend"
VENV_PYTHON="${SAIYDD_ROOT}/backend/.venv/bin/python"
SECRETS_FILE="${SAIYDD_ROOT}/rojo/server/secrets.lua"
STATE_FILE="/tmp/saiydd-state.json"
EDUCATOR_SUITE_DIR="${SAIYDD_ROOT}/tools/educator-suite"
EDUCATOR_PORT=8081

ROJO_PID=""
BACKEND_PID=""
EDUCATOR_PID=""

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
MAGENTA='\033[0;35m'
CYAN='\033[0;36m'
GRAY='\033[0;90m'
NC='\033[0m'

# --- Helpers ---
log_info() { echo -e "${CYAN}[i]${NC} $*"; }
log_ok() { echo -e "${GREEN}[OK]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
log_step() { echo -e "${YELLOW}[*]${NC} $*"; }
press_enter() { echo; read -rp "Presiona Enter para continuar..."; }

# JSON helpers using Python (no jq dependency)
json_get() { python3 -c "import sys, json; print(json.load(sys.stdin).get('$1', ''))"; }
json_get_raw() { python3 -c "import sys, json; print(json.dumps(json.load(sys.stdin).get('$1', '')))"; }
json_new() { python3 -c "import sys, json, os; d={}; exec('$1'); print(json.dumps(d))"; }

# --- HTTP JSON (uses curl) ---
http_json() {
    local method="$1" url="$2" body="${3:-}" token="${4:-}"
    local tmp_body tmp_resp code
    tmp_body=$(mktemp)
    tmp_resp=$(mktemp)
    trap "rm -f '$tmp_body' '$tmp_resp'" RETURN

    if [[ -n "$body" ]]; then
        echo "$body" >"$tmp_body"
    fi

    local curl_args=(-s -X "$method" "$url" -o "$tmp_resp" -w "%{http_code}" -H "Accept: application/json")
    if [[ -n "$body" ]]; then
        curl_args+=(-H "Content-Type: application/json" --data @"$tmp_body")
    fi
    if [[ -n "$token" ]]; then
        curl_args+=(-H "Authorization: Bearer $token")
    fi

    code=$(curl "${curl_args[@]}" 2>/dev/null || echo "000")
    local json=""
    if [[ -s "$tmp_resp" ]]; then
        json=$(cat "$tmp_resp")
    fi
    echo "${code}|${json}"
}

# --- Parse secrets.lua ---
parse_secrets() {
    if [[ ! -f "$SECRETS_FILE" ]]; then
        log_error "No existe rojo/server/secrets.lua"
        log_error "Copia rojo/secrets.example.lua y configura las credenciales."
        return 1
    fi
    local content apiUrl email password
    content=$(cat "$SECRETS_FILE")
    apiUrl=$(echo "$content" | grep -oE 'apiUrl\s*=\s*"([^"]+)"' | sed -E 's/.*"([^"]+)".*/\1/')
    email=$(echo "$content" | grep -oE 'email\s*=\s*"([^"]+)"' | sed -E 's/.*"([^"]+)".*/\1/')
    password=$(echo "$content" | grep -oE 'password\s*=\s*"([^"]+)"' | sed -E 's/.*"([^"]+)".*/\1/')
    apiUrl="${apiUrl:-http://127.0.0.1:8000}"
    if [[ -z "$email" || -z "$password" ]]; then
        log_error "secrets.lua incompleto (faltan email/password)"
        return 1
    fi
    echo "$apiUrl|$email|$password"
}

# --- Backend ---
backend_pid() {
    lsof -ti:"$BACKEND_PORT" -sTCP:LISTEN 2>/dev/null | head -1
}

start_backend() {
    local pid
    pid=$(backend_pid)
    if [[ -n "$pid" ]]; then
        log_info "Backend ya corriendo (PID: $pid) en :$BACKEND_PORT"
        return 0
    fi
    if [[ ! -x "$VENV_PYTHON" ]]; then
        log_error "No se encontró el venv en: $VENV_PYTHON"
        return 1
    fi
    log_step "Iniciando backend uvicorn en :$BACKEND_PORT..."
    cd "$BACKEND_DIR"
    set -a; source "$BACKEND_DIR/.env"; set +a
    nohup "$VENV_PYTHON" -m uvicorn app.main:app --host 127.0.0.1 --port "$BACKEND_PORT" --log-level warning >/tmp/saiydd-backend.log 2>&1 &
    BACKEND_PID=$!
    sleep 1
    local ready=false
    for i in {1..40}; do
        local resp
        resp=$(http_json GET "http://127.0.0.1:$BACKEND_PORT/api/health")
        local code="${resp%%|*}"
        if [[ "$code" == "200" ]]; then
            ready=true
            break
        fi
        sleep 0.5
    done
    if $ready; then
        log_ok "Backend listo (PID: $BACKEND_PID)"
        log_info "URL: http://127.0.0.1:$BACKEND_PORT/api/health"
        return 0
    else
        log_error "El backend no respondió en :$BACKEND_PORT"
        return 1
    fi
}

stop_backend() {
    local pid
    pid=$(backend_pid)
    if [[ -n "$pid" ]]; then
        kill "$pid" 2>/dev/null && log_ok "Backend detenido (PID: $pid)" || log_error "No se pudo detener"
    else
        log_info "Backend no está corriendo"
    fi
}

toggle_backend() {
    if backend_pid >/dev/null; then
        stop_backend
    else
        start_backend && log_info "El backend queda corriendo en segundo plano"
    fi
    press_enter
}

# --- Service Auth ---
get_service_token() {
    local apiUrl="$1" email="$2" password="$3"
    local creds="{\"email\":\"$email\",\"password\":\"$password\"}"
    local resp
    resp=$(http_json POST "$apiUrl/api/auth/login" "$creds")
    local code="${resp%%|*}" json="${resp#*|}"
    if [[ "$code" == "200" ]]; then
        echo "$json" | json_get accessToken
        return 0
    fi
    # Register if not exists
    local reg_body="{\"email\":\"$email\",\"display_name\":\"Studio Service\",\"password\":\"$password\"}"
    resp=$(http_json POST "$apiUrl/api/auth/register" "$reg_body")
    code="${resp%%|*}"
    if [[ "$code" == "201" || "$code" == "409" ]]; then
        resp=$(http_json POST "$apiUrl/api/auth/login" "$creds")
        code="${resp%%|*}" json="${resp#*|}"
        if [[ "$code" == "200" ]]; then
            echo "$json" | json_get accessToken
            return 0
        fi
    fi
    log_error "No se pudo autenticar la cuenta de servicio (login HTTP $code)"
    return 1
}

# --- Full Flow ---
invoke_full_flow() {
    log_step "Flujo completo SaIyDD (backend + tutor + cuenta de servicio + sesión de prueba)"
    if ! start_backend; then press_enter; return; fi

    local secrets
    secrets=$(parse_secrets) || { press_enter; return; }
    IFS='|' read -r apiUrl email password <<<"$secrets"
    log_info "API: $apiUrl"

    # 1. Register/login a tutor (role=tutor) for child management
    local tutor_email="tutor-test-$(date +%s)@saiydd.local"
    local tutor_pass="testpass123"
    local tutor_body="{\"email\":\"$tutor_email\",\"display_name\":\"Test Tutor\",\"password\":\"$tutor_pass\"}"
    local tutor_resp
    tutor_resp=$(http_json POST "$apiUrl/api/auth/register" "$tutor_body")
    local code="${tutor_resp%%|*}" json="${tutor_resp#*|}"
    if [[ "$code" != "201" && "$code" != "409" ]]; then
        log_error "No se pudo registrar tutor (HTTP $code)"
        press_enter; return
    fi
    local tutor_login
    tutor_login=$(http_json POST "$apiUrl/api/auth/login" "$tutor_body")
    code="${tutor_login%%|*}" json="${tutor_login#*|}"
    if [[ "$code" != "200" ]]; then
        log_error "No se pudo loguear tutor (HTTP $code)"
        press_enter; return
    fi
    local tutor_token
    tutor_token=$(echo "$json" | json_get accessToken)
    log_ok "Tutor autenticado: $tutor_email"

    # 2. Get service token (role=service) for session recording
    local token
    token=$(get_service_token "$apiUrl" "$email" "$password") || { press_enter; return; }
    log_ok "Cuenta de servicio autenticada: $email"

    # 3. Create child with tutor token
    local child_resp
    child_resp=$(http_json POST "$apiUrl/api/children" '{"name":"Nico","avatar":"robot"}' "$tutor_token")
    code="${child_resp%%|*}" json="${child_resp#*|}"
    if [[ "$code" != "201" ]]; then
        log_error "No se pudo crear el niño de prueba (HTTP $code)"
        press_enter; return
    fi
    local childId
    childId=$(echo "$json" | json_get id)
    log_ok "Niño de prueba creado: $childId"

    # 4. Record session with service token
    local session_body
    session_body=$(python3 -c "
import json, sys
child_id = sys.argv[1]
data = {
    'childId': child_id,
    'activityId': 'act_001',
    'score': 100,
    'durationSeconds': 90,
    'interactions': [{'promptIndex': 0, 'selectedIndex': 1, 'correct': True, 'responseTimeMs': 2500}]
}
print(json.dumps(data))
" "$childId")
    local session_resp
    session_resp=$(http_json POST "$apiUrl/api/sessions" "$session_body" "$token")
    code="${session_resp%%|*}" json="${session_resp#*|}"
    if [[ "$code" != "201" ]]; then
        log_error "No se pudo registrar la sesión de prueba (HTTP $code)"
        press_enter; return
    fi
    log_ok "Sesión registrada: $(echo "$json" | json_get id)"

    # 5. Check progress with tutor token
    local prog_resp
    prog_resp=$(http_json GET "$apiUrl/api/children/$childId/progress" "$tutor_token")
    code="${prog_resp%%|*}" json="${prog_resp#*|}"
    if [[ "$code" == "200" ]]; then
        local total avg time
        total=$(echo "$json" | json_get totalSessions)
        avg=$(echo "$json" | json_get averageScore)
        time=$(echo "$json" | json_get totalSeconds)
        log_ok "Progreso: sesiones=$total promedio=$avg% tiempo=${time}s"
    else
        log_warn "No se pudo leer el progreso (HTTP $code)"
    fi

    # 6. Save state (using service token for Studio)
    local state_json
    state_json=$(python3 -c "
import json, sys, os
data = {
    'apiUrl': sys.argv[1],
    'token': sys.argv[2],
    'childId': sys.argv[3],
    'savedAt': sys.argv[4]
}
print(json.dumps(data))
" "$apiUrl" "$token" "$childId" "$(date -Iseconds)")
    echo "$state_json" >"$STATE_FILE"
    log_info "Estado guardado en: $STATE_FILE"
    log_info "Usa childId=$childId en el LocalScript de prueba de Studio"
    press_enter
}

# --- Status ---
show_full_status() {
    log_step "Estado integral"

    # Ports
    for p in "$ROJO_PORT" "$BACKEND_PORT" "$EDUCATOR_PORT"; do
        if lsof -ti:"$p" -sTCP:LISTEN >/dev/null 2>&1; then
            local pid
            pid=$(lsof -ti:"$p" -sTCP:LISTEN | head -1)
            log_ok "Puerto $p escuchando (PID $pid)"
        else
            echo -e "  ${GRAY}[--]${NC} Puerto $p libre"
        fi
    done

    # Rojo
    if lsof -ti:"$ROJO_PORT" -sTCP:LISTEN >/dev/null 2>&1; then
        log_ok "rojo: corriendo"
    else
        echo -e "  ${GRAY}[--]${NC} rojo: no corriendo"
    fi

    # Backend health
    local health
    health=$(http_json GET "http://127.0.0.1:$BACKEND_PORT/api/health")
    local code="${health%%|*}" json="${health#*|}"
    if [[ "$code" == "200" ]]; then
        local status version
        status=$(echo "$json" | json_get status)
        version=$(echo "$json" | json_get version)
        log_ok "Backend: $status v$version"
    else
        echo -e "  ${GRAY}[--]${NC} Backend: no disponible en :$BACKEND_PORT"
    fi

    # Rojo tree
    local tree
    tree=$(http_json GET "http://localhost:$ROJO_PORT/show-instances")
    code="${tree%%|*}" raw="${tree#*|}"
    if [[ "$code" == "200" ]]; then
        # Verify project.json has expected structure instead of parsing HTML
        local project_json
        project_json=$(cat "$ROJO_PROJECT" 2>/dev/null)
        local missing=()
        if ! echo "$project_json" | grep -q "Shared"; then missing+=("Shared"); fi
        if ! echo "$project_json" | grep -q "Events"; then missing+=("Events"); fi
        if ! echo "$project_json" | grep -q "SAIyDDStartActivity"; then missing+=("SAIyDDStartActivity"); fi
        if ! echo "$project_json" | grep -q "SAIyDDSubmitAnswer"; then missing+=("SAIyDDSubmitAnswer"); fi
        if ! echo "$project_json" | grep -q "SAIyDDHealthCheck"; then missing+=("SAIyDDHealthCheck"); fi
        if ! echo "$project_json" | grep -q "ServerScriptService"; then missing+=("ServerScriptService"); fi
        if ! echo "$project_json" | grep -q "ActivityGui"; then missing+=("ActivityGui"); fi
        if ! echo "$project_json" | grep -q "StarterPlayerScripts"; then missing+=("StarterPlayerScripts"); fi
        if ! echo "$project_json" | grep -q "Client"; then missing+=("Client"); fi
        
        if [[ ${#missing[@]} -eq 0 ]]; then
            log_ok "Árbol Rojo sincronizado (validado desde project.json)"
        else
            log_warn "Project.json incompleto, falta: ${missing[*]}"
        fi
    else
        echo -e "  ${GRAY}[--]${NC} Rojo serve: no disponible en :$ROJO_PORT"
    fi

    # Saved state
    if [[ -f "$STATE_FILE" ]]; then
        local childId savedAt
        childId=$(python3 -c "import json; print(json.load(open('$STATE_FILE')).get('childId', ''))")
        savedAt=$(python3 -c "import json; print(json.load(open('$STATE_FILE')).get('savedAt', ''))")
        log_info "Estado guardado: childId=$childId (a las $savedAt)"
    else
        echo -e "  ${GRAY}[--]${NC} Sin estado guardado (ejecuta la opción 8 primero)"
    fi
    press_enter
}

# --- Rojo ---
start_rojo() {
    log_step "Para iniciar Rojo, ejecuta en OTRA terminal:"
    echo -e "  ${CYAN}cd \"$SAIYDD_ROOT\"${NC}"
    echo -e "  ${CYAN}export PATH=\"/home/ruben/.local/node/bin:\$PATH\"${NC}"
    echo -e "  ${CYAN}rojo serve \"$ROJO_PROJECT\" --port \"$ROJO_PORT\"${NC}"
    echo
    log_info "URL: http://localhost:$ROJO_PORT"
    log_info "Instancias: http://localhost:$ROJO_PORT/show-instances"
    log_info "Logs: /tmp/saiydd-rojo.log (si usas redirección)"
    press_enter
}

stop_rojo() {
    log_step "Para detener Rojo, ejecuta en la terminal donde corre:"
    echo -e "  ${CYAN}Ctrl+C${NC}"
    echo
    log_info "O busca el proceso y mátalo:"
    echo -e "  ${CYAN}lsof -ti:$ROJO_PORT -sTCP:LISTEN | xargs kill${NC}"
    press_enter
}

show_rojo_logs() {
    log_step "Logs en vivo (Ctrl+C para salir)..."
    tail -f /tmp/saiydd-rojo.log 2>/dev/null || log_warn "No hay log file aún"
}

test_connection() {
    log_step "Probando http://localhost:$ROJO_PORT/show-instances..."
    local resp
    resp=$(http_json GET "http://localhost:$ROJO_PORT/show-instances")
    local code="${resp%%|*}" raw="${resp#*|}"
    if [[ "$code" == "200" ]]; then
        log_ok "Servidor responde (HTTP 200)"
        if echo "$raw" | grep -q "SAIyDD"; then
            log_ok "Proyecto detectado: SAIyDD"
        fi
    else
        log_warn "HTTP $code"
    fi
    press_enter
}

set_port() {
    echo
    read -rp "Nuevo puerto (actual: $ROJO_PORT): " new
    if [[ "$new" =~ ^[0-9]+$ ]] && (( new >= 1024 && new <= 65535 )); then
        ROJO_PORT=$new
        log_ok "Puerto cambiado a $ROJO_PORT"
    else
        log_error "Puerto inválido"
    fi
    press_enter
}

# --- Educator Suite ---
educator_pid() {
    lsof -ti:"$EDUCATOR_PORT" -sTCP:LISTEN 2>/dev/null | head -1
}

toggle_educator() {
    local pid
    pid=$(educator_pid)
    if [[ -n "$pid" ]]; then
        kill "$pid" 2>/dev/null && log_ok "Suite Educativa detenida (PID: $pid)" || log_error "No se pudo detener"
    else
        if [[ ! -d "$EDUCATOR_SUITE_DIR" ]]; then
            log_error "No se encontró tools/educator-suite"
            press_enter
            return
        fi
        log_step "Iniciando Suite Educativa en :$EDUCATOR_PORT..."
        cd "$EDUCATOR_SUITE_DIR"
        nohup python3 -m http.server "$EDUCATOR_PORT" >/tmp/saiydd-educator.log 2>&1 &
        EDUCATOR_PID=$!
        sleep 2
        log_ok "Suite Educativa iniciada (PID: $EDUCATOR_PID)"
        log_info "URL: http://localhost:$EDUCATOR_PORT"
        log_info "Login con credenciales de tutor"
    fi
    press_enter
}

# --- Cleanup ---
cleanup() {
    [[ -n "$ROJO_PID" ]] && kill "$ROJO_PID" 2>/dev/null
    [[ -n "$BACKEND_PID" ]] && kill "$BACKEND_PID" 2>/dev/null
    [[ -n "$EDUCATOR_PID" ]] && kill "$EDUCATOR_PID" 2>/dev/null
    pkill -f "rojo serve" 2>/dev/null
}
trap cleanup EXIT INT TERM

# --- Menu ---
show_menu() {
    if [[ -t 1 ]]; then clear; fi
    echo -e "${CYAN}================================================================${NC}"
    echo -e "${CYAN}           ROJO MANAGER - SAIyDD (Linux)                         ${NC}"
    echo -e "${CYAN}================================================================${NC}"
    echo -e "  Proyecto: ${SAIYDD_ROOT}"
    echo -e "  Puerto Rojo: ${ROJO_PORT}   |   Backend: :${BACKEND_PORT}   |   Suite: :${EDUCATOR_PORT}"
    echo -e "  Project file: ${ROJO_PROJECT}"
    echo -e "${CYAN}================================================================${NC}"
    echo
    echo -e "  ${GREEN}[1]${NC} Cómo iniciar servidor Rojo (en otra terminal)"
    echo -e "  ${RED}[2]${NC} Cómo detener servidor Rojo"
    echo -e "  ${CYAN}[3]${NC} Ver logs en vivo (Rojo)"
    echo -e "  ${YELLOW}[4]${NC} Probar conexión (show-instances)"
    echo -e "  ${MAGENTA}[5]${NC} Cambiar puerto Rojo"
    echo -e "  ${GREEN}[6]${NC} Iniciar/Detener backend (uvicorn)"
    echo -e "  ${GREEN}[7]${NC} Flujo completo (backend + servicio + sesión)"
    echo -e "  ${YELLOW}[8]${NC} Estado integral (puertos, Rojo, backend, estado)"
    echo -e "  ${MAGENTA}[9]${NC} Iniciar/Detener Suite Educativa (:8081)"
    echo -e "  ${GRAY}[Q]${NC} Salir"
    echo
}

# --- Main Loop ---
main() {
    # Check dependencies
    for cmd in curl lsof; do
        if ! command -v "$cmd" >/dev/null; then
            log_error "Falta dependencia: $cmd"
            echo "Instala: sudo apt-get install curl lsof"
            exit 1
        fi
    done
    if ! python3 -c "import json" 2>/dev/null; then
        log_error "Python3 no disponible"
        exit 1
    fi
    if ! command -v rojo >/dev/null; then
        log_warn "rojo CLI no encontrado (npm install -g @rojo/cli)"
    fi

    local running=true
    while $running; do
        show_menu
        read -rp "Selecciona opción: " choice
        case "${choice^^}" in
            1) start_rojo ;;
            2) stop_rojo ;;
            3) show_rojo_logs ;;
            4) test_connection ;;
            5) set_port ;;
            6) toggle_backend ;;
            7) invoke_full_flow ;;
            8) show_full_status ;;
            9) toggle_educator ;;
            Q) echo -e "\n${GRAY}[!] Saliendo...${NC}"; running=false ;;
            *) log_error "Opción inválida"; sleep 1 ;;
        esac
    done
}

main "$@"