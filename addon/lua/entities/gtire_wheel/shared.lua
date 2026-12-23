ENT.Type = "anim"
ENT.Base = "base_anim"
ENT.PrintName = "GTire"
ENT.Category = "GTire"
ENT.Author = "KemGus"
ENT.Spawnable = true
ENT.AdminOnly = false
ENT.Editable = true
ENT.RenderGroup = RENDERGROUP_BOTH

function ENT:SetupDataTables()
	local L = GTire.Limits
	-- range enforcement on every path (properties menu, dupes, tool, lua): wrapping self.SetX alone
	-- misses the properties menu, so the KeyValue setter must be the same clamped function
	local function ranged(ent, typename, index, name, data)
		ent:NetworkVar(typename, index, name, data)
		local set, lo, hi = ent["Set" .. name], data.Edit.min, data.Edit.max
		local function clamped(e, v)
			v = tonumber(v)
			if not v or v ~= v then return end
			set(e, math.Clamp(v, lo, hi))
		end
		ent["Set" .. name] = clamped
		ent:SetupKeyValue(data.KeyName, typename, clamped, ent["Get" .. name], data)
	end
	ranged(self, "Float", 0, "Radius", {KeyName = "radius", Edit = {type = "Float", order = 1, min = L.rmin, max = L.rmax, category = "Size"}})
	ranged(self, "Float", 1, "Width",  {KeyName = "width",  Edit = {type = "Float", order = 2, min = L.wmin, max = L.wmax, category = "Size"}})
	ranged(self, "Float", 2, "Aspect", {KeyName = "aspect", Edit = {type = "Float", order = 3, min = 0.1, max = 1, category = "Size"}})
	self:NetworkVar("Int",   0, "Mode",   {KeyName = "mode",   Edit = {type = "Combo", order = 4, category = "Render",
		values = {["Realistic (flexing tire)"] = 0, ["Simplified (HL2 tire model)"] = 1}}})
	ranged(self, "Float", 3, "Pressure", {KeyName = "pressure", Edit = {type = "Float", order = 5, min = 0, max = 1, category = "Softness"}})
	ranged(self, "Float", 4, "Softness", {KeyName = "softness", Edit = {type = "Float", order = 6, min = 0, max = 2, category = "Softness"}})
	ranged(self, "Float", 5, "TireMass", {KeyName = "mass", Edit = {type = "Float", order = 7, min = 0.5, max = 5000, category = "Physics"}})
	self:NetworkVar("Vector", 0, "AxleDir")   -- local-space axle direction (unit)
	self:NetworkVar("Vector", 1, "RubberColor", {KeyName = "rubbercolor", Edit = {type = "VectorColor", order = 8, category = "Colors"}})
	self:NetworkVar("Vector", 2, "RimColor",    {KeyName = "rimcolor",    Edit = {type = "VectorColor", order = 9, category = "Colors"}})
	self:NetworkVar("Float", 6, "Slip")       -- 0..1, for effects
	self:NetworkVar("Bool", 0, "Spherical", {KeyName = "spherical", Edit = {type = "Boolean", order = 10, category = "Physics"}})
	self:NetworkVar("Bool", 1, "Soft",      {KeyName = "soft",      Edit = {type = "Boolean", order = 11, category = "Softness"}})
	-- soft tires: size the spring for the weight this tire really carries instead of 10x its own mass
	self:NetworkVar("Bool", 2, "AutoFit",   {KeyName = "autofit",   Edit = {type = "Boolean", order = 12, category = "Softness"}})
	-- advanced, soft tires: the tread body's mass and inertia, as a share of the tire's, on top of the hub's
	ranged(self, "Float", 7, "TreadShare", {KeyName = "treadshare", Edit = {type = "Float", order = 13, min = GTire.TREAD_MIN, max = GTire.TREAD_MAX, category = "Advanced"}})

	-- drawing only: the hub, its mass and its collisions stay
	self:NetworkVar("Bool", 3, "HideRim",   {KeyName = "hiderim",   Edit = {type = "Boolean", title = "Hide rim", order = 14, category = "Render"}})
	ranged(self, "Int",  1, "Segments", {KeyName = "segments", Edit = {type = "Int", title = "Mesh segments", order = 15, min = GTire.SEG_MIN, max = GTire.SEG_MAX, category = "Render"}})
	self:NetworkVar("Bool", 4, "Squeal",  {KeyName = "squeal",  Edit = {type = "Boolean", title = "Squeal sounds", order = 16, category = "Sound"}})

	if SERVER then
		self:SetRadius(16.6) self:SetWidth(10.8) self:SetAspect(0.55)
		self:SetMode(0) self:SetPressure(0.6) self:SetSoftness(1) self:SetTireMass(40)
		-- as the tool's default: off, the spring is sized for 10x the tire's mass and a lone tire barely sags at 0 pressure
		self:SetAutoFit(true)
		self:SetTreadShare(GTire.TREAD_SHARE)
		self:SetAxleDir(Vector(0, 1, 0))
		self:SetSegments(32)
		self:SetSqueal(true)
		self:SetRubberColor(Vector(0.22, 0.22, 0.23)) self:SetRimColor(Vector(0.62, 0.64, 0.67))
		for _, n in ipairs({"Radius", "Width", "Aspect", "Mode", "TireMass", "Spherical", "Soft", "AutoFit", "Softness", "TreadShare"}) do
			self:NetworkVarNotify(n, function() self:QueueRebuild() end)
		end
		-- pressure is spring tuning, not shape: retune in place instead of rebuilding (ENT.RetuneSpring)
		self:NetworkVarNotify("Pressure", function(_, _, _, nw) self:RetuneSpring(nw) end)
	end
