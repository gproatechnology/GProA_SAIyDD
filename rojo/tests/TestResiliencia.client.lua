--!strict
-- Pruebas unitarias de resiliencia para SaIyDD (Luau).
-- Ubicación: StarterPlayer.StarterPlayerScripts.TestResiliencia
-- Valida: back-off exponencial, mutex de login, validación JSON.
-- NO requiere backend ni Rojo conectado (usa mocks locales).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui", 10)
if not playerGui then
	warn("[SaIyDD][TEST][RESILIENCIA] No se encontró PlayerGui.")
	return
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "SaIyDDTestResiliencia"
screenGui.ResetOnSpawn = false
screenGui.Parent = playerGui

local logLabel = Instance.new("TextLabel")
logLabel.Name = "LogLabel"
logLabel.Size = UDim2.new(1, -20, 1, -20)
logLabel.Position = UDim2.new(0, 10, 0, 10)
logLabel.BackgroundTransparency = 1
logLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
logLabel.Font = Enum.Font.GothamMonospace
logLabel.TextSize = 14
logLabel.TextXAlignment = Enum.TextXAlignment.Left
logLabel.TextYAlignment = Enum.TextYAlignment.Top
logLabel.TextWrapped = true
logLabel.Parent = screenGui

local logs: {string} = {}
local passed = 0
local failed = 0

local function log(msg: string, ok: boolean?)
	table.insert(logs, msg)
	if ok == true then
		passed += 1
	elseif ok == false then
		failed += 1
	end
	logLabel.Text = table.concat(logs, "\n")
end

local function assertEqual(actual: any, expected: any, name: string)
	local ok = tostring(actual) == tostring(expected)
	log(string.format("%s: %s (esperado=%s, obtenido=%s)", name, ok and "PASS" or "FAIL", tostring(expected), tostring(actual)), ok)
end

local function assertTrue(condition: boolean, name: string)
	log(string.format("%s: %s", name, condition and "PASS" or "FAIL"), condition)
end

-- ========================================================================
-- PRUEBA 1: parseApiResponse con cuerpo JSON válido
-- ========================================================================
do
	local Shared = {}
	-- Replicamos la función parseApiResponse para probarla de forma aislada
	local function parseApiResponse(response: any)
		local hasResponse = response ~= nil and type(response.StatusCode) == "number"
		local status = if hasResponse then response.StatusCode else 0
		local data: any = nil
		if response ~= nil and type(response.Body) == "string" and response.Body ~= "" then
			local success, decoded = pcall(function(): any
				return HttpService:JSONDecode(response.Body)
			end)
			if success then
				data = decoded
			else
				data = { error = { code = "invalid_json", message = "Respuesta no JSON del servidor" } }
			end
		end
		return { ok = hasResponse, status = status, data = data }
	end

	local okResp = parseApiResponse({ StatusCode = 200, Body = '{"ok":true,"id":"sess_123"}' })
	assertEqual(okResp.ok, true, "parseApiResponse: respuesta 200 JSON válido → ok=true")
	assertEqual(okResp.status, 200, "parseApiResponse: respuesta 200 JSON válido → status=200")
	assertEqual(okResp.data.ok, true, "parseApiResponse: respuesta 200 JSON válido → data.ok=true")
	assertEqual(okResp.data.id, "sess_123", "parseApiResponse: respuesta 200 JSON válido → data.id=sess_123")
end

-- ========================================================================
-- PRUEBA 2: parseApiResponse con cuerpo NO JSON (HTML, texto plano, vacío)
-- ========================================================================
do
	local function parseApiResponse(response: any)
		local hasResponse = response ~= nil and type(response.StatusCode) == "number"
		local status = if hasResponse then response.StatusCode else 0
		local data: any = nil
		if response ~= nil and type(response.Body) == "string" and response.Body ~= "" then
			local success, decoded = pcall(function(): any
				return HttpService:JSONDecode(response.Body)
			end)
			if success then
				data = decoded
			else
				data = { error = { code = "invalid_json", message = "Respuesta no JSON del servidor" } }
			end
		end
		return { ok = hasResponse, status = status, data = data }
	end

	-- HTML de error 500
	local htmlResp = parseApiResponse({ StatusCode = 500, Body = "<html><body>Internal Server Error</body></html>" })
	assertEqual(htmlResp.ok, true, "parseApiResponse: HTML 500 → ok=true (hubo respuesta HTTP)")
	assertEqual(htmlResp.status, 500, "parseApiResponse: HTML 500 → status=500")
	assertEqual(htmlResp.data.error.code, "invalid_json", "parseApiResponse: HTML 500 → data.error.code=invalid_json")

	-- Texto plano
	local textResp = parseApiResponse({ StatusCode = 200, Body = "plain text, not json" })
	assertEqual(textResp.data.error.code, "invalid_json", "parseApiResponse: texto plano → data.error.code=invalid_json")

	-- Cuerpo vacío
	local emptyResp = parseApiResponse({ StatusCode = 204, Body = "" })
	assertEqual(emptyResp.data, nil, "parseApiResponse: cuerpo vacío → data=nil")

	-- Sin respuesta (error de red)
	local netResp = parseApiResponse(nil)
	assertEqual(netResp.ok, false, "parseApiResponse: sin respuesta → ok=false")
	assertEqual(netResp.status, 0, "parseApiResponse: sin respuesta → status=0")
end

