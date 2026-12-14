--!strict
-- Generador del Mundo 3D "La Escuelita" para SaIyDD (Fase 1)
-- Ubicación: ServerScriptService.Server.WorldBuilder (sincronizado por Rojo)
-- Construye el Patio Central con 4 portales temáticos hacia los salones de evaluación.
-- Mantiene compatibilidad con RecordSessionInternal (conexión Portal → UI en Fase 2).

local Workspace = game:GetService("Workspace")
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

print("==============================================================")
print("[SaIyDD][3D] Iniciando Generador de 'La Escuelita' en Workspace...")
print("==============================================================")

-- Limpiar construcciones previas (hot-reload seguro con Rojo)
for _, name in ipairs({"SaIyDD_Arena", "SaIyDD_Escuelita"}) do
	local existing = Workspace:FindFirstChild(name)
	if existing then
		existing:Destroy()
	end
end

local escuelitaModel = Instance.new("Model")
escuelitaModel.Name = "SaIyDD_Escuelita"
escuelitaModel.Parent = Workspace

-- ---------------------------------------------------------------------
-- Definiciones de los 4 salones / portales
-- ---------------------------------------------------------------------
type PortalDef = {
	name: string,
	activityId: string,
	title: string,
	color: Color3,
	position: Vector3,
	lookAt: Vector3,
}

local PORTALS: {PortalDef} = {
	{
		name = "Portal_Norte",
		activityId = "act_colores",
		title = "Salón Azul — Colores y Formas",
		color = Color3.fromRGB(52, 152, 219),
		position = Vector3.new(0, 0, 30),
		lookAt = Vector3.new(0, 0, 0),
	},
	{
		name = "Portal_Este",
		activityId = "act_numeros",
		title = "Salón Verde — Números y Conteo",
		color = Color3.fromRGB(46, 204, 113),
		position = Vector3.new(30, 0, 0),
		lookAt = Vector3.new(0, 0, 0),
	},
	{
		name = "Portal_Sur",
		activityId = "act_lenguaje",
		title = "Salón Naranja — Lenguaje y Emociones",
		color = Color3.fromRGB(230, 126, 34),
		position = Vector3.new(0, 0, -30),
		lookAt = Vector3.new(0, 0, 0),
	},
	{
		name = "Portal_Oeste",
		activityId = "act_memoria",
		title = "Salón Morado — Memoria y Secuencias",
		color = Color3.fromRGB(155, 89, 182),
		position = Vector3.new(-30, 0, 0),
		lookAt = Vector3.new(0, 0, 0),
	},
}

-- Debounce por jugador (~2s) para evitar spam en los portales
local touchDebounceByPlayer: {[Player]: boolean} = {}

-- RemoteEvent para notificar al cliente que entró a un portal
local portalEnteredEvent = ReplicatedStorage:WaitForChild("Events"):WaitForChild("SAIyDDPortalEntered")

-- RemoteEvent para que el cliente notifique al servidor que completó una actividad
local activityCompletedEvent = ReplicatedStorage:WaitForChild("Events"):WaitForChild("SAIyDDActivityCompleted")

-- Referencias a los indicadores de estrella por activityId del portal
local starIndicatorsByPortalId: {string: {indicator: Part, light: PointLight}} = {}

-- Mapeo inverso: activityId del cliente (act.id) → activityId del portal
local clientActivityIdToPortal: {[string]: string} = {
	act_002 = "act_colores",   -- Colores
	act_001 = "act_lenguaje",  -- Lenguaje
	act_003 = "act_memoria",   -- Memoria
	act_004 = "act_numeros",   -- Números
}

-- ---------------------------------------------------------------------
-- 1. Suelo del Patio y Barda Perimetral
-- ---------------------------------------------------------------------
local floor = Instance.new("Part")
floor.Name = "PatioFloor"
floor.Size = Vector3.new(80, 2, 80)
floor.Position = Vector3.new(0, -1, 0)
floor.Anchored = true
floor.Material = Enum.Material.SmoothPlastic
floor.Color = Color3.fromRGB(235, 245, 240)
floor.TopSurface = Enum.SurfaceType.Smooth
floor.Parent = escuelitaModel

local function createWall(size: Vector3, pos: Vector3): Part
	local wall = Instance.new("Part")
	wall.Name = "PatioWall"
	wall.Size = size
	wall.Position = pos
	wall.Anchored = true
	wall.Material = Enum.Material.SmoothPlastic
	wall.Color = Color3.fromRGB(200, 210, 220)
	wall.Parent = escuelitaModel
	return wall
