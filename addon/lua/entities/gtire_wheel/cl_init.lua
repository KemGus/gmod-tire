include("shared.lua")

local M = GTire.Mesh
local cvLod  = CreateClientConVar("gtire_lod_dist", "1100", true, false, "Distance beyond which a normal (r 16.6) tire draws as the HL2 tire model; scales with tire radius.")
local cvForce = CreateClientConVar("gtire_force_simple", "0", true, false, "Always draw the simplified tire model.")
local cvSegs = CreateClientConVar("gtire_segmentcap", "128", true, false, "Most mesh segments this PC draws per tire, however round the builder made them (never above the server's gtire_segments_max).")
local cvMarker = CreateClientConVar("gtire_spin_marker", "1", true, false, "Draw a coloured spoke on the rim so wheel rotation is visible.")
local MARKER_COL = Color(255, 140, 0)
-- ambient cube faces in render.SetModelLighting order: +x, -x, +y, -y, +z, -z
local LIGHT_DIRS = {Vector(1, 0, 0), Vector(-1, 0, 0), Vector(0, 1, 0), Vector(0, -1, 0), Vector(0, 0, 1), Vector(0, 0, -1)}
local SIMPLE_MODEL = "models/props_vehicles/carparts_wheel01a.mdl"
local LOD_REF_R = 16.6

-- Most mesh segments this PC will draw per tire: its own cap, within what the server allows.
function GTire.Segments()
	return math.Clamp(cvSegs:GetInt(), GTire.SEG_MIN, GTire.MaxSegments())
end

function ENT:Initialize()
	self:RefreshBounds()
end

function ENT:RefreshBounds()
	local r, w = self:GetRadius(), self:GetWidth()
	local e = math.max(r, w) * 1.2
	self:SetRenderBounds(Vector(-e, -e, -e), Vector(e, e, e))
	self._br, self._bw = r, w
end

function ENT:Think()
	if self._br ~= self:GetRadius() or self._bw ~= self:GetWidth() then self:RefreshBounds() end
end

local function simpleEnt(self)
	if IsValid(self._cs) then return self._cs end
	local cs = ClientsideModel(SIMPLE_MODEL, RENDERGROUP_OPAQUE)
	cs:SetNoDraw(true)
	self._cs = cs
	-- find the model's own axle (smallest bounding-box extent) once
	local mn, mx = cs:GetModelRenderBounds()
	local ext = mx - mn
	local ai = 1
	if ext.y < ext[ai] then ai = 2 end
	if ext.z < ext[ai] then ai = 3 end
	self._cs_ai, self._cs_ext, self._cs_ctr = ai, ext, (mn + mx) / 2
	return cs
end

local function unbake(f)
	for _, m in pairs(f.baked or {}) do if m:IsValid() then m:Destroy() end end
	f.baked = nil
end

function ENT:OnRemove()
	if IsValid(self._cs) then self._cs:Remove() end
	if self._flex then unbake(self._flex) self._flex = nil end
end

local function drawSimple(self, m, alpha)
	local cs = simpleEnt(self)
	local r, w = self:GetRadius(), self:GetWidth()
	local ai, ext = self._cs_ai, self._cs_ext
	local axisV = Vector(0, 0, 0) axisV[ai] = 1
	-- rotate so the model's axle lies on the tire axle (tire mesh axle is local Y)
	local rot = M.AxleMatrix(axisV, Vector(0, 1, 0))
	local mm = m * rot
	local sc = Vector()
	for i = 1, 3 do sc[i] = (i == ai) and (w / ext[i]) or (2 * r / ext[i]) end
	cs:SetPos(mm:GetTranslation())
	cs:SetAngles(mm:GetAngles())
	local sm = Matrix() sm:Scale(sc)
	cs:EnableMatrix("RenderMultiply", sm)
	cs:SetupBones()
	if alpha then render.SetBlend(alpha) end
	cs:DrawModel()
	if alpha then render.SetBlend(1) end
end

-- Colour through the material's $color2: colour modulation alone does not reach an IMesh on every setup,
-- and the tire then draws plain white. (Both together would apply the colour twice.)
local function colorOf(v, mat)
	mat:SetVector("$color2", v)
	render.SetColorModulation(1, 1, 1)
end

