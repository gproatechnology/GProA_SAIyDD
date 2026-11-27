--!strict
-- LocalScript de prueba de humo (Smoke Test) defensivo para SaIyDD.
-- Ubicación: StarterPlayer.StarterPlayerScripts.TestRecordSession
-- Verifica la cadena completa: Rojo -> StarterPlayerScripts.Client -> RemoteEvents -> ServerScriptService.Server -> Backend FastAPI.

print("==============================================================")
print("[SaIyDD][TEST] Iniciando Smoke Test de integración...")
print("==============================================================")

local TEST_CHILD_ID = "child_TEST_001"
local TEST_ACTIVITY_ID = "act_001"
local WAIT_TIMEOUT = 10
local AUTO_RUN_ON_PLAY = false -- Cambiar a true si deseas la prueba de humo automática por consola

if not AUTO_RUN_ON_PLAY then
	print("[SaIyDD][TEST] Smoke test automático en espera. Usa la interfaz visual interactiva en pantalla (StarterGui.ActivityGui).")
	return
end

task.spawn(function()
	-- -----------------------------------------------------------------
	-- PASO 1: Carga del módulo Client sincronizado por Rojo (con timeout)
	-- -----------------------------------------------------------------
	print("[SaIyDD][TEST] [1/4] Buscando StarterPlayerScripts.Client...")
	local clientFolder = script.Parent:WaitForChild("Client", WAIT_TIMEOUT)
	if not clientFolder then
		warn("[SaIyDD][TEST] [FAIL] No se encontró la carpeta 'Client' tras " .. WAIT_TIMEOUT .. "s.")
		warn("  -> Causa: Rojo no está conectado o no sincronizó StarterPlayerScripts.")
		warn("  -> Solución: En Studio, ve a Plugins -> Rojo -> Connect (puerto 34872).")
		return
	end

	print("[SaIyDD][TEST] [2/4] Buscando Client.main...")
	local mainModule = clientFolder:WaitForChild("main", WAIT_TIMEOUT)
	if not mainModule or not mainModule:IsA("ModuleScript") then
		warn("[SaIyDD][TEST] [FAIL] No se encontró ModuleScript 'main' dentro de Client.")
		warn("  -> Causa: El archivo rojo/client/main.lua no fue sincronizado.")
		return
	end

	local requireOk, Client = pcall(require, mainModule)
	if not requireOk or type(Client) ~= "table" then
		warn("[SaIyDD][TEST] [FAIL] Error al hacer require(Client.main): " .. tostring(Client))
		return
	end

	-- -----------------------------------------------------------------
	-- PASO 2: Introspección y validación defensiva de funciones
	-- -----------------------------------------------------------------
	print("[SaIyDD][TEST] Módulo Client.main cargado correctamente.")
	print("[SaIyDD][TEST] Inspeccionando funciones exportadas:")
	local functionCount = 0
	for name, val in pairs(Client) do
		print(string.format("   * %s (%s)", tostring(name), type(val)))
		if type(val) == "function" then
			functionCount += 1
		end
	end

	if functionCount == 0 then
		warn("[SaIyDD][TEST] [FAIL] Client no exporta ninguna función. ¿Rojo sincronizó una versión vacía?")
		return
	end

	if type(Client.healthCheck) ~= "function" then
		warn("[SaIyDD][TEST] [FAIL] Client.healthCheck no existe o no es función (es " .. type(Client.healthCheck) .. ").")
		return
	end

	if type(Client.startActivity) ~= "function" or type(Client.submitAnswer) ~= "function" then
		warn("[SaIyDD][TEST] [FAIL] Client.startActivity/submitAnswer no existen o no son funciones.")
		return
	end

	print("[SaIyDD][TEST] [OK] Interfaz de funciones validada.")

	-- -----------------------------------------------------------------
	-- PASO 3: HealthCheck (Client -> RemoteEvent -> Server -> GET /api/health)
	-- -----------------------------------------------------------------
	print("\n[SaIyDD][TEST] [3/4] Ejecutando Client.healthCheck()...")
	local healthOk, healthReply = pcall(function()
		return Client.healthCheck()
	end)

	if not healthOk then
		warn("[SaIyDD][TEST] [FAIL] Excepción al invocar Client.healthCheck(): " .. tostring(healthReply))
		return
	end

	if not healthReply or not healthReply.ok then
		local errCode = (healthReply and healthReply.error and healthReply.error.code) or "desconocido"
		local errMsg = (healthReply and healthReply.error and healthReply.error.message) or "sin mensaje"
		warn(string.format("[SaIyDD][TEST] [FAIL] healthCheck rechazado [%s]: %s", tostring(errCode), tostring(errMsg)))
		warn("  -> Diagnóstico de causas comunes:")
		warn("     1. HttpService deshabilitado: Activa 'Allow HTTP Requests' en Game Settings -> Security.")
		warn("     2. Backend apagado: Inicia el backend (opción 7 u 8 de rojo-manager.ps1) en http://127.0.0.1:8000.")
		warn("     3. Script servidor no corre: Verifica ServerScriptService.Server.main.server.lua.")
		return
	end

	print(string.format(
		"[SaIyDD][TEST] [OK] HealthCheck exitoso! Backend responde: status=%s, version=%s",
		tostring(healthReply.data and healthReply.data.status),
		tostring(healthReply.data and healthReply.data.version)
	))

	-- -----------------------------------------------------------------
	-- PASO 4: Flujo server-authoritative (startActivity + submitAnswer)
	-- -----------------------------------------------------------------
	print(string.format("\n[SaIyDD][TEST] [4/4] Ejecutando flujo server-authoritative para '%s'...", TEST_CHILD_ID))
	local startOk, startReply = pcall(function()
		return Client.startActivity(TEST_ACTIVITY_ID, TEST_CHILD_ID)
	end)
	if not startOk or not startReply or not startReply.ok then
		warn("[SaIyDD][TEST] [FAIL] startActivity falló: " .. tostring(startReply))
		return
	end

	local sessionReply: any = nil
	for qIdx = 1, 2 do
		local ansOk, ansReply = pcall(function()
			return Client.submitAnswer(qIdx, qIdx)
		end)
		if not ansOk or not ansReply or not ansReply.ok then
			warn("[SaIyDD][TEST] [FAIL] submitAnswer falló en pregunta " .. qIdx .. ": " .. tostring(ansReply))
			return
		end
		sessionReply = ansReply
	end

	if not sessionReply or not sessionReply.data or not sessionReply.data.sessionRecorded then
		local errMsg = (sessionReply and sessionReply.data and sessionReply.data.saveError) or "sin mensaje"
		warn(string.format("[SaIyDD][TEST] [FAIL] Sesión no registrada: %s", tostring(errMsg)))
		return
	end

	local sessionId = sessionReply.data.sessionId or "N/A"
	print(string.format("[SaIyDD][TEST] [OK] Sesión registrada server-authoritative! ID: %s", tostring(sessionId)))
	print("==============================================================")
	print("[SaIyDD][TEST] PRUEBA DE INTEGRACIÓN COMPLETADA CON ÉXITO")
	print("==============================================================")
end)