end

-- Muros bajos perimetrales (altura 6 studs)
createWall(Vector3.new(80, 6, 1), Vector3.new(0, 2, 40))   -- Sur
createWall(Vector3.new(80, 6, 1), Vector3.new(0, 2, -40))  -- Norte
createWall(Vector3.new(1, 6, 80), Vector3.new(-40, 2, 0))  -- Oeste
createWall(Vector3.new(1, 6, 80), Vector3.new(40, 2, 0))   -- Este

-- SpawnLocation en el centro del patio
local spawnPoint = Instance.new("SpawnLocation")
spawnPoint.Name = "SaIyDDSpawn"
spawnPoint.Size = Vector3.new(8, 0.5, 8)
spawnPoint.Position = Vector3.new(0, 1, 0)
spawnPoint.Anchored = true
spawnPoint.Neutral = true
spawnPoint.Duration = 0
spawnPoint.Material = Enum.Material.SmoothPlastic
spawnPoint.Color = Color3.fromRGB(160, 210, 255)
spawnPoint.TopSurface = Enum.SurfaceType.Smooth
spawnPoint.Parent = escuelitaModel

local spawnGui = Instance.new("SurfaceGui")
spawnGui.Face = Enum.NormalId.Top
spawnGui.Parent = spawnPoint

local spawnLabel = Instance.new("TextLabel")
spawnLabel.Size = UDim2.new(1, 0, 1, 0)
spawnLabel.BackgroundTransparency = 1
spawnLabel.Text = "⭐ ZONA DE INICIO"
spawnLabel.TextColor3 = Color3.fromRGB(40, 70, 120)
spawnLabel.Font = Enum.Font.GothamBold
spawnLabel.TextSize = 22
spawnLabel.Parent = spawnGui

