--!strict
-- Servicio del servidor: conecta Studio con el backend SaIyDD.
-- Vive en ServerScriptService: el único lugar donde pueden
-- existir secretos (secrets.lua, sincronizado por Rojo).

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local sharedModule = ReplicatedStorage:FindFirstChild("Shared")
if sharedModule == nil then
	error("[SaIyDD] No se encontró ReplicatedStorage.Shared. Sincronizá con Rojo primero.")
end
local Shared = require(sharedModule)

local secretsModule = script.Parent:FindFirstChild("secrets")
if secretsModule == nil then
	error("[SaIyDD] Falta server/secrets.lua. Copiá secrets.example.lua y configurá las credenciales.")
end
local Secrets = require(secretsModule)

local BASE_URL: string = (Secrets.apiUrl or "http://127.0.0.1:8000"):gsub("/+$", "")
-- Normaliza localhost a 127.0.0.1 para evitar problemas de resolución IPv6 en Studio/Windows:
BASE_URL = BASE_URL:gsub("^http://localhost:", "http://127.0.0.1:")

-- JWT de la cuenta de servicio, cacheado tras el primer login.
local TOKEN: string? = nil

-- Petición HTTP al backend. Devuelve { ok, status, data }.
-- "ok" indica que hubo respuesta HTTP (sin error de red);
-- los códigos 2xx/4xx/5xx se revisan aparte.
local function request(
	method: string,
	path: string,
	body: any?,
	token: string?
): Shared.ApiResult
	local headers: {[string]: string} = {}
	if token ~= nil then
		headers["Authorization"] = "Bearer " .. token
	end

	local options: {[string]: any} = {
		Url = BASE_URL .. path,
		Method = method,
		Headers = headers,
	}
	if body ~= nil then
		headers["Content-Type"] = "application/json"
		options.Body = HttpService:JSONEncode(body)
	end

	local ok, response = pcall(function(): any
		return HttpService:RequestAsync(options)
	end)
	if not ok then
		local errMsg = tostring(response)
		warn("[SaIyDD] Fallo HttpService (" .. method .. " " .. options.Url .. "): " .. errMsg)
		return {
			ok = false,
			status = 0,
			data = { error = { code = "network_error", message = "Error de comunicación con el servicio" } },
		}
	end
	return Shared.parseApiResponse(response)
end

-- Login con la cuenta de servicio. Devuelve el JWT o nil.
local function login(): string?
	local result = request("POST", "/api/auth/login", {
		email = Secrets.email,
		password = Secrets.password,
	}, nil)
	if result.ok
		and result.status == 200
		and result.data ~= nil
		and result.data.accessToken ~= nil
	then
		return result.data.accessToken
	end
	warn("[SaIyDD] Login fallido (HTTP " .. result.status .. ")")
	return nil
end

-- Devuelve un JWT válido, haciendo login si es necesario.
local function ensureToken(): string?
	if TOKEN ~= nil then
		return TOKEN
	end
	TOKEN = login()
	return TOKEN
end

-- POST /api/sessions con reintento ante 401 (token expirado).
local function recordSession(payload: any): Shared.RemoteReply
	if not Shared.validateSessionPayload(payload) then
		return Shared.newError("Payload de sesión inválido", "invalid_payload")
	end

	local token = ensureToken()
	if token == nil then
		return Shared.newError("No se pudo autenticar con el backend", "auth_failed")
	end

	local result = request("POST", Shared.ENDPOINTS.sessions, payload, token)
	if result.ok and result.status == 401 then
		TOKEN = nil
		token = ensureToken()
		if token == nil then
			return Shared.newError("No se pudo reautenticar con el backend", "auth_failed")
		end
		result = request("POST", Shared.ENDPOINTS.sessions, payload, token)
	end

	if not result.ok then
		return Shared.newError("No se pudo conectar con el servicio", "network_error")
	end
	if not Shared.isSuccessStatus(result.status) then
		warn("[SaIyDD] Error backend al registrar sesión (HTTP " .. result.status .. ")")
		return Shared.newError("No se pudo guardar la sesión en este momento", "backend_error")
	end

	return Shared.newSuccess(result.data)
end

-- Claves de respuesta autoritativas en servidor (nunca confiar en score/correct enviados por el cliente).
local AUTHORITATIVE_ACTIVITIES: {[string]: {number}} = {
	act_002 = { 1, 3, 2 },
	act_001 = { 1, 2 },
	act_004 = { 2, 3 },
}

type PlayerSessionState = {
	childId: string,
	activityId: string,
	startTime: number,
	questionStartTime: number,
	currentQuestion: number,
	score: number,
	interactions: {Shared.Interaction},
}

local activePlayerSessions: {[Player]: PlayerSessionState} = {}

Players.PlayerRemoving:Connect(function(player: Player)
	activePlayerSessions[player] = nil
end)