end

function ENT:GetAxleLocal()
	local ax = Vector(self:GetAxleDir())
	local l = ax:LengthSqr()
	if not (l >= 0.5 and l < math.huge) then ax = Vector(0, 1, 0) end
	ax:Normalize()
	return ax
end

function ENT:GetAxleWorld()
	local v = self:GetAxleLocal() v:Rotate(self:GetAngles()) return v
end

-- Two unit vectors perpendicular to `ax` and to each other.
function GTire.Basis(ax)
	local u = ax:Cross(Vector(0, 0, 1))
	if u:LengthSqr() < 0.01 then u = ax:Cross(Vector(1, 0, 0)) end
	u:Normalize()
	return u, ax:Cross(u)
end

-- Convex barrel hull with the real tire width: flat tread in the middle, chamfered shoulders.
-- Vertices are placed around the axle `ax`. Measured on the bare-prop rig (tests/lua/rolling.lua probes):
-- coarse hulls self-roll from rest - a bare prop with this hull at r 16.6 reached ~28 u/s from a 0.5 u
-- drop; 128 sides was still in one run, but the outcome is spawn-dependent, so gtire_hullsides exists
-- as an experimental knob rather than a guaranteed cure.
local function hullSides(r)
	local c = GetConVar("gtire_hullsides")
	local v = c and c:GetInt() or 0
	if v > 0 then return math.Clamp(v, 32, 128) end
	return math.Clamp(math.floor(24 + r * 0.6), 32, 64)
end
function GTire.BarrelHull(r, w, aspect, ax, n)
	local u, v = GTire.Basis(ax)
	n = n or hullSides(r)
	local cham = math.min(GTire.SidewallHeight(r, aspect) * 0.25, r * 0.2, w * 0.2)
	local rings = {{-0.5 * w, r - cham}, {-0.5 * w + cham, r}, {0.5 * w - cham, r}, {0.5 * w, r - cham}}
	local pts = {}
	for _, ring in ipairs(rings) do
		for j = 0, n - 1 do
			local th = (j + 0.5) / n * 2 * math.pi
			pts[#pts + 1] = ax * ring[1] + u * (ring[2] * math.cos(th)) + v * (ring[2] * math.sin(th))
		end
	end
	return pts
end

-- Sphere or barrel collider of radius r around the local axle, plus bounds that cover the whole tire.
function GTire.InitCollider(ent, r, w, aspect, ax, spherical, mat, boundR)
	local ok
	if spherical then
		ok = ent:PhysicsInitSphere(r, mat)
	else
		ok = ent:PhysicsInitConvex(GTire.BarrelHull(r, w, aspect, ax), mat)
	end
	if not ok then return false end
	ent:SetSolid(SOLID_VPHYSICS)
	ent:EnableCustomCollisions(true)
	local e = math.max(boundR or r, w * 0.5)
	ent:SetCollisionBounds(Vector(-e, -e, -e), Vector(e, e, e))
	return true
end

-- Exact ray test against the tire cylinder (radius r, width w around the world axle). Used for traces
-- (physgun, toolgun, bullets) so the whole visible tire is grabbable whatever the physics shape is.
function GTire.RayCylinder(pos, ax, r, w, start, delta)
	local u, v = GTire.Basis(ax)
	local o = start - pos
	local oy, dy = o:Dot(ax), delta:Dot(ax)
	local ox, dx, oz, dz = o:Dot(u), delta:Dot(u), o:Dot(v), delta:Dot(v)
	local hw = w * 0.5
	local t0, t1, n0 = -math.huge, math.huge, nil
	if math.abs(dy) < 1e-8 then
		if math.abs(oy) > hw then return end
	else
		local a, b = (-hw - oy) / dy, (hw - oy) / dy
		if a > b then a, b = b, a end
		t0, t1, n0 = a, b, ax * (dy > 0 and -1 or 1)
	end
	local A = dx * dx + dz * dz
	local C = ox * ox + oz * oz - r * r
	if A < 1e-8 then
		if C > 0 then return end
	else
		local B = 2 * (ox * dx + oz * dz)
		local disc = B * B - 4 * A * C
		if disc < 0 then return end
		local s = math.sqrt(disc)
		local a, b = (-B - s) / (2 * A), (-B + s) / (2 * A)
		if a > t0 then t0, n0 = a, "side" end
		t1 = math.min(t1, b)
	end
	if t0 > t1 or t1 < 0 or t0 > 1 then return end
	t0 = math.max(t0, 0)
	local hit = start + delta * t0
	local n
	if n0 == "side" or n0 == nil then
		local q = hit - pos
		n = q - ax * q:Dot(ax)
		if n:LengthSqr() < 1e-6 then n = -delta end
		n:Normalize()
	else
		n = n0
	end
	return {HitPos = hit, Fraction = t0, Normal = n}
end

function ENT:TestCollision(start, delta, isbox, extents)
	if isbox then return true end -- hull traces (player movement) use the physics shape
	if self:GetMode() == GTire.MODE_HOLO then return end
	return GTire.RayCylinder(self:GetPos(), self:GetAxleWorld(), self:GetRadius(), self:GetWidth(), start, delta)
end