-- ---------------------------------------------------------------------
-- 2. Función auxiliar: crear un portal completo
-- ---------------------------------------------------------------------
local function createPortal(def: PortalDef): Model
	local portalModel = Instance.new("Model")
	portalModel.Name = def.name
	portalModel:SetAttribute("ActivityId", def.activityId)
	portalModel.Parent = escuelitaModel

	local depth = 1     -- grosor del marco
	local halfW = 2     -- medio ancho del marco
	local halfH = 6     -- altura media del marco (pilares miden halfH*2)

	-- Pilar izquierdo
	local pillarL = Instance.new("Part")
	pillarL.Name = "Pillar_Left"
	pillarL.Size = Vector3.new(depth, halfH * 2, depth)
	pillarL.Position = def.position + Vector3.new(-halfW, halfH, 0)
	pillarL.Anchored = true
	pillarL.Material = Enum.Material.Neon
	pillarL.Color = def.color
	pillarL.Parent = portalModel

	-- Pilar derecho
	local pillarR = Instance.new("Part")
	pillarR.Name = "Pillar_Right"
	pillarR.Size = Vector3.new(depth, halfH * 2, depth)
	pillarR.Position = def.position + Vector3.new(halfW, halfH, 0)
	pillarR.Anchored = true
	pillarR.Material = Enum.Material.Neon
	pillarR.Color = def.color
	pillarR.Parent = portalModel

	-- Dintel superior
	local lintel = Instance.new("Part")
	lintel.Name = "Lintel"
	lintel.Size = Vector3.new(halfW * 2 + depth * 2, depth, depth)
	lintel.Position = def.position + Vector3.new(0, halfH * 2 + depth / 2, 0)
	lintel.Anchored = true
	lintel.Material = Enum.Material.Neon
	lintel.Color = def.color
	lintel.Parent = portalModel

	-- Tapete táctil en el piso (frente al portal, mirando al centro)
	local touchDir = (def.lookAt - def.position).Unit
	local touchPos = def.position + touchDir * 5 + Vector3.new(0, 0.25, 0)
	local touchPad = Instance.new("Part")
	touchPad.Name = "TouchPad"
	touchPad.Size = Vector3.new(6, 0.5, 6)
	touchPad.Position = touchPos
	touchPad.Anchored = true
	touchPad.CanCollide = false
	touchPad.Transparency = 0.3
	touchPad.Color = def.color
	touchPad.Material = Enum.Material.Neon
	touchPad:SetAttribute("ActivityId", def.activityId)
	touchPad.Parent = portalModel

	-- Luz sobre el tapete
	local padLight = Instance.new("PointLight")
	padLight.Color = def.color
	padLight.Range = 10
	padLight.Brightness = 2
	padLight.Parent = touchPad

	-- Letrero flotante (BillboardGui para que siempre sea legible)
	local billboard = Instance.new("BillboardGui")
	billboard.Name = "PortalSign"
	billboard.Size = UDim2.new(0, 220, 0, 64)
	billboard.StudsOffset = Vector3.new(0, halfH * 2 + 3, 0)
	billboard.AlwaysOnTop = true
	billboard.Parent = portalModel

	local signLabel = Instance.new("TextLabel")
	signLabel.Size = UDim2.new(1, 0, 1, 0)
	signLabel.BackgroundTransparency = 0.15
	signLabel.BackgroundColor3 = Color3.fromRGB(30, 35, 50)
	signLabel.Text = def.title
	signLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
	signLabel.Font = Enum.Font.GothamBold
	signLabel.TextSize = 24
	signLabel.TextScaled = true
	signLabel.Parent = billboard

	local signCorner = Instance.new("UICorner")
	signCorner.CornerRadius = UDim.new(0, 12)
	signCorner.Parent = signLabel

	-- Indicador de estrella (oculto/gris al inicio, listo para Fase 3)
	local starIndicator = Instance.new("Part")
	starIndicator.Name = "StarIndicator"
	starIndicator.Size = Vector3.new(2, 2, 2)
	starIndicator.Position = def.position + Vector3.new(0, halfH * 2 + 4, 0)
	starIndicator.Anchored = true
	starIndicator.CanCollide = false
	starIndicator.Transparency = 0.8
	starIndicator.Color = Color3.fromRGB(120, 120, 120)
	starIndicator.Material = Enum.Material.Neon
	starIndicator.Parent = portalModel

	local starLight = Instance.new("PointLight")
	starLight.Color = Color3.fromRGB(255, 215, 0)
	starLight.Range = 6
	starLight.Brightness = 0
	starLight.Parent = starIndicator

	-- Guardar referencia para encender la estrella en Fase 3
	starIndicatorsByPortalId[def.activityId] = {
		indicator = starIndicator,
		light = starLight,
	}

	-- Evento de toque del tapete con debounce por jugador
	touchPad.Touched:Connect(function(hit: BasePart)
		local char = hit.Parent
		local humanoid = char and char:FindFirstChildOfClass("Humanoid")
		local plr = char and Players:GetPlayerFromCharacter(char)
		if not humanoid or not plr or humanoid.Health <= 0 then return end

		if touchDebounceByPlayer[plr] then return end
		touchDebounceByPlayer[plr] = true

		print(string.format("[SaIyDD][3D] Jugador %s entró al portal %s", plr.Name, def.activityId))
		portalEnteredEvent:FireClient(plr, def.activityId)

		-- Efecto visual breve en el tapete
		local origTransparency = touchPad.Transparency
		touchPad.Transparency = 0
		task.delay(0.3, function()
			touchPad.Transparency = origTransparency
		end)

		-- Brillo momentáneo
		padLight.Brightness = 5
		task.delay(0.5, function()
			padLight.Brightness = 2
		end)

		task.delay(2, function()
			touchDebounceByPlayer[plr] = false
		end)
	end)

	return portalModel
end

-- ---------------------------------------------------------------------
-- 3. Construir los 4 portales
-- ---------------------------------------------------------------------
for _, def in ipairs(PORTALS) do
	createPortal(def)
end

-- Escuchar cuando el cliente completa una actividad desde un portal (Fase 3)
activityCompletedEvent.OnServerEvent:Connect(function(plr: Player, actId: string, finalScore: number)
	local portalActivityId = clientActivityIdToPortal[actId]
	if not portalActivityId then
		-- También aceptar el activityId del portal directamente
		portalActivityId = actId
	end

	local starData = starIndicatorsByPortalId[portalActivityId]
	if not starData then
		warn(string.format("[SaIyDD][3D] No se encontró estrella para actividad %s (portal: %s)", actId, tostring(portalActivityId)))
		return
	end

	-- Encender estrella en dorado
	starData.indicator.Color = Color3.fromRGB(255, 215, 0)
	starData.indicator.Transparency = 0
	starData.light.Brightness = 3

	print(string.format("[SaIyDD][3D] ⭐ Estrella desbloqueada en portal %s para %s (pts=%d)", portalActivityId, plr.Name, finalScore))
end)

print("[SaIyDD][3D] ¡Patio de la Escuelita construido exitosamente!")
print(string.format("[SaIyDD][3D] %d portales activos en los puntos cardinales.", #PORTALS))
print("[SaIyDD][3D] Fase 3 completa: estrellas y recompensas activas.")