-- What the flex traces ignore: the tire, tread rings, and props the tire never touches (no-collided to it, or with
-- their collisions turned off). A soft tire's ring sits around the hub, and hitting it squashed the drawn tire.
local function flexFilter(self)
	local ncs = self:GetNWString("gtire_nc")
	if self._ncs == ncs then return self._filter end
	local nc = {}
	for id in ncs:gmatch("%d+") do nc[tonumber(id)] = true end
	self._ncs = ncs
	self._filter = function(e)
		if e == self or nc[e:EntIndex()] or e:GetClass() == "gtire_tread" then return false end
		local cg = e:GetCollisionGroup()
		return cg ~= COLLISION_GROUP_WORLD and cg ~= COLLISION_GROUP_DEBRIS and cg ~= COLLISION_GROUP_IN_VEHICLE
	end
	return self._filter
end

local STILL = 0.001 -- a segment that moves less than this between two looks is not moving
local PARKED_CHECK = 0.1 -- s between looks around a tire at rest: something may be put against it or taken away
local BAKE_AFTER = 0.3 -- s at rest before the bent shape becomes an IMesh of its own

local tr = {}
local trace = {mask = MASK_SOLID, output = tr}

-- How far each segment is pressed in (s, 1 = not at all) and how much its sidewall bulges (b), from traces around the
-- lower part of the tire: once a frame, and at rest only every PARKED_CHECK. Returns nothing when nothing is bent.
local function updateFlex(self, m, r, w, asp, N)
	local f = self._flex
	if not f or f.N ~= N or f.r ~= r or f.w ~= w or f.asp ~= asp then
		if f then unbake(f) end
		f = {N = N, r = r, w = w, asp = asp, s = {}, b = {}, raw = {}, new = {}, since = 0, look = 0,
			rubber = M.Shape("rubber", r, w, asp), liner = M.Shape("liner", r, w, asp),
			pos = Vector(), fwd = Vector(), up = Vector()}
		self._flex = f
	end
	if f.frame == FrameNumber() then return f.bent and f end
	f.frame = FrameNumber()

	local now, pressure = CurTime(), self:GetPressure()
	local hub, fwd, up = m:GetTranslation(), m:GetForward(), m:GetUp()
	local moved = hub:DistToSqr(f.pos) > 1e-4 or fwd:DistToSqr(f.fwd) > 1e-6 or up:DistToSqr(f.up) > 1e-6
		or f.pressure ~= pressure
	if f.settled and not moved and now < f.look then return f.bent and f end
	f.pos, f.fwd, f.up, f.pressure, f.look = hub, fwd, up, pressure, now + PARKED_CHECK

	local raw, new, s, b, rr = f.raw, f.new, f.s, f.b, f.rubber.rr
	local C, S = M.Trig(N)
	local fz, uz = fwd.z, up.z
	trace.filter = flexFilter(self)
	for j = 1, N do
		local c, sn = C[j - 1], S[j - 1]
		local want = 1
		-- Only the lower part of the tire flexes. Above that the traces find the car's own wheel arches and body,
		-- which the tire never actually touches (they are no-collided), and the tire drew squashed from the top.
		if c * fz + sn * uz < -0.2 then
			-- from the rim out: builds park plates and joints inside the wheel (no-collided, so the tire never
			-- touches them), and a trace from the hub found those and drew the tire squashed up to the rim
			local dir = fwd * c + up * sn
			trace.start, trace.endpos = hub + dir * rr, hub + dir * r
			util.TraceLine(trace)
			if tr.Hit and not tr.StartSolid then want = math.max(tr.Fraction, 0.05) end
		end
		raw[j] = want
	end
	-- smooth neighbours so the contact patch is round
	local change, bent = 0, false
	for j = 1, N do
		local t = 0.25 * raw[(j - 2) % N + 1] + 0.5 * raw[j] + 0.25 * raw[j % N + 1]
		local prev = s[j] or t
		new[j] = prev + (t - prev) * 0.6
		change = math.max(change, math.abs(new[j] - prev))
		if new[j] < 0.995 then bent = true end
	end
	f.settled = not moved and change < STILL
	if not f.settled then unbake(f) f.since = now end
	-- a baked mesh keeps the shape it was baked with
	if not f.baked then
		local bulge = (1 - pressure * 0.8) * 0.9
		for j = 1, N do s[j], b[j] = new[j], (1 - new[j]) * bulge end
		f.bent = bent
	end
	return f.bent and f
end

