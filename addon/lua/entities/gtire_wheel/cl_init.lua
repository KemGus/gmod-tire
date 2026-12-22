include("shared.lua")

local M = GTire.Mesh
local cvLod  = CreateClientConVar("gtire_lod_dist", "1100", true, false, "Distance beyond which a normal (r 16.6) tire draws as the HL2 tire model; scales with tire radius.")
local cvForce = CreateClientConVar("gtire_force_simple", "0", true, false, "Always draw the simplified tire model.")
local cvSegs = CreateClientConVar("gtire_segments", "32", true, false, "Tire mesh segments around the circumference (12..64).")
local cvMarker = CreateClientConVar("gtire_spin_marker", "1", true, false, "Draw a coloured spoke on the rim so wheel rotation is visible.")
local MARKER_COL = Color(255, 140, 0)
-- ambient cube faces in render.SetModelLighting order: +x, -x, +y, -y, +z, -z
local LIGHT_DIRS = {Vector(1, 0, 0), Vector(-1, 0, 0), Vector(0, 1, 0), Vector(0, -1, 0), Vector(0, 0, 1), Vector(0, 0, -1)}
local SIMPLE_MODEL = "models/props_vehicles/carparts_wheel01a.mdl"
local LOD_REF_R = 16.6

function ENT:Initialize()
	self._s, self._b = {}, {}
	self:RefreshBounds()
end

local function boundsKey(self)
	return table.concat({self:GetRadius(), self:GetWidth(), self:GetAspect(), tostring(self:GetSpherical()), self:GetMode(), tostring(self:GetAxleDir())}, "|")
end

function ENT:RefreshBounds()
	local r, w = self:GetRadius(), self:GetWidth()
	local e = math.max(r, w) * 1.2
	self:SetRenderBounds(Vector(-e, -e, -e), Vector(e, e, e))
	self._bk = boundsKey(self)
end

function ENT:Think()
	if self._bk ~= boundsKey(self) then self:RefreshBounds() end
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

function ENT:OnRemove()
	if IsValid(self._cs) then self._cs:Remove() end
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

function ENT:Draw()
	local r, w, asp = self:GetRadius(), self:GetWidth(), self:GetAspect()
	local mode = self:GetMode()
	local m = self:GetWorldTransformMatrix() * M.AxleMatrix(Vector(0, 1, 0), self:GetAxleDir())
	local dist = EyePos():Distance(self:GetPos())
	-- The LOD distance is for a normal (r 16.6) tire and scales with the size, so a tire switches at the same size on
	-- screen. It used to be added to r * 25, which on a big tire was most of it: the slider barely moved the switch.
	local lod = cvLod:GetFloat() * math.max(r, 8) / LOD_REF_R
	local simple = mode == GTire.MODE_SIMPLE or cvForce:GetBool() or dist > lod

	if simple then
		drawSimple(self, m, mode == GTire.MODE_HOLO and 0.4 or nil)
		return
	end

	local N = math.Clamp(math.floor(cvSegs:GetInt()), 12, 64)
	if dist > lod * 0.5 then N = math.max(12, math.floor(N / 2)) end
	local holo = mode == GTire.MODE_HOLO
	local k = (1 - self:GetPressure()) * self:GetSoftness() * 0.16
	-- Draw at the real radius. An inflated mesh stuck out above the tire into whatever sits over the wheel
	-- (a base plate, the body) and looked cut flat there; the flex below shows the compression instead.
	local rv = r

	-- flex: trace around the tire; segments reaching further than the contact distance get compressed
	local deformed = false
	if not holo and k > 0.001 then
		local hub = m:GetTranslation()
		local fwd, up = m:GetForward(), m:GetUp()
		local prof, rr, h = M.Profiles(rv, w, asp)
		local s, b = self._s, self._b
		-- a soft tire's tread ring sits around the hub; hitting it squashed the drawn tire up off the ground
		-- and props the tire never touches: no-collided to it, or with their collisions turned off
		local ncs = self:GetNWString("gtire_nc")
		if self._ncs ~= ncs then
			self._ncs, self._nc = ncs, {}
			for id in ncs:gmatch("%d+") do self._nc[tonumber(id)] = true end
		end
		local nc = self._nc
		local filter = function(e)
			if e == self or e:GetClass() == "gtire_tread" or nc[e:EntIndex()] then return false end
			local cg = e:GetCollisionGroup()
			return cg ~= COLLISION_GROUP_WORLD and cg ~= COLLISION_GROUP_DEBRIS and cg ~= COLLISION_GROUP_IN_VEHICLE
		end
		-- Only the lower part of the tire flexes. Above that the traces find the car's own wheel arches and body,
		-- which the tire never actually touches (they are no-collided), and the tire drew squashed from the top.
		local down = -vector_up
		for j = 0, N - 1 do
			local th = j / N * 2 * math.pi
			local dir = fwd * math.cos(th) + up * math.sin(th)
			local want = 1
			if dir:Dot(down) > 0.2 then
				-- from the rim out: builds park plates and joints inside the wheel (no-collided, so the tire never
				-- touches them), and a trace from the hub found those and drew the tire squashed up to the rim
				local tr = util.TraceLine({start = hub + dir * rr, endpos = hub + dir * rv, filter = filter, mask = MASK_SOLID})
				if tr.Hit and not tr.StartSolid then want = math.max(tr.Fraction, 0.05) end
			end
			s[j + 1] = want
		end
		-- smooth neighbours so the contact patch is round, then derive sidewall bulge
		local t = {}
		for j = 1, N do t[j] = 0.25 * s[(j - 2) % N + 1] + 0.5 * s[j] + 0.25 * s[j % N + 1] end
		local flex = (1 - self:GetPressure() * 0.8)
		for j = 1, N do
			local prev = self._sp and self._sp[j] or t[j]
			s[j] = Lerp(0.6, prev, t[j])
			b[j] = (1 - s[j]) * flex * 0.9
			if s[j] < 0.995 then deformed = true end
		end
		self._sp = table.Copy(s)
	end

	cam.PushModelMatrix(m)
	-- The mesh is not a model, so the engine never sets up lighting for it: it drew with whatever the last model
	-- drawn left behind, and was black from most angles. Light it from the map at the hub instead.
	local pos = m:GetTranslation()
	render.SuppressEngineLighting(true)
	for i, d in ipairs(LIGHT_DIRS) do
		local c = render.ComputeLighting(pos, d) + render.ComputeDynamicLighting(pos, d)
		render.SetModelLighting(i - 1, c.x, c.y, c.z)
	end
	local blend = holo and 0.45 or 1
	render.SetBlend(blend)
	colorOf(self:GetRubberColor(), M.Mat.rubber)
	if deformed then
		M.DrawDeformed(rv, w, asp, N, self._s, self._b)
	else
		render.SetMaterial(M.Mat.rubber)
		M.GetStatic("rubber", rv, w, asp, N):Draw()
	end
	colorOf(self:GetRimColor(), M.Mat.rim)
	render.SetMaterial(M.Mat.rim)
	M.GetStatic("rim", rv, w, asp, N):Draw()
	render.SetColorModulation(1, 1, 1)
	render.SetBlend(1)
	render.SuppressEngineLighting(false)
	if cvMarker:GetBool() then
		-- spin marker: a bright spoke on each rim face, so rotation is visible
		local _, rr = M.Profiles(rv, w, asp)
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