local function startActivity(player: Player, payload: any): Shared.RemoteReply
	if type(payload) ~= "table" or type(payload.activityId) ~= "string" then
		return Shared.newError("activityId inválido", "invalid_payload")
	end
	local answerKey = AUTHORITATIVE_ACTIVITIES[payload.activityId]
	if answerKey == nil then
		return Shared.newError("Actividad desconocida", "unknown_activity")
	end
	local childId = "child_TEST_001"
	if type(payload.childId) == "string" and payload.childId ~= "" then
		childId = payload.childId
	end
	local now = os.clock()
	activePlayerSessions[player] = {
		childId = childId,
		activityId = payload.activityId,
		startTime = now,
		questionStartTime = now,
		currentQuestion = 1,
		score = 0,
		interactions = {},
	}
	return Shared.newSuccess({
		activityId = payload.activityId,
		totalQuestions = #answerKey,
	})
end

local function submitAnswer(player: Player, payload: any): Shared.RemoteReply
	local sess = activePlayerSessions[player]
	if sess == nil then
		return Shared.newError("No hay actividad iniciada en el servidor", "no_active_session")
	end
	if type(payload) ~= "table" then
		return Shared.newError("Payload de respuesta inválido", "invalid_payload")
	end
	local questionIndex = payload.questionIndex
	local selectedIndex = payload.selectedIndex
	if type(questionIndex) ~= "number" or questionIndex ~= sess.currentQuestion then
		return Shared.newError("Índice de pregunta fuera de secuencia", "invalid_question")
	end
	if type(selectedIndex) ~= "number" or selectedIndex < 1 or selectedIndex > 4 or selectedIndex % 1 ~= 0 then
		return Shared.newError("Opción seleccionada inválida", "invalid_option")
	end

	local answerKey = AUTHORITATIVE_ACTIVITIES[sess.activityId]
	local correctIndex = answerKey[sess.currentQuestion]
	local isCorrect = (selectedIndex == correctIndex)
	local now = os.clock()
	local responseTimeMs = math.max(0, math.floor((now - sess.questionStartTime) * 1000))

	table.insert(sess.interactions, {
		promptIndex = sess.currentQuestion - 1,
		selectedIndex = selectedIndex - 1,
		correct = isCorrect,
		responseTimeMs = responseTimeMs,
	})

	if isCorrect then
		sess.score += math.floor(100 / #answerKey)
	end

	if sess.currentQuestion < #answerKey then
		sess.currentQuestion += 1
		sess.questionStartTime = now
		return Shared.newSuccess({
			correct = isCorrect,
			completed = false,
			score = sess.score,
			nextQuestion = sess.currentQuestion,
		})
	end

	local duration = math.max(1, math.floor(now - sess.startTime))
	local sessionPayload = Shared.buildSessionPayload(
		sess.childId,
		sess.activityId,
		sess.score,
		duration,
		sess.interactions
	)
	local finalScore = sess.score
	activePlayerSessions[player] = nil

	local saveReply = recordSession(sessionPayload)
	return Shared.newSuccess({
		correct = isCorrect,
		completed = true,
		score = finalScore,
		durationSeconds = duration,
		sessionRecorded = saveReply.ok,
		sessionId = if saveReply.data ~= nil then saveReply.data.id else nil,
		saveError = if saveReply.error ~= nil then saveReply.error.message else nil,
	})
end

-- GET /api/health para verificar conectividad con el backend.
local function healthCheck(_player: Player, _payload: any): Shared.RemoteReply
	local result = request("GET", Shared.ENDPOINTS.health, nil, nil)
	if not result.ok then
		return Shared.newError("Servicio temporalmente no disponible", "network_error")
	end
	if not Shared.isSuccessStatus(result.status) then
		warn("[SaIyDD] HealthCheck fallido (HTTP " .. result.status .. ")")
		return Shared.newError("Servicio no disponible", "backend_error")
	end
	return Shared.newSuccess(result.data)
end

-- Conecta un RemoteEvent del folder Events con su handler.
local function wireEvent(
	name: string,
	handler: (player: Player, payload: any) -> Shared.RemoteReply
)
	local eventsFolder = ReplicatedStorage:FindFirstChild("Events")
	if eventsFolder == nil then
		error("[SaIyDD] No se encontró ReplicatedStorage.Events. Sincronizá con Rojo primero.")
	end

	local event = eventsFolder:FindFirstChild(name)
	if event == nil or not event:IsA("RemoteEvent") then
		warn("[SaIyDD] RemoteEvent no encontrado: " .. name)
		return
	end

	event.OnServerEvent:Connect(function(player: Player, payload: any)
		event:FireClient(player, handler(player, payload))
	end)
	print("[SaIyDD] Handler listo: " .. name)
end

-- Solo eventos server-authoritative se exponen al cliente (recordSession queda restringido al servidor).
wireEvent(Shared.EVENTS.startActivity, startActivity)
wireEvent(Shared.EVENTS.submitAnswer, submitAnswer)
wireEvent(Shared.EVENTS.healthCheck, healthCheck)

-- Expone BindableFunction para que scripts del servidor (como WorldBuilder) puedan registrar sesiones
local internalRecord = script.Parent:FindFirstChild("RecordSessionInternal")
if not internalRecord then
	internalRecord = Instance.new("BindableFunction")
	internalRecord.Name = "RecordSessionInternal"
	internalRecord.Parent = script.Parent
end
internalRecord.OnInvoke = recordSession

print("[SaIyDD] Servicio backend listo: " .. BASE_URL)