local function drawZone(zone, f, r, w, asp, N)
	if not f or zone == "rim" then
		render.SetMaterial(M.Mat[zone])
		return M.GetStatic(zone, r, w, asp, N):Draw()
	end
	if not f.baked and f.settled and CurTime() - f.since > BAKE_AFTER then f.baked = {} end
	if not f.baked then return M.DrawDeformed(f[zone], N, f.s, f.b) end
	f.baked[zone] = f.baked[zone] or M.Bake(zone, r, w, asp, N, f.s, f.b)
	render.SetMaterial(M.Mat[zone])
	f.baked[zone]:Draw()
end

local LIGHT_EVERY = 0.05 -- s between light samples

-- The mesh is not a model, so the engine never sets up lighting for it: it drew with whatever the last model
-- drawn left behind, and was black from most angles. Light it from the map at the hub instead.
local function light(self, pos)
	local now = RealTime()
	if now > (self._lightT or 0) then
		self._light, self._lightT = self._light or {}, now + LIGHT_EVERY
		for i, d in ipairs(LIGHT_DIRS) do self._light[i] = render.ComputeLighting(pos, d) + render.ComputeDynamicLighting(pos, d) end
	end
	for i, c in ipairs(self._light) do render.SetModelLighting(i - 1, c.x, c.y, c.z) end
end

function ENT:Draw()
	local r, w, asp = self:GetRadius(), self:GetWidth(), self:GetAspect()
	local mode = self:GetMode()
	local ax = self:GetAxleDir()
	if self._axle ~= ax then self._axle, self._axleM = ax, M.AxleMatrix(Vector(0, 1, 0), self:GetAxleLocal()) end
	local m = self:GetWorldTransformMatrix() * self._axleM
	local dist = EyePos():Distance(self:GetPos())
	-- The LOD distance is for a normal (r 16.6) tire and scales with the size, so a tire switches at the same size on
	-- screen. It used to be added to r * 25, which on a big tire was most of it: the slider barely moved the switch.
	local lod = cvLod:GetFloat() * math.max(r, 8) / LOD_REF_R
	local simple = mode == GTire.MODE_SIMPLE or cvForce:GetBool() or dist > lod
	local holo = mode == GTire.MODE_HOLO
	local noRim = self:GetHideRim()

	-- the simplified model has a rim built in, so without one the coarsest mesh stands in for it
	if simple and not noRim then
		drawSimple(self, m, holo and 0.4 or nil)
		return
	end

	local ws = self:GetSegments()
	if ws < GTire.SEG_MIN then ws = 32 end -- dupes from before per-wheel segments
	local N = math.min(ws, GTire.Segments())
	if simple then N = GTire.SEG_MIN elseif dist > lod * 0.5 then N = math.max(GTire.SEG_MIN, math.floor(N / 2)) end
	-- Draw at the real radius. An inflated mesh stuck out above the tire into whatever sits over the wheel
	-- (a base plate, the body) and looked cut flat there; the flex shows the compression instead.
	local f = not holo and not simple and (1 - self:GetPressure()) * self:GetSoftness() * 0.16 > 0.001
		and updateFlex(self, m, r, w, asp, N)

	cam.PushModelMatrix(m)
	render.SuppressEngineLighting(true)
	light(self, m:GetTranslation())
	render.SetBlend(holo and 0.45 or 1)
	colorOf(self:GetRubberColor(), M.Mat.rubber)
	drawZone("rubber", f, r, w, asp, N)
	if noRim then
		drawZone("liner", f, r, w, asp, N)
	else
		colorOf(self:GetRimColor(), M.Mat.rim)
		drawZone("rim", f, r, w, asp, N)
	end
	render.SetColorModulation(1, 1, 1)
	render.SetBlend(1)
	render.SuppressEngineLighting(false)
	if cvMarker:GetBool() and not noRim then
		-- spin marker: a bright spoke on each rim face, so rotation is visible
		local rr = r - GTire.SidewallHeight(r, asp)
		local t = math.max(rr * 0.06, 0.3)
		render.SetColorMaterial()
		for _, y in ipairs({-0.3 * w, 0.3 * w}) do
			render.DrawBox(Vector(0, y, 0), angle_zero, Vector(0, -t, -t), Vector(rr * 0.9, t, t), MARKER_COL)
		end
	end
	cam.PopModelMatrix()
end

-- Hologram mode must not draw twice
local base = ENT.Draw
function ENT:Draw()
	if self:GetMode() == GTire.MODE_HOLO then return end
	base(self)
end
function ENT:DrawTranslucent()
	if self:GetMode() == GTire.MODE_HOLO then base(self) end
end
