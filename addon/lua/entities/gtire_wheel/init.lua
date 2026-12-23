AddCSLuaFile("shared.lua")
AddCSLuaFile("cl_init.lua")
include("shared.lua")

local SKID = {"vehicles/v8/skid_lowfriction.wav", "vehicles/v8/skid_normalfriction.wav", "vehicles/v8/skid_highfriction.wav"}
local MATCVAR = CreateConVar("gtire_physmat", "phx_tire_normal", FCVAR_ARCHIVE, "Physics surface material of spawned tires.")
-- "rubber" was the old default, saved in players' configs; it behaves and sounds like a rubber block, not a tire
local function physMat()
	local m = MATCVAR:GetString()
	return (m == "" or m == "rubber") and "phx_tire_normal" or m
end

function ENT:SpawnFunction(ply, tr, class)
	if not tr.Hit then return end
	local e = ents.Create(class)
	local ang = Angle(0, ply:EyeAngles().y, 0)
	e:SetPos(tr.HitPos + tr.HitNormal * (e:GetRadius() + 1))
	e:SetAngles(ang)
	e:Spawn() e:Activate()
	return e
end

duplicator.RegisterEntityModifier("gtire_inertia", function(ply, ent, data)
	if IsValid(ent) and ent:GetClass() == "gtire_wheel" then
		duplicator.StoreEntityModifier(ent, "gtire_inertia", data)
		ent:QueueRebuild()
	end
end)

function ENT:Initialize()
	self:SetModel("models/hunter/misc/sphere025x025.mdl")
	self:DrawShadow(false)
	self:Rebuild()
	if WireLib then self.Inputs = WireLib.CreateSpecialInputs(self, {"Pressure"}, {"NORMAL"}) end
end

-- The wire source entity's owner, for permission checks on scripted changes: whoever the prop protection
-- (CPPI) says owns it, else its creator, else its driving player. No answer means nobody may edit through it.
function GTire.EntOwner(e)
	if not IsValid(e) then return end
	if e.CPPIGetOwner then local o = e:CPPIGetOwner() if IsValid(o) then return o end end
	if e.GetCreator then local o = e:GetCreator() if IsValid(o) then return o end end
	if e.GetPlayer then local o = e:GetPlayer() if IsValid(o) then return o end end
end

-- Who may change a tire's settings, the same rule the properties menu lives by: with prop protection it is
-- whoever can tool the tire; without it, its creator (or an admin / singleplayer).
function GTire.CanEdit(tire, ply)
	if not IsValid(tire) or tire:GetClass() ~= "gtire_wheel" then return false, "not a GTire" end
	if not IsValid(ply) or not ply:IsPlayer() then return false, "no editor" end
	if CPPI and tire.CPPICanTool then return tire:CPPICanTool(ply, "gtire") == true, "no permission" end
	local owner = GTire.EntOwner(tire)
	if IsValid(owner) then return owner == ply or ply:IsAdmin(), "not the owner" end
	return game.SinglePlayer() or ply:IsAdmin(), "unowned"
end

-- Every scripted entry point (wire input, Starfall, E2) sets pressure through here so the permission check
-- and the clamp cannot drift apart. Returns ok, reason.
function GTire.SetPressure(tire, ply, v)
	local ok, why = GTire.CanEdit(tire, ply)
	if not ok then return false, why end
	tire:SetPressure(math.Clamp(tonumber(v) or 0, 0, 1))
	return true
end

-- Wire input "Pressure": a 0-1 target. The wire's owner must be allowed to edit the tire, so wiring to
-- someone else's tire does nothing.
function ENT:TriggerInput(iname, value)
	if iname ~= "Pressure" then return end
	local src = self.Inputs and self.Inputs[iname] and self.Inputs[iname].Src
	GTire.SetPressure(self, GTire.EntOwner(src), value)
end

local function buildKey(self)
	return table.concat({self:GetRadius(), self:GetWidth(), self:GetAspect(), self:GetMode(), self:GetTireMass(),
		tostring(self:GetSpherical()), tostring(self:GetSoft()), self:GetSoftness(), tostring(self:GetAxleDir()),
		self:GetTreadShare()}, "|")
end

-- Settings set before Spawn (tool, dupes, stacking) also land here, after Initialize has already built with them;
-- the key check skips that pointless second build.
function ENT:QueueRebuild()
	if self._rq then return end
	self._rq = true
	timer.Simple(0, function()
		if not IsValid(self) then return end
		self._rq = nil
		if self._bk ~= buildKey(self) then self:Rebuild() end
	end)
end

-- Constraint tables of `ent` (minus any to `skip`), removed from it, for GTire.RestoreConstraints.
function GTire.TakeConstraints(ent, skip)
	local list = {}
	for _, c in ipairs(constraint.GetTable(ent)) do
		local keep = true
		for _, ed in pairs(c.Entity) do if IsValid(skip) and ed.Entity == skip then keep = false end end
		if IsValid(c.Constraint) and c.Constraint.GTireRing then keep = false end
		-- made and removed at run time by whatever owns them (ACE's brake locks), and their tables cannot remake them
		if c.DoNotDuplicate then keep = false end
		-- An Elastic's table has no length (nor a hydraulic's, built on one): constraint.Elastic takes the current
		-- distance as the rest length, so remaking it under a sitting car makes the compressed length the new rest and
		-- the suspension sags by it.
		if keep and IsValid(c.Constraint) and c.Constraint:GetClass() == "phys_spring" then
			c._gtLen = c.Constraint._gtLen or c.Constraint:GetInternalVariable("m_tempLength")
		end
		-- A Wire hydraulic's controller (the entity wired to an E2 for active suspension) is deleted with either end
		-- or the constraint, and the duplicator finds it again only while pasting a dupe. Keep it for RestoreConstraints.
		local ctl = keep and c.MyCrtl and Entity(c.MyCrtl)
		if IsValid(ctl) and ctl.SetConstraint then
			c._gtCtl = ctl
			ent:DontDeleteOnRemove(ctl)
			if IsValid(c.Constraint) then c.Constraint:DontDeleteOnRemove(ctl) end
		end
		if keep then list[#list + 1] = c end
	end
	constraint.RemoveAll(ent)
	-- A removed constraint still reads as valid until the end of the tick, and constraint.NoCollide refuses a pair that
	-- has one: unnamed, the old ones no longer stand in the way of the new.
	for _, c in ipairs(list) do
		if c.Type == "NoCollide" and IsValid(c.Constraint) then c.Constraint.Type = nil end
	end
	return list
end

-- GTire.ReleaseLatches / RetargetLatches live in gtire/sv_latches.lua, loaded at boot so the tool has them
-- even when this file was not (re)loaded.

-- Recreate constraints from GTire.TakeConstraints tables. References to entity index `oldIdx` move to `ent`,
-- with its local attachment points shifted by -`shift` (a replaced prop's centre offset).
function GTire.RestoreConstraints(list, oldIdx, ent, shift)
	local newIdx = ent:EntIndex()
	for _, c in ipairs(list) do
		local entList = {}
		for k, ed in pairs(c.Entity) do
			if ed.Index == oldIdx then
				ed.Index, ed.Entity, ed.Bone = newIdx, ent, 0
				-- the duplicator reads the attachment points from these entries, not from the table's LPos1/LPos2
				if shift then
					if ed.LPos then ed.LPos = ed.LPos - shift end
					if k == 1 and c.LocalAxis then c.LocalAxis = c.LocalAxis - shift end -- Axis/Motor: in Ent1's frame
				end
			end
			entList[ed.Index] = ed.Entity
		end
		-- a NoCollide that collapsed onto a single entity or a pair already seated is nothing to remake
		local skip = false
		if c.Type == "NoCollide" then
			local e1, e2
			for _, ed in pairs(c.Entity) do if e1 then e2 = ed.Entity else e1 = ed.Entity end end
			skip = e1 == e2
			if not skip and IsValid(e1) and IsValid(e2) then
				for _, nc in ipairs(constraint.FindConstraints(e1, "NoCollide")) do
					for _, ed in pairs(nc.Entity or {}) do
						if ed.Entity == e2 then skip = true break end
					end
					if skip then break end
				end
			end
		end
		c.Ent1, c.Ent2 = nil, nil
		local ctl = c._gtCtl
		if ctl then c.MyCrtl = nil end
		local ok, made, rope
		if not skip then ok, made, rope = pcall(duplicator.CreateConstraintFromTable, c, entList) end
		if not (ok and IsValid(made)) and not skip then
			print("[GTire] could not move a " .. tostring(c.Type) .. " constraint to tire #" .. newIdx .. ": " .. tostring(made))
		elseif c._gtLen then
			made:Fire("SetSpringLength", c._gtLen)
			made._gtLen = c._gtLen -- its m_tempLength still holds the distance it was made at
		end
		-- link the kept hydraulic controller the way Wire does when pasting, at the length it was holding
		if ok and IsValid(made) and IsValid(ctl) then
			local len = ctl.TargetLength
			made.MyCrtl, ctl.MyId = ctl:EntIndex(), ctl:EntIndex()
			ctl:SetConstraint(made, rope)
			ctl:DeleteOnRemove(made)
			if IsValid(rope) then ctl:DeleteOnRemove(rope) end
			for _, e in pairs(entList) do if IsValid(e) then e:DeleteOnRemove(ctl) end end
			made:DeleteOnRemove(ctl)
			-- SetConstraint took the new distance as its target; 0 means it never held one (the spring keeps _gtLen)
			if len and len > 0 then ctl:SetLength(len) else ctl.TargetLength = len or 0 end
		elseif IsValid(ctl) then
			ctl:Remove() -- nothing left to drive, as when its constraint is removed
		end
	end
end

--[[
	Parts nested where the replaced wheel's hollow hub was: an axle through the bore, brake plates, frame
	rails, seat bases. They never touched the prop's collision, but they reach inside the tire's solid hull,
	where they would grind the wheel or get squeezed out of it (a bus axle was flung out of the map and a
	gearbox mounted on it died with it). Anything in the tire's constraint family whose collision box reaches
	into its hull is no-collided: the same pass-through the hollow hub gave it for free. A soft tire's tread
	picks the pairs up in SyncTreadCollisions.
]]
local function reachesHull(e, o)
	local mn, mx = o:GetCollisionBounds()
	if not mn then return false end
	local ax = e:GetAxleWorld()
	local u, v = GTire.Basis(ax)
	local pos, lo1, hi1, lo2, hi2, lo3, hi3 = e:GetPos(), math.huge, -math.huge, math.huge, -math.huge, math.huge, -math.huge
	for _, x in ipairs({mn.x, mx.x}) do
		for _, y in ipairs({mn.y, mx.y}) do
			for _, z in ipairs({mn.z, mx.z}) do
				local rel = o:LocalToWorld(Vector(x, y, z)) - pos
				local a, b, c = rel:Dot(ax), rel:Dot(u), rel:Dot(v)
				lo1, hi1 = math.min(lo1, a), math.max(hi1, a)
				lo2, hi2 = math.min(lo2, b), math.max(hi2, b)
				lo3, hi3 = math.min(lo3, c), math.max(hi3, c)
			end
		end
	end
	local w = e:GetWidth() * 0.5
	if lo1 > w or hi1 < -w then return false end
	local ry = lo2 * hi2 < 0 and 0 or math.min(math.abs(lo2), math.abs(hi2))
	local rz = lo3 * hi3 < 0 and 0 or math.min(math.abs(lo3), math.abs(hi3))
	return ry * ry + rz * rz < e:GetRadius() * e:GetRadius()
end

function GTire.SeatCollider(e)
	if not IsValid(e:GetPhysicsObject()) then return end
	-- the vehicle the tire sits on: constrained entities, whatever they parent, and the CFW contraption.
	-- A driver's seat pod overlaps the front wheels without sharing a constraint, and a wedged-in pod
	-- carried a wheel 35 u off the ground.
	local fam = constraint.GetAllConstrainedEntities(e)
	local function belongs(o)
		if fam[o] then return true end
		if e.CFW_GetContraption and o.CFW_GetContraption and o:CFW_GetContraption() == e:CFW_GetContraption() then return true end
		local p = o
		for _ = 1, 8 do
			p = IsValid(p) and p:GetParent() or nil
			if not IsValid(p) then return false end
			if fam[p] then return true end
		end
		return false
	end
	for _, o in ipairs(ents.FindInSphere(e:GetPos(), e:GetRadius() + e:GetWidth())) do
		-- a just-dropped tread or the replaced prop still reads as a valid family member the tick it dies
		if o ~= e and o ~= e._ring and IsValid(o) and not o:IsMarkedForDeletion() and o:GetClass() ~= "gtire_tread"
			and o:GetMoveType() == MOVETYPE_VPHYSICS and belongs(o) and reachesHull(e, o) then
			constraint.NoCollide(e, o, 0, 0)
		end
	end
end

-- Soft tire tuning, derived from the user-facing pressure/softness so there is nothing new to learn:
--   travel  how far the tread can move toward the hub before the rim strikes (bump stop)
--   k, c    radial spring/damper, sized so the load uses half the travel: 10x the tire mass, or with AutoFit the
--           tire's share of the vehicle it is on (ENT:AutoFitThink keeps that current)
-- The tire's mass and inertia split between hub and tread by TreadShare: see GTire.TREAD_SHARE.
-- The tread used to be a 10% mass, 1% inertia extra on a full hub; driving torque then flipped it onto its side
-- under the hub, where it slid along like a puck and pulled the car off line.
local LOAD_PER_KG, ZETA, AXIAL = 10, 0.45, 8
local BUMP_RUBBER = 0.06 -- share of the sidewall left between rim and road when the rim strikes
local REST_DRIFT, REST_TIME = 0.15, 0.5 -- rest sleep: u, s

function GTire.SoftParams(e, pressure)
	pressure = pressure or e:GetPressure()
	local r, w = e:GetRadius(), e:GetWidth()
	local h = GTire.SidewallHeight(r, e:GetAspect())
	local travel = math.Clamp(h * (0.15 + 0.5 * e:GetSoftness() * (1 - pressure)), 0.3, h * 0.85)
	-- toward 0 pressure the tread can fold down to the rim whatever the softness
	travel = Lerp((1 - pressure) ^ 4, travel, h * 0.9)
	local load = e:GetAutoFit() and e._fitLoad or e:GetTireMass() * LOAD_PER_KG
	local g = math.max(physenv.GetGravity():Length(), 1)
	-- the load sits on half the travel, and on nearly all of it as the pressure goes to 0 (a flat runs on its rim)
	local k = load * g / ((0.5 + 0.45 * (1 - pressure) ^ 4) * travel)
	local c = 2 * ZETA * math.sqrt(k * load)
	-- The bump stop is the visible rim with the squashed rubber under it, not the travel: sized from the travel it sat
	-- well outside the drawn rim, and the tire stopped hard with rubber still left to squash.
	local bump = r - h + math.max(h * BUMP_RUBBER, 0.2)
	return {r = r, w = w, h = h, travel = travel, k = k, c = c, bump = bump}
end

-- Collider = barrel hull with the real width (default), or a sphere of the tire radius ("makespherical"),
-- which rolls cleanest at 400+ km/h but is as wide as it is tall.
-- Soft mode splits the tire in two bodies: this entity becomes the hub (rim-sized bump stop, takes the
-- user's constraints) and a gtire_tread ring carries the rubber collider. The ring's rotation is locked to
-- the hub by an engine constraint; its translation is held by an implicit spring in GTire.SoftStep.
-- A new physics object drops every constraint on the old one, so the user's constraints are taken off first and
-- put back after (as makespherical does).
function ENT:Rebuild()
	self._bk = buildKey(self)
	local latches = GTire.ReleaseLatches(self)
	local cons = IsValid(self:GetPhysicsObject()) and GTire.TakeConstraints(self, self._ring)
	self:BuildPhysics()
	if cons and IsValid(self:GetPhysicsObject()) then GTire.RestoreConstraints(cons, self:EntIndex(), self) end
	GTire.RetargetLatches(latches, self, self)
	GTire.SeatCollider(self)
	self:SyncTreadCollisions(true)
	GTire.RefreshWheelLinks(self)
end

-- Inertia about a local axle of the whole tire: a soft tire's tread turns with the hub, so it counts too.
function GTire.SpinInertia(e, axis)
	local p = e:GetPhysicsObject()
	if not IsValid(p) then return 0 end
	local I = (axis * p:GetInertia()):Length()
	local ring = e._ring
	if IsValid(ring) and IsValid(ring:GetPhysicsObject()) then I = I + (axis * ring:GetPhysicsObject():GetInertia()):Length() end
	return I
end

-- ACE/ACF gearboxes keep the wheel's inertia from when it was linked and scale their brakes by it; a soft tire's hub
-- alone has only part of it, so links to this tire are told the whole tire's after every build.
function GTire.RefreshWheelLinks(e)
	local p = e:GetPhysicsObject()
	if not IsValid(p) then return end
	for _, g in ipairs(ents.GetAll()) do
		if istable(g.WheelLink) then
			for _, L in pairs(g.WheelLink) do
				if istable(L) and L.Ent == e then
					if L.Axis then L.Axis = p:WorldToLocalVector(g:GetRight()) end
					if L.Inertia and L.Axis then L.Inertia = GTire.SpinInertia(e, L.Axis) end
				end
			end
		end
	end
end

-- Whether a constraint table switches off collisions between the entities it joins: the No Collide tool's
-- constraint, or the "nocollide" option of weld/axis/ballsocket.
local function isNoCollide(c)
	if c.Type == "NoCollide" then return true end
	local nc = c.nocollide
	return nc == true or (tonumber(nc) or 0) ~= 0
end

--[[
	Soft tires: the tread ring is a separate physics body, so a no-collide the player puts on the tire (which
	lands on the hub) would not stop the tread from hitting the car. Mirror them: the ring gets the hub's
	collision group, and its own NoCollide with everything the hub is no-collided with (and with the other
	tire's tread when that is a soft tire too). Checked a few times a second, and right after a rebuild.
]]
function ENT:SyncTreadCollisions(force)
	local ring = self._ring
	if not IsValid(ring) then return end
	local cg = self:GetCollisionGroup()
	if ring:GetCollisionGroup() ~= cg then ring:SetCollisionGroup(cg) ring:CollisionRulesChanged() end
	local n = table.Count(self.Constraints or {})
	if not force and n == self._ncCount and CurTime() < (self._ncFull or 0) then return end
	self._ncCount, self._ncFull = n, CurTime() + 2
	local want = {}
	for _, c in ipairs(constraint.GetTable(self)) do
		if isNoCollide(c) then
			local mine = false
			for _, ed in pairs(c.Entity) do if ed.Entity == ring then mine = true end end
			if not mine then
				for _, ed in pairs(c.Entity) do
					local e = ed.Entity
					if IsValid(e) and e ~= self and not e:IsWorld() then
						want[e] = true
						if IsValid(e._ring) then want[e._ring] = true end
					end
				end
			end
		end
	end
	local have = self._ncRing or {}
	for e, con in pairs(have) do
		if not want[e] or not IsValid(e) then
			if IsValid(con) then con:Remove() end
			have[e] = nil
		end
	end
	for e in pairs(want) do
		if not IsValid(have[e]) then have[e] = constraint.NoCollide(ring, e, 0, 0) end
	end
	self._ncRing = have
end

function ENT:BuildPhysics()
	local r = math.Clamp(self:GetRadius(), GTire.Limits.rmin, GTire.Limits.rmax)
	local ax = self:GetAxleLocal()
	local mat = physMat()

	local old = self:GetPhysicsObject()
	local vel, avel, frozen
	if IsValid(old) then vel, avel, frozen = old:GetVelocity(), old:GetAngleVelocity(), not old:IsMotionEnabled() end
	self:DropRing()
	self._ring, self._restT, self._ncRing, self._served, self._J, self._Jff, self._dPrev, self._aPrev, self._dv, self._dw = nil, 0
	self:StopMotionController()

	-- the player's collision group ("Disable collisions" etc.) is kept, only parked while in hologram mode
	if self:GetMode() == GTire.MODE_HOLO then
		if not self._holoCG then self._holoCG = self:GetCollisionGroup() end
		self:PhysicsDestroy()
		self:SetMoveType(MOVETYPE_NONE)
		self:SetSolid(SOLID_NONE)
		self:SetCollisionGroup(COLLISION_GROUP_WORLD)
		self:SetNotSolid(true)
		return
	end
	self:SetNotSolid(false)
	if self._holoCG then self:SetCollisionGroup(self._holoCG) self._holoCG = nil end

	local soft = self:GetSoft()
	local sp = soft and GTire.SoftParams(self)
	local ok
	if soft then
		ok = GTire.InitCollider(self, sp.bump, self:GetWidth() * 0.9, self:GetAspect(), ax, false, mat, r)
	else
		ok = GTire.InitCollider(self, r, self:GetWidth(), self:GetAspect(), ax, self:GetSpherical(), mat)
	end
	if not ok then return end
	self:SetMoveType(MOVETYPE_VPHYSICS)
	local p = self:GetPhysicsObject()
	if not IsValid(p) then return end
	-- inertia comes from the collision shape; SetMass rescales it. A hand-set inertia was far too large
	-- and the tire refused to spin or tip over.
	local m = self:GetTireMass()
	p:SetMass(m)
	p:SetMaterial(mat)
	p:SetDamping(0, 0)
	-- a replaced wheel keeps the inertia its builder gave it (scaled with any later mass change): suspensions held
	-- by ballsockets were tuned around it, and the collider's own let the wheels steer under load
	-- dupes are player-supplied: only trust a finite positive vector and mass
	local ki = self.EntityMods and self.EntityMods.gtire_inertia
	local function fin(v) return v == v and v > 0 and v < math.huge end
	local I = ki and isvector(ki.I) and fin(ki.I.x) and fin(ki.I.y) and fin(ki.I.z)
		and fin(ki.mass or -1) and ki.I * (m / ki.mass)
	if I then p:SetInertia(I) end
	p:EnableMotion(not frozen)
	if vel then p:SetVelocity(vel) p:SetAngleVelocity(avel) end
	p:Wake()

	self:StartMotionController()
	if soft then
		local ring = ents.Create("gtire_tread")
		ring:SetPos(self:GetPos())
		ring:SetAngles(self:GetAngles())
		ring:Spawn()
		if not ring:Setup(self, r, self:GetWidth(), self:GetAspect(), ax, self:GetSpherical(), mat) then
			ring:Remove()
			return
		end
		local rp = ring:GetPhysicsObject()
		-- The tire's mass splits between hub and tread by TreadShare: the tread on the ground is unsprung mass the
		-- car's suspension should not have to carry, and the hub keeps enough that constraints act on a wheel of
		-- the mass they were built for (a lighter share braked at half rate before hub-tread torque was shared).
		rp:SetMass(m)
		I = I or rp:GetInertia()
		local s = math.Clamp(self:GetTreadShare(), GTire.TREAD_MIN, GTire.TREAD_MAX)
		p:SetMass(m * (1 - s)) p:SetInertia(I * (1 - s))
		rp:SetMass(m * s) rp:SetInertia(I * s)
		if vel then rp:SetVelocity(vel) rp:SetAngleVelocity(avel) end
		-- rotation locked both ways, translation left free for the spring
		local con = constraint.AdvBallsocket(self, ring, 0, 0, vector_origin, vector_origin, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1)
		-- Hidden from the Contraption Framework (ACE/ACF): it links whatever a constraint joins a tick after the
		-- constraint is made, reading Ent2. Linked, the ring was still in its graph while the tire was being removed
		-- and CFW errored ("pairs got nil" in floodFill). Ent2 is put back once CFW has looked.
		if IsValid(con) then
			con.GTireRing = true
			con.DoNotDuplicate = true -- recreated by BuildPhysics; the tread ring isn't in dupes, so copying it errors at paste
			con.Ent2 = nil
			timer.Simple(0, function() timer.Simple(0, function()
				if IsValid(con) and IsValid(ring) then con.Ent2 = ring end
			end) end)
		end
		self._ring, self._sp = ring, sp
		self:AddToMotionController(rp)
	end
end

-- Spring-damper between hub and ring. Worked out once per physics step and handed to VPhysics as forces returned
-- from the motion controller (ENT:PhysicsSimulate), not once per server tick: VPhysics steps every 15 ms whatever the
-- tickrate, and contact acts inside the step, so a spring applied from a Tick hook fights the ground out of step
-- with it (found in ACE customs, where per-tick brakes chattered the same way).
--
-- Returned forces, not ApplyForceCenter: measured on a moving body, an ApplyForceCenter / AddVelocity impulse only
-- moves it a step later (it reports the new velocity at once, but the step moves it at the old one), and
-- SetVelocity loses a step of motion. A returned force acts in the same step, before contacts and constraints are
-- solved, the way gravity does. Every earlier version pushed one step late, which is what made it unstable and made
-- VPhysics report tens of u/s between hub and tread with nothing moving.
--
-- The masses the spring really moves are unknown: on a car the hub carries a share of the whole car and the ground
-- holds the tread, only softly. Solving the step with the car's mass blew the car apart; solving it with the free
-- hub+tread mass is stable but carries a twentieth of a steady load. So the step uses the free mass and the steady
-- load is learned on top of it (see below).
local GROUND_REACH = 1.5 -- u past the tread radius that still counts as on the ground
-- How fast the steady load is learned: on the ground over LOAD_TAU_K steps per (load mass / free mass), slower for
-- heavier loads, or the learning and the car's bounce on the spring feed each other (a fixed 0.2 s grew a 1.5 Hz
-- bounce). In the air it is let go over AIR_TAU seconds.
local LOAD_TAU_K, AIR_TAU = 3, 0.03
local ROT_OM, ROT_ZETA = 12, 1 -- rotational spring-damper closing what the IVP rotation lock slips, rad/s
local ROLL_CRR = CreateConVar("gtire_rollres", "0.02", FCVAR_ARCHIVE, "tire rolling resistance: drag torque as a share of radial load times radius, 0 to disable")
GTire.SoftRev = 13 -- shown by gtire_debug, so a log says which spring code made it

local LEAN_C, LEAN_CAP = 6, 0.5 -- lean damping: rate (1/s) and its cap as a share of the torque that tips the tire over
local U2M = 0.0254 -- VPhysics inertia is in kg m^2

-- Rotation from angles `a` to `b` as a world vector, degrees. Small angles only.
local function rotBetween(a, b)
	return (a:Forward():Cross(b:Forward()) + a:Right():Cross(b:Right()) + a:Up():Cross(b:Up())) * (0.5 * 180 / math.pi)
end

-- A torque returned from PhysicsSimulate is taken in the body's own frame, even with SIM_GLOBAL_FORCE where the
-- force is in the world's. This is the one that turns `phys` by `dw` (world, deg/s).
local function torqueFor(phys, dw)
	return phys:WorldToLocalVector(dw) * phys:GetInertia()
end

--[[
	What the contact patch of a real tire takes out of its motion and VPhysics does not: rolling resistance, and the
	damping of side-to-side rocking on the tread. VPhysics even puts energy in: a convex hull disturbed from rest
	speeds up on flat ground (a bare 3000 kg barrel reached 60 u/s in 40 s), and a wide tire rocks shoulder to
	shoulder for seconds.
	`body` is what touches the ground, N the ground's impulse on it this step, n down in the wheel plane. Leaves
	hub._dv / hub._dw, the velocity change of the whole tire, rolling kept without slip.
	Rolling resistance acts like static friction near a standstill: never more than half of the speed that is left,
	since the speed is known a step late.
]]
function GTire.ContactDrag(hub, body, N, n, dt)
	local ang, prev = body:GetAngles(), hub._aPrev
	hub._aPrev, hub._dv, hub._dw, hub._Jdrag = ang, nil, nil, nil
	if not prev or not n or N <= 0 then return end
	local a, r = hub:GetAxleWorld(), hub:GetRadius()
	local ring = hub._ring
	local bodies = {hub:GetPhysicsObject(), IsValid(ring) and ring:GetPhysicsObject() or nil}
	local m, It = 0, 0
	local f = a:Cross(n) -- backward for a wheel turning +a
	f:Normalize()
	for _, p in ipairs(bodies) do
		m = m + p:GetMass()
		It = It + (p:WorldToLocalVector(f) * p:GetInertia()):Length()
	end
	-- turning rates from the pose: at a crawl the reported ones hold contact-solver spin that never happens
	local turn = rotBetween(prev, ang) / dt
	local w = body:LocalToWorldVector(body:GetAngleVelocity()):Dot(a)
	if math.rad(math.abs(w)) * r < 100 then w = turn:Dot(a) end
	local v = math.rad(w) * r
	local dv = math.min(ROLL_CRR:GetFloat() * N / m, math.abs(v) * 0.5) * (v > 0 and 1 or -1)
	hub._dv, hub._dw = f * dv, a * -math.deg(dv / r)
	hub._Jdrag = hub._dv * m

	-- none past the balance point: a tire going over goes over
	local hw = hub:GetWidth() * 0.5
	local tilt = math.abs(a.z) / math.sqrt(math.max(1 - a.z * a.z, 1e-6))
	local share = 1 - tilt * r / hw
	if share <= 0 then return end
	local wl = math.rad(turn:Dot(f))
	local Ic = It + m * (r * U2M) ^ 2
	local dl = math.min(LEAN_C * dt * Ic / It, 0.5) * math.abs(wl)
	dl = math.min(dl, LEAN_CAP * N * hw * U2M * U2M / It) * share
	hub._dw = hub._dw - f * math.deg(dl * (wl > 0 and 1 or -1))
end

-- The contraption's mass over the tires on it: where the learned load starts. Cached a second: it walks the
-- constraint graph, and the spring step asks for it every physics step.
-- The physgun carries an object at a 50 t mass: counted, it resized every AutoFit spring on a lifted car 14x
-- stiffer under the wheels still on the ground, which threw the car up. While a part is held the last share stays.
function GTire.LoadShare(hub)
	local now = CurTime()
	if hub._shareT and now - hub._shareT < 1 then return hub._share end
	local total, n, held = 0, 0, false
	for _, e in pairs(constraint.GetAllConstrainedEntities(hub)) do
		local p = e:GetPhysicsObject()
		if e._held then
			held = true
		elseif IsValid(p) and e:GetClass() ~= "gtire_tread" then
			total = total + p:GetMass()
		end
		if e:GetClass() == "gtire_wheel" then n = n + 1 end
	end
	if held and hub._share then
		hub._shareT = now
		return hub._share
	end
	hub._share, hub._shareT = total / math.max(n, 1), now
	return hub._share
end

-- Everything joined to the tire, which the ground check must look through: on the Volvo a prop under the wheel
-- centre was "ground", so a lifted car never left it. Refreshed every second.
function GTire.OwnParts(hub)
	local now = CurTime()
	if hub._ownT and now - hub._ownT < 1 then return hub._own end
	local list = {}
	for _, e in pairs(constraint.GetAllConstrainedEntities(hub)) do list[#list + 1] = e end
	if IsValid(hub._ring) then list[#list + 1] = hub._ring end
	list[#list + 1] = hub
	hub._own, hub._ownT = list, now
	return list
end

function GTire.SoftStep(hub, dt)
	local ring = hub._ring
	if not IsValid(ring) then return end
	local ph, pr = hub:GetPhysicsObject(), ring:GetPhysicsObject()
	if not IsValid(ph) or not IsValid(pr) or not pr:IsMotionEnabled() then return end
	local sp = hub._sp
	local mh, mr = ph:GetMass(), pr:GetMass()
	local hubFixed = not ph:IsMotionEnabled()
	local mu = hubFixed and mr or mr * mh / (mr + mh)
	local a = hub:GetAxleWorld()
	local d = pr:GetPos() - ph:GetPos()
	-- How fast they really moved apart over the last step, from positions. The velocity VPhysics reports can hold
	-- what the contact solver handed the tread to push it back out of the ground, which never becomes motion: on the
	-- Volvo it read 60-120 u/s with nothing moving, and damping that runs the spring away.
	local vrel = hub._dPrev and (d - hub._dPrev) / dt or pr:GetVelocity() - ph:GetVelocity()
	hub._dPrev = d
	local xa, va = a * d:Dot(a), a * vrel:Dot(a)
	local xr, vr = d - xa, vrel - va
	-- The implicit step is solved with the free pair's mass, the lightest thing the spring can be moving, so it is
	-- stable whatever holds the tread. But under a steady load it carries only k * x / (1 + dt*c/mu + dt^2*k/mu),
	-- about a twentieth (the car sat on the hubs' bump stops). So the load it carries on average is learned and
	-- applied as a steady push, like gravity, with the step centred on the deflection that load gives: at rest the
	-- step's own share goes to zero and the spring carries exactly k * x. Off the ground the load is let go fast.
	local function part(x, v, k, c, m)
		local vn = (v - x * (dt * k / m)) / (1 + dt * c / m + dt * dt * k / m)
		return (vn - v) * m
	end
	local g = physenv.GetGravity()
	local gl = g:Length()
	-- On the ground when something is under the tread within reach, looking down in the wheel's own plane (where the
	-- contact patch is). Straight down from the centre a tilted wheel reaches the ground from far up, so a big tire
	-- held tilted in the air counted as grounded; a wheel lying on its side carries nothing radially.
	local down = g - a * g:Dot(a)
	local dl = down:Length()
	-- a tilted wide tire rests on its lower shoulder: the centre plane sits ~half-width*sin(tilt) up,
	-- so start the trace shifted toward the low end of the axle or grounded flickers off while the
	-- tread still carries the tire (seen rocking a w 70 monster in a gtire_debug log)
	local tstart = pr:GetPos()
	local s = a:Dot(g / gl)
	if math.abs(s) > 0.01 then tstart = tstart + a * (0.4 * sp.w) * (s > 0 and 1 or -1) end
	local gtr = dl > 0.5 * gl and util.TraceLine({start = tstart, endpos = tstart + down * ((sp.r + GROUND_REACH) / dl), filter = GTire.OwnParts(hub), mask = MASK_SOLID})
	local grounded = gtr and gtr.Hit or false
	hub._grounded = grounded
	-- Soft only toward the road (down in the wheel plane), like a tire's carcass; fore-aft and sideways get AXIAL times
	-- the stiffness. That is nominal: with no learned load in those directions the step caps what they hold steadily
	-- near mu/dt^2, measured at about 1/26 of it (the tread sat 3-5 u back under hard braking, research/t9_drift.lua).
	local n = dl > 0.5 * gl and down / dl
	local xn, vn, xt, vt = xr, vr, vector_origin, vector_origin
	if n then
		xn, vn = n * xr:Dot(n), n * vr:Dot(n)
		xt, vt = xr - xn, vr - vn
	end
	-- A physgun-held tire can still see the ground under it, but the physgun holds it, not the spring:
	-- letting it learn load there left it sprung as if still carrying the car when put down (rigid, then soft).
	local loaded = grounded and not hub._held and not ring._held
	if not hub._Jff and loaded then hub._Jff = g * (GTire.LoadShare(hub) * dt) end -- start from an even share of the contraption
	local stored = hub._Jff or vector_origin
	local Jff = n and n * stored:Dot(n) or stored - a * stored:Dot(a)
	-- A spring pushes k * x and no more. Pressed into the ground the learned load grew to several times the tire's
	-- weight, and once let go it kept pushing the hub up off the tread on the ground: the tire hung in the air and sank
	-- back over seconds. Capped here, the learned value still relaxes at its own pace below.
	if n then
		local hold = sp.k * math.min(math.max(-xr:Dot(n), 0), sp.travel) * dt
		-- rubber hysteresis: on the way out the carcass returns only part of the force it compressed with,
		-- the difference is the energy a real tire turns to heat. Measured why it matters: with the full
		-- force on rebound a compression slam came back out faster than it went in (vrelz -92 in, +165 out
		-- on the BTR log) - a spring that returns everything it takes is a bounce pump, not a tire.
		-- Ramped in with the extension speed, not switched on its sign: a statically loaded tire (parked, or the
		-- outer side in a long turn) jitters around zero speed, and a 40% step in force on every sign flip made
		-- the car chatter at ~7 Hz (gtire_debug: Jz toggling 12000/8000 step to step on a leaned MRAP).
		hold = hold * (1 - (1 - GTire.REBOUND) * math.Clamp(vr:Dot(n) / GTire.REBOUND_V, 0, 1))
		if Jff:Dot(n) > hold then Jff = n * hold end
		-- and no less either: a learned load is slow (seconds on a car), so a load that grew (the outer tires in
		-- a turn) sank the tire far past its travel until learned, and the side that was unloaded sank late
		-- once the turn ended - the car tipped the other way after the suspension had settled
		local floor = loaded and hold or 0
		if Jff:Dot(n) < floor then Jff = n * floor end
	end
	-- The carcass cannot store past the rim strike: the spring displacement saturates at the travel and
	-- radial motion beyond it is eaten, not stored. The hub and the ring do not collide (the hub sits inside
	-- the ring's solid hull), so a physgun slam squeezes the pair far past the travel, and a linear spring
	-- there banked several times the designed energy and paid it back as mega-bounces and hub-ring oscillation
	-- (gtire_debug rev12: defl 98-195 against travel 68 after physgun slams).
	local xnC = n and n * math.Clamp(xr:Dot(n), -sp.travel, sp.travel) or xn
	local Jr = Jff + part(xnC + Jff / (sp.k * dt), vn, sp.k, sp.c, mu)
	if n then
		local over = math.abs(xr:Dot(n)) - sp.travel
		if over > 0 then Jr = Jr - n * (vn:Dot(n) * mu * 0.35) end
	end
	-- The carcass pushes much better than it pulls: stretched past concentric the sidewall still holds the
	-- tread, but weakly. Full tension was real trouble, not theory: a compressed tire bouncing off the road
	-- got yanked back into the hub on the rebound and slammed into compression again, a self-sustaining
	-- jiggle on vehicle wheels (gtire_debug log of a BTR: impulses alternating +33k/-16k every step, ring
	-- bouncing at 190 u/s). Zero tension was worse: the hub pogoed 20 u off the tread with nothing to
	-- restrain it. A weak share restrains without yanking.
	if n and Jr:Dot(n) < 0 then
		-- Weak near concentric, going taut as the stretch nears the travel, like a sidewall: flat TENSION let
		-- a hanging tread sag far past concentric (a 2500 kg ring hung 43 u down on a w 200 monster in a
		-- gtire_debug log) and the wheel looked broken next to a rigid prop. The ramp leaves the rebound
		-- behaviour near concentric - where the ground response was tuned - unchanged.
		local share = GTire.TENSION + (1 - GTire.TENSION) * math.min(math.max(xr:Dot(n), 0) / math.max(sp.travel, 1), 1) ^ 2
		Jr = Jr - n * (Jr:Dot(n) * (1 - share))
	end
	-- Rotation: the IVP lock between hub and tread slips degrees under load (measured 5-10 deg on a
	-- parked car), and nothing else uprights the hub: it never touches the ground, and the spring's
	-- forces all pass through its centre, torque-free. The heavy hub then hangs off the suspension as a
	-- pendulum and the pair ends leaned or flopped where a rigid wheel's contact patch keeps it upright
	-- (stock prop wheels on the same mount sat at 0 deg, gtires at 12-25 and oscillating). So the step
	-- also closes the rotation the lock was meant to hold: a spring-damper pair pulling the hub's frame
	-- onto the tread's, solved backward-Euler like the linear spring above and returned through the
	-- controller below, so it acts inside the same step. Equal and opposite on the pair: it can only
	-- ever move rotation between them, not pump the car.
	hub._Tq = nil
	if not hubFixed then
		local ah, ar = ph:GetAngles(), pr:GetAngles()
		local err = rotBetween(ah, ar)
		local wh, wr = ph:LocalToWorldVector(ph:GetAngleVelocity()), pr:LocalToWorldVector(pr:GetAngleVelocity())
		local wrel = wh - wr
		local Ih, Ir = ph:GetInertia(), pr:GetInertia()
		local Ish, Isr = (Ih.x + Ih.y + Ih.z) / 3, (Ir.x + Ir.y + Ir.z) / 3
		local Imu = Ish * Isr / (Ish + Isr)
		local om2, zom = ROT_OM * ROT_OM, 2 * ROT_ZETA * ROT_OM
		local wn = (wrel + err * (dt * om2)) / (1 + dt * zom + dt * dt * om2)
		hub._Tq = (wn - wrel) * Imu -- impulse on the hub (world, deg/s); the tread takes the opposite
	end
	local tau = AIR_TAU
	if loaded then
		-- tau from the real carried mass, not the learned value: a huge stored impulse made tau huge too,
		-- which locked the stale load in place instead of letting it relax (tau read 68 s on a held tire).
		tau = LOAD_TAU_K * math.max(mh, GTire.LoadShare(hub)) * dt / mu
	end
	-- frozen while physgun-held: the fast in-air relaxation is right for flight, but held it charges the
	-- learned load up to whatever the physgun presses the tire down with, and letting go then leaves it
	-- there to discharge slowly - stored energy that floats the tire off the ground for seconds
	-- (gtire_debug rev12, and the press test: pop 127 u from a charged press vs 19 u uncharged).
	if not hub._held and not ring._held then
		hub._Jff = stored + (Jr - stored) * math.min(1, dt / tau)
	end
	local J = Jr + part(xt + xa, vt + va, sp.k * AXIAL, sp.c * math.sqrt(AXIAL), mu)

	-- Rolling drag off the carried load, not the spring's impulse this step: the impulse oscillates as the tread
	-- micro-bounces at speed (and the hysteresis cap halves it on every rebound), while the time-average normal
	-- force is always the weight on the tire. The faceted hull micro-hops at speed, and the drag skipping the
	-- airborne steps of a hop undercounts it, so it bridges short flights.
	if grounded then hub._gTime = CurTime() end
	local rolling = loaded and not hubFixed and CurTime() - (hub._gTime or -1) < 0.08
	local N = rolling and n and (GTire.LoadShare(hub) + mr) * gl * dt or 0
	GTire.ContactDrag(hub, pr, N, n, dt)

	-- Stillness from how far they drift from where the rest window began
	local hp, rp = ph:GetPos(), pr:GetPos()
	if hub._hpPrev then
		hub._dbgVh, hub._dbgVr = (hp - hub._hpPrev) / dt, (rp - hub._rpPrev) / dt
	end
	hub._hpPrev, hub._rpPrev = hp, rp
	local ah2, ar2 = ph:GetAngles(), pr:GetAngles()
	if hub._haPrev then
		hub._dbgSpinH = rotBetween(hub._haPrev, ah2):Dot(a) / dt
		hub._dbgSpinR = rotBetween(hub._raPrev, ar2):Dot(a) / dt
	end
	hub._haPrev, hub._raPrev = ah2, ar2
	local still = hub._anchorH and hp:DistToSqr(hub._anchorH) < REST_DRIFT ^ 2 and rp:DistToSqr(hub._anchorR) < REST_DRIFT ^ 2
	if still then
		hub._restT = hub._restT + dt
	else
		hub._anchorH, hub._anchorR, hub._restT = hp, rp, 0
	end
	hub._defl = xr:Length()
	hub._dbgJ, hub._dbgJff, hub._dbgHit = J, Jff, gtr and gtr.HitPos or nil
	hub._dbgLoadKg = Jff:Dot(g) / (gl * gl * dt)
	if GTire.Debug then
		local gn = g / gl
		GTire.DebugRow(hub, {grounded = grounded, groundHit = not gtr and "tilted" or gtr.HitWorld and "world" or IsValid(gtr.Entity) and gtr.Entity:GetClass() or "-",
			hubFixed = hubFixed, defl = hub._defl, loadKg = Jff:Dot(g) / (gl * gl * dt), tau = tau, x0z = (-Jff / (sp.k * dt)):Dot(gn),
			dz = d:Dot(gn), vrelz = vrel:Dot(gn), Jz = J:Dot(gn), hubZ = hp.z, ringZ = rp.z, hubVz = hub._dbgVh and hub._dbgVh:Dot(gn) or 0, ringVz = hub._dbgVr and hub._dbgVr:Dot(gn) or 0})
	end
	return J
end

-- The controller holds the hub and the ring and calls this once per physics step for each (a frozen or sleeping
-- object is not called). The spring is worked out on whichever call of a step comes first; the second call of the
-- same body means a new step. J is the impulse on the ring, the hub takes the opposite; returned as a force over dt.
-- A hard tire has no spring: only the contact patch's drag.
function ENT:PhysicsSimulate(phys, dt)
	local ring = self._ring
	local isHub = phys:GetEntity() == self
	local F, T = vector_origin, vector_origin
	if ring then
		local key = isHub and "hub" or "ring"
		local served = self._served
		if not served or served[key] then
			self._lastCalls = served and ((served.hub and "H" or "-") .. (served.ring and "R" or "-")) -- for gtire_debug
			served = {}
			self._served, self._J = served, GTire.SoftStep(self, dt)
		end
		served[key] = true
		if not self._J then return F, T, SIM_NOTHING end
		F = isHub and -self._J or self._J
		if self._Tq then T = phys:WorldToLocalVector(isHub and self._Tq or -self._Tq) end
	else
		local g = physenv.GetGravity()
		local a = self:GetAxleWorld()
		local n = g - a * g:Dot(a)
		local gl = g:Length()
		if self._gnd then self._gTime = CurTime() end
		local rolling = not self._held and CurTime() - (self._gTime or -1) < 0.08
		n = rolling and n:Length() > 0.5 * gl and n:GetNormalized()
		GTire.ContactDrag(self, phys, n and GTire.LoadShare(self) * gl * dt or 0, n, dt)
	end
	if self._dv then
		F = F + self._dv * phys:GetMass()
		T = T + torqueFor(phys, self._dw)
	end
	return T / dt, F / dt, SIM_GLOBAL_FORCE
end

--[[
	Rest sleep. Only on the ground and out of the physgun: held still in the air it once slept there and stayed
	floating after being let go. The spring has to push every step to carry the hub's weight, so VPhysics never sees a soft tire
	(or anything constrained to it) come to rest, and it never sleeps. Once hub and tread have sat still on the
	ground for REST_TIME, both are put to sleep where they are: a sleeping object gets no gravity and no
	simulate call, so the spring pauses with it, and VPhysics wakes them on any contact, push or constraint
	change, after which the spring resumes from the same gap. (A weld at rest, as in the ACE customs brake hold,
	was tried: a new weld takes ~6 ticks to hold, and running the spring through that hand-over blew up.)
]]
hook.Add("OnPhysgunPickup", "GTire_Held", function(_, e) e._held = true end)
hook.Add("PhysgunDrop", "GTire_Held", function(_, e) e._held = nil end)

function ENT:RestSleep()
	local ring = self._ring
	if not IsValid(ring) or (self._restT or 0) <= REST_TIME or not self._grounded or self._held or ring._held then return end
	local ph, pr = self:GetPhysicsObject(), ring:GetPhysicsObject()
	if ph:IsAsleep() and pr:IsAsleep() then return end
	for _, p in ipairs({ph, pr}) do
		p:SetVelocity(vector_origin)
		p:Sleep()
	end
	self._restT = 0
end

-- AutoFit: once a second, the tire's share of whatever it is joined to; when that moves by more than 10% the spring is
-- resized for it in place (travel and the bump stop do not depend on load, so nothing is rebuilt).
function ENT:AutoFitThink()
	if not self:GetAutoFit() or not self:GetSoft() or not self._sp then return end
	local now = CurTime()
	if self._fitT and now - self._fitT < 1 then return end
	self._fitT = now
	local share = math.max(GTire.LoadShare(self), self:GetTireMass())
	if self._fitLoad and math.abs(share - self._fitLoad) < 0.1 * self._fitLoad then return end
	self._fitLoad = share
	self:RetuneSpring()
end

-- Pressure (and AutoFit's load) is spring tuning, not shape: the collider never depends on it (the bump stop
-- comes from radius and sidewall), so it retunes in place instead of rebuilding and re-seating constraints.
function ENT:RetuneSpring(pressure)
	if not self._sp then return end
	local sp = GTire.SoftParams(self, pressure)
	self._sp.k, self._sp.c, self._sp.travel = sp.k, sp.c, sp.travel
end

-- The duplicator copies a scripted entity's whole Lua table, so a dupe carried this tire's runtime state: the
-- Contraption Framework's _links/_contraption (its graph then held the original's links, and removing the pasted car
-- errored in floodFill) and the spring's _ring/_Jff/_dPrev (the pasted hub sprang against the original's tread).
-- Every "_" field is runtime state: none go into a dupe, and any in an older saved dupe are dropped on paste.
local function dropRuntime(t)
	for k in pairs(t) do
		if isstring(k) and k:sub(1, 1) == "_" then t[k] = nil end
	end
end
-- The constraint list goes too: the table is not deep-copied, so original and paste would add to the same one.
function ENT:OnEntityCopyTableFinish(data)
	dropRuntime(data)
	data.Constraints = nil
end
-- The tread built when the pasted tire spawned goes with its field: left behind it is a loose, invisible, solid ring.
function ENT:OnDuplicated()
	for _, t in ipairs(ents.FindByClass("gtire_tread")) do
		if t.Hub == self then
			constraint.RemoveAll(t)
			t:Remove()
		end
	end
	dropRuntime(self:GetTable())
	self:QueueRebuild()
end
function ENT:PostEntityPaste() self:QueueRebuild() end

function ENT:PhysicsCollide(data, phys)
	if data.Speed > 250 and data.DeltaTime > 0.15 then
		self:EmitSound("physics/rubber/rubber_tire_impact_hard" .. math.random(1, 3) .. ".wav", 60, math.random(90, 110), math.min(1, data.Speed / 1200))
	end
end

-- The client flex trace must skip whatever the tire does not physically touch: props no-collided to it.
-- Constraints are server-only, so the indices go out as a networked string (refreshed once a second).
function ENT:SendNoCollides()
	if (self._ncT or 0) > CurTime() then return end
	self._ncT = CurTime() + 1
	local ids = {}
	for _, c in ipairs(constraint.FindConstraints(self, "NoCollide")) do
		local o = c.Ent1 == self and c.Ent2 or c.Ent1
		if IsValid(o) then ids[#ids + 1] = o:EntIndex() end
	end
	local s = table.concat(ids, ",")
	if self:GetNWString("gtire_nc") ~= s then self:SetNWString("gtire_nc", s) end
end

-- Squeal: slip from wheel surface speed vs ground speed (longitudinal) and axle-direction speed (lateral).
function ENT:Think()
	self:NextThink(CurTime() + 0.03)
	self:SendNoCollides()
	if self:GetMode() == GTire.MODE_HOLO then return true end
	local p = self:GetPhysicsObject()
	if not IsValid(p) then return true end
	self:RestSleep()
	self:AutoFitThink()
	self:SyncTreadCollisions()
	local r = self:GetRadius()
	local pos = self:GetPos()
	local tr = util.TraceLine({start = pos, endpos = pos - Vector(0, 0, r + 3), filter = self, mask = MASK_SOLID})
	self._gnd = tr.Hit and tr.HitNormal or nil
	if not GetConVar("gtire_squeal"):GetBool() then return true end
	local slip = 0
	if tr.Hit then
		local v = p:GetVelocity()
		local axle = self:GetAxleWorld()
		local fwd = axle:Cross(tr.HitNormal) fwd:Normalize()
		local vf = v:Dot(fwd)
		local vlat = v:Dot(axle)
		local wl = p:GetAngleVelocity()
		local w = math.rad(math.abs(wl:Dot(self:GetAxleLocal())))
		local speed = math.sqrt(vf * vf + vlat * vlat)
		if speed > 120 or w * r > 120 then
			local longi = math.abs(math.abs(vf) - w * r) / math.max(math.abs(vf), w * r, 150)
			local lat = math.abs(vlat) / math.max(speed, 150)
			slip = math.Clamp(math.max(longi - 0.25, 0) * 1.6 + math.max(lat - 0.2, 0) * 2, 0, 1)
		end
	end
	self._slip = Lerp(0.35, self._slip or 0, slip)
	if math.abs(self._slip - self:GetSlip()) > 0.02 then self:SetSlip(self._slip) end
	if self._slip > 0.12 and self:GetSqueal() then
		if not self._snd then self._snd = CreateSound(self, SKID[2]) self._snd:PlayEx(0, 100) end
		self._snd:ChangeVolume(math.min(1, self._slip * 1.3), 0.05)
		self._snd:ChangePitch(math.Clamp(80 + self._slip * 40 + 200 / math.max(r, 6), 60, 160), 0.05)
	elseif self._snd then
		self._snd:ChangeVolume(0, 0.1)
		if self._slip < 0.03 then self._snd:Stop() self._snd = nil end
	end
	return true
end

-- Constraints first, then the ring: the Contraption Framework (ACE/ACF) unlinks bodies as their constraints go,
-- and a ring removed together with the hub was still in its link graph with its links already cleared, which
-- errored in its flood fill whenever a soft tire was deleted.
function ENT:DropRing()
	local ring = self._ring
	if not IsValid(ring) then return end
	constraint.RemoveAll(ring)
	ring:Remove()
end

function ENT:OnRemove()
	if self._snd then self._snd:Stop() end
	self:DropRing()
	-- Leave nothing in the Contraption Framework's graph. Its removal hook takes one count off each link and leaves the
	-- rest to the constraints' own removal; on tires a count was left over and the baseplate kept a link to the removed
	-- tire, so every later removal in the car errored in its flood fill (and Adv Entity Markers kept the dead tire).
	-- Disconnecting through CFW itself keeps its contraption bookkeeping right, whichever runs first.
	if CFW and CFW.disconnect and istable(self._links) then
		for idx, link in pairs(self:GetCFWLinks()) do
			for _ = 1, math.max(link.count or 1, 1) do
				if not (self._links and self._links[idx]) then break end
				local ok, err = pcall(CFW.disconnect, self, idx)
				if not ok then print("[GTire] CFW disconnect: " .. tostring(err)) break end
			end
		end
	end
	if GTire.CheckCFWSoon then GTire.CheckCFWSoon("removing tire #" .. self:EntIndex()) end
end

-- Contact-patch scrub: VPhysics has almost no resistance to spinning about the contact normal, so a tire
-- spun on the ground turns forever like a globe. Bleed off only that component; rolling about the axle is untouched.
local SCRUB = 4 -- 1/s
function ENT:PhysicsUpdate(p)
	local n = self._gnd
	if not n then return end
	local w = p:LocalToWorldVector(p:GetAngleVelocity())
	local spin = w:Dot(n)
	if math.abs(spin) < 1 then return end
	local k = math.min(1, SCRUB * engine.TickInterval())
	-- a delta, not SetAngleVelocity: overwriting the whole angular velocity here fed energy in (tires hopped 200u)
	p:AddAngleVelocity(p:WorldToLocalVector(n * (-spin * k)))
end