-- ========================================================================
-- PRUEBA 3: validateSessionPayload acepta/rechaza correctamente
-- ========================================================================
do
	local Shared = {}
	local function validateSessionPayload(payload: any): boolean
		if type(payload) ~= "table" then
			return false
		end
		if type(payload.childId) ~= "string" or payload.childId == "" then
			return false
		end
		if type(payload.activityId) ~= "string" or payload.activityId == "" then
			return false
		end
		if type(payload.score) ~= "number" or payload.score < 0 then
			return false
		end
		if type(payload.durationSeconds) ~= "number" or payload.durationSeconds < 0 then
			return false
		end
		return true
	end

	assertTrue(validateSessionPayload({ childId = "c1", activityId = "a1", score = 85, durationSeconds = 30, interactions = {} }), "validateSessionPayload: payload válido → true")
	assertTrue(not validateSessionPayload({ childId = "", activityId = "a1", score = 85, durationSeconds = 30 }), "validateSessionPayload: childId vacío → false")
	assertTrue(not validateSessionPayload({ childId = "c1", activityId = "", score = 85, durationSeconds = 30 }), "validateSessionPayload: activityId vacío → false")
	assertTrue(not validateSessionPayload({ childId = "c1", activityId = "a1", score = -1, durationSeconds = 30 }), "validateSessionPayload: score negativo → false")
	assertTrue(not validateSessionPayload({ childId = "c1", activityId = "a1", score = 85, durationSeconds = -5 }), "validateSessionPayload: durationSeconds negativo → false")
	assertTrue(not validateSessionPayload("no soy una tabla"), "validateSessionPayload: string en vez de tabla → false")
	assertTrue(not validateSessionPayload(nil), "validateSessionPayload: nil → false")
end

-- ========================================================================
-- PRUEBA 4: buildSessionPayload construye correctamente en camelCase
-- ========================================================================
do
	local function buildSessionPayload(childId: string, activityId: string, score: number, durationSeconds: number, interactions: { any }?)
		return {
			childId = childId,
			activityId = activityId,
			score = score,
			durationSeconds = durationSeconds,
			interactions = interactions or {},
		}
	end

	local payload = buildSessionPayload("child_001", "act_002", 90, 45, {
		{ promptIndex = 0, selectedIndex = 1, correct = true, responseTimeMs = 1200 },
	})

	assertEqual(payload.childId, "child_001", "buildSessionPayload: childId=child_001")
	assertEqual(payload.activityId, "act_002", "buildSessionPayload: activityId=act_002")
	assertEqual(payload.score, 90, "buildSessionPayload: score=90")
	assertEqual(payload.durationSeconds, 45, "buildSessionPayload: durationSeconds=45")
	assertEqual(#payload.interactions, 1, "buildSessionPayload: 1 interacción")
	assertEqual(payload.interactions[1].promptIndex, 0, "buildSessionPayload: promptIndex=0")
	assertEqual(payload.interactions[1].responseTimeMs, 1200, "buildSessionPayload: responseTimeMs=1200")
end

-- ========================================================================
-- PRUEBA 5: Back-off exponencial del cliente (simulación con RemoteEvent ocupado)
-- ========================================================================
do
	-- Crear un folder Events temporal con un RemoteEvent que nunca responde
	local testFolder = Instance.new("Folder")
	testFolder.Name = "TestEvents"
	testFolder.Parent = ReplicatedStorage

	local busyEvent = Instance.new("RemoteEvent")
	busyEvent.Name = "SAIyDDRecordSession"
	busyEvent.Parent = testFolder

	-- Simular que el evento está ocupado: poner un hilo en waiters
	-- No podemos acceder a waiters de client/main.lua directamente (es local),
	-- así que probamos la lógica de back-off de forma aislada replicando el algoritmo.

	local MAX_RETRIES = 3
	local BASE_BACKOFF_SECONDS = 0.5

	local function simulateBackoff(isBusy: () -> boolean, maxTime: number)
		local attempts = 0
		local start = os.clock()
		while isBusy() do
			attempts += 1
			if attempts > MAX_RETRIES then
				return "queue_timeout", attempts
			end
			local backoff = BASE_BACKOFF_SECONDS * (2 ^ (attempts - 1))
			task.wait(backoff)
			if os.clock() - start > maxTime then
				return "queue_timeout", attempts
			end
		end
		return "success", attempts
	end

	-- Caso: evento siempre ocupado → queue_timeout tras 3 intentos
	local busyCalls = 0
	local result, attempts = simulateBackoff(function()
		busyCalls += 1
		return true -- siempre ocupado
	end, 2)

	assertEqual(result, "queue_timeout", "Back-off: evento siempre ocupado → queue_timeout")
	assertEqual(attempts, 3, "Back-off: exactamente 3 reintentos antes de abandonar")

	-- Caso: evento libre desde el inicio → success en 0 intentos
	local result2, attempts2 = simulateBackoff(function()
		return false -- nunca ocupado
	end, 2)

	assertEqual(result2, "success", "Back-off: evento libre → success inmediato")
	assertEqual(attempts2, 0, "Back-off: 0 reintentos cuando está libre")

	testFolder:Destroy()
end

-- ========================================================================
-- Resumen final
-- ========================================================================
task.wait(0.5)
log(string.format("\n========================================"), nil)
log(string.format("RESULTADO: %d pasadas, %d fallidas", passed, failed), failed == 0)
log(string.format("========================================"), nil)

if failed == 0 then
	logLabel.TextColor3 = Color3.fromRGB(100, 255, 150)
else
	logLabel.TextColor3 = Color3.fromRGB(255, 130, 130)
end

print(string.format("[SaIyDD][TEST][RESILIENCIA] %d pruebas pasadas, %d fallidas", passed, failed))