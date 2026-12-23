cleanup.Register("gtire_wheel")
if SERVER then
	CreateConVar("sbox_maxgtire_wheel", "50", FCVAR_ARCHIVE, "Maximum GTires a player can spawn (-1 = no limit).")
end

TOOL.Category = "Construction"
TOOL.Name = "#tool.gtire.name"

TOOL.ClientConVar = {
	radius = "16.6", width = "10.8", aspect = "0.55", mass = "40",
	pressure = "0.6", softness = "1", mode = "0", spherical = "0", soft = "0", autofit = "1",
	treadshare = tostring(GTire.TREAD_SHARE), axis = "0", hiderim = "0", segments = "32", wheelsqueal = "1",
	stack_count = "1", stack_dir = "0", stack_gap = "0", stack_weld = "1",
}

TOOL.Information = {
	{name = "left"}, {name = "right"}, {name = "reload"},
}

local function limits(r, w)
	local L = GTire.Limits
	return math.Clamp(r, L.rmin, L.rmax), math.Clamp(w, L.wmin, L.wmax)
end

function TOOL:Apply(e)
	local r, w = limits(self:GetClientNumber("radius"), self:GetClientNumber("width"))
	e:SetRadius(r) e:SetWidth(w)
	e:SetTireMass(math.Clamp(self:GetClientNumber("mass"), 0.5, 5000))
	self:ApplyFeel(e)
end

-- The settings a tire that replaces a prop takes from the tool too; its size and mass are the prop's.
function TOOL:ApplyFeel(e)
	e:SetAspect(math.Clamp(self:GetClientNumber("aspect"), 0.1, 1))
	e:SetPressure(math.Clamp(self:GetClientNumber("pressure"), 0, 1))
	e:SetSoftness(math.Clamp(self:GetClientNumber("softness"), 0, 2))
	e:SetMode(math.Clamp(math.floor(self:GetClientNumber("mode")), 0, 2))
	e:SetSpherical(self:GetClientNumber("spherical") ~= 0)
	e:SetSoft(self:GetClientNumber("soft") ~= 0)
	e:SetAutoFit(self:GetClientNumber("autofit") ~= 0)
	e:SetTreadShare(math.Clamp(self:GetClientNumber("treadshare"), GTire.TREAD_MIN, GTire.TREAD_MAX))
	e:SetHideRim(self:GetClientNumber("hiderim") ~= 0)
	e:SetSegments(math.Clamp(math.floor(self:GetClientNumber("segments")), GTire.SEG_MIN, GTire.SEG_MAX))
	e:SetSqueal(self:GetClientNumber("wheelsqueal") ~= 0)
end

-- Prop protection only learns owners from the PlayerSpawned* hooks, which a tool-made entity never fires. Without an
-- owner, Advanced Duplicator 2's area copy ("copy only mine") leaves the tires out of the dupe.
local function own(e, ply)
	if not IsValid(ply) then return end
	e:SetCreator(ply)
	if e.CPPISetOwner then e:CPPISetOwner(ply) end
end

function TOOL:LeftClick(tr)
	if not tr.Hit then return false end
	if CLIENT then return true end
	local ply = self:GetOwner()
	if not ply:CheckLimit("gtire_wheel") then return false end
	local e = ents.Create("gtire_wheel")
	if not IsValid(e) then return false end
	self:Apply(e)
	e:SetPos(tr.HitPos + tr.HitNormal * (e:GetRadius() + 0.5))
	e:SetAngles(Angle(0, ply:EyeAngles().y, 0))
	e:Spawn() e:Activate()
	own(e, ply)
	undo.Create("gtire_wheel") undo.AddEntity(e) undo.SetPlayer(ply) undo.Finish()
	ply:AddCount("gtire_wheel", e)
	ply:AddCleanup("gtire_wheel", e)
	return true
end

-- The makespherical tool's settings on a prop, if it is currently made spherical.
local function sphereMod(prop)
	local d = prop.EntityMods and prop.EntityMods.MakeSphericalCollisions
	return d and d.enabled and d or nil
end

local AXIS_FACE = 4

-- The prop axis (1-3 = x, y, z) the player picked for the axle in the tool, nil to let measure() find it. AXIS_FACE is
-- the one closest to the normal of the face aimed at.
function TOOL:PickedAxis(tr)
	local pick = math.floor(self:GetClientNumber("axis"))
	if pick ~= AXIS_FACE then return pick >= 1 and pick <= 3 and pick or nil end
	local ang = tr.Entity:GetAngles()
	local best, ai = -1
	for i, dir in ipairs({ang:Forward(), ang:Right(), ang:Up()}) do
		local d = math.abs(dir:Dot(tr.HitNormal))
		if d > best then best, ai = d, i end
	end
	return ai
end

-- Size of a wheel-like prop: axle = smallest extent unless `ai` names it, radius = half the larger of the other two.
-- Axle and width come from the model, not the collision bounds: makespherical (and anything else that swaps in a
-- sphere) overwrites those with a cube, which reads as a tire as wide as it is tall on a random axle.
local function measure(prop, ai)
	local mn, mx = prop:GetModelBounds()
	if not mn then mn, mx = prop:OBBMins(), prop:OBBMaxs() end
	local ext = mx - mn
	if not ai then
		ai = 1
		if ext.y < ext[ai] then ai = 2 end
		if ext.z < ext[ai] then ai = 3 end
	end
	local o = {}
	for i = 1, 3 do if i ~= ai then o[#o + 1] = ext[i] end end
	local axis = Vector() axis[ai] = 1
	return math.max(o[1], o[2]) / 2, ext[ai], axis, (mn + mx) / 2, math.abs(o[1] - o[2]) / math.max(o[1], o[2]), ai
end

-- The radius the prop really rolls on, which sets ride height, gearing and what speed chips read: its sphere when
-- makespherical is in effect (its collision bounds are then a cube), else its physics hull across the axle. The
-- Volvo's wheel has a makespherical radius of 13.75 but rolls on a 12.75 hull where that addon is not installed;
-- given the 13.75 there, the car rode high and its ABS chip read too little slip and never braked.
local function rollRadius(prop, ai, sph)
	local mn, mx = prop:GetCollisionBounds()
	if not IsValid(prop:GetPhysicsObject()) or not mn then return sph and sph.radius, sph ~= nil end
	local ext = mx - mn
	local cube = math.abs(ext.x - ext.y) < 0.05 * ext.x and math.abs(ext.x - ext.z) < 0.05 * ext.x
	if cube and sph then return sph.radius or ext.x / 2, true end
	local r = 0
	for i = 1, 3 do if i ~= ai then r = math.max(r, ext[i] / 2) end end
	return r > 0 and r or nil
end

-- Replace `prop` with a tire of the same size, same pose, same constraints. `axisIndex` (1-3) is the prop axis it turns
-- about, nil for the thinnest.
function GTire.Replace(prop, template, ply, axisIndex)
	local r, w, axis, centerL, roundness, ai = measure(prop, axisIndex)
	-- a made-spherical wheel keeps its sphere, at the radius the player picked for it
	local sph = sphereMod(prop)
	local rr, sphOn = rollRadius(prop, ai, sph)
	r = rr or r
	r, w = limits(r, w)
	local e = ents.Create("gtire_wheel")
	if not IsValid(e) then return end
	if template then template(e) end
	if sphOn then e:SetSpherical(true) end
	e:SetRadius(r) e:SetWidth(w)
	e:SetAxleDir(axis)
	e:SetPos(prop:LocalToWorld(centerL))
	e:SetAngles(prop:GetAngles())
	e:SetCollisionGroup(prop:GetCollisionGroup()) -- e.g. "Disable collisions" on the old wheel
	local pp = prop:GetPhysicsObject()
	local frozen, vel, avel, mass
	if IsValid(pp) then frozen, vel, avel, mass = not pp:IsMotionEnabled(), pp:GetVelocity(), pp:GetAngleVelocity(), pp:GetMass() end
	if mass and mass > 0.5 then e:SetTireMass(math.min(mass, 5000)) end
	if IsValid(pp) then duplicator.StoreEntityModifier(e, "gtire_inertia", {I = pp:GetInertia(), mass = pp:GetMass()}) end
	e:Spawn() e:Activate()
	own(e, IsValid(ply) and ply or prop.CPPIGetOwner and prop:CPPIGetOwner())
	if IsValid(ply) then ply:AddCount("gtire_wheel", e) ply:AddCleanup("gtire_wheel", e) end
	local np = e:GetPhysicsObject()
	if IsValid(np) then
		if vel then np:SetVelocity(vel) np:SetAngleVelocity(avel) end
		np:EnableMotion(false)
		-- Held rigid through the swap's settle: a mount that leaves the wheel free to tip (a steering
		-- knuckle pivot, a loose axle) lets it flop onto its rounded shoulder before the suspension
		-- finds its rest, and the barrel profile keeps the flop. The props it replaces self-righted on
		-- their flat contact. Release once things have settled; a frozen wheel stays frozen.
		timer.Simple(1.5, function()
			if IsValid(np) then
				np:EnableMotion(not frozen)
				if not frozen then np:Wake() end
			end
		end)
	end

	-- weld latches let go first: their weld would otherwise move over as a plain weld the latch no longer controls
	local latches = GTire.ReleaseLatches(prop)
	-- move constraints over, keeping the attachment points where they were in world space
	GTire.RestoreConstraints(GTire.TakeConstraints(prop), prop:EntIndex(), e, centerL)
	GTire.RetargetLatches(latches, prop, e)
	-- ACE/ACF gearboxes drive wheels through a WheelLink list that points at the entity, and their Link() only
	-- accepts a few classes, so take over the old wheel's existing links in place
	if IsValid(np) then
		for _, g in ipairs(ents.GetAll()) do
			if istable(g.WheelLink) then
				for _, L in pairs(g.WheelLink) do
					if istable(L) and L.Ent == prop then L.Ent = e end
				end
			end
		end
		GTire.RefreshWheelLinks(e) -- axis and inertia (the whole tire's, tread included)
	end
	-- nested in the prop's hollow hub: axle, brake plates, seats. The solid hull must ignore them like it did.
	-- After the prop is gone: it still shows in the tire's constraint family this tick and overlaps the hull.
	GTire.RetargetWire(prop, e)
	prop:Remove()
	GTire.SeatCollider(e)
	if GTire.CheckCFWSoon then GTire.CheckCFWSoon("swapping a wheel for tire #" .. e:EntIndex()) end
	if IsValid(ply) then
		undo.Create("gtire_wheel") undo.AddEntity(e) undo.SetPlayer(ply) undo.Finish()
	end
	return e, roundness
end

-- Swaps `old` for `new` inside a table and the tables in it (E2 arrays and tables), a few levels down.
local function swapIn(t, old, new, depth, seen)
	if depth > 3 or seen[t] then return end
	seen[t] = true
	for k, v in pairs(t) do
		if v == old then t[k] = new
		elseif istable(v) then swapIn(v, old, new, depth + 1, seen) end
	end
end

-- Wire setups that point at the old wheel follow it to the tire: Adv Entity Markers (an ABS chip gets its wheels
-- from one, and removing the prop unlinked it, so the car lost its brakes), any entity or array output, and the
-- entities E2 chips stored in their variables (the ABS chip reads its wheels once, on spawn, and kept braking
-- nothing).
function GTire.RetargetWire(old, new)
	for _, w in ipairs(ents.GetAll()) do
		if istable(w.GlobalScope) then swapIn(w.GlobalScope, old, new, 0, {}) end
		if istable(w.Marks) and w.UpdateOutputs then
			for i, m in ipairs(w.Marks) do
				if m == old then
					w.Marks[i] = new
					local tag = "AdvEMarker.Unlink" .. w:EntIndex()
					old:RemoveCallOnRemove(tag)
					new:CallOnRemove(tag, function(ent) if IsValid(w) and w.UnlinkEnt then w:UnlinkEnt(ent) end end)
					w:UpdateOutputs()
				end
			end
		elseif istable(w.Outputs) and WireLib then
			for name, o in pairs(w.Outputs) do
				if o.Value == old then
					WireLib.TriggerOutput(w, name, new)
				elseif o.Type == "ARRAY" and istable(o.Value) and table.HasValue(o.Value, old) then
					local arr = table.Copy(o.Value)
					for i, v in pairs(arr) do if v == old then arr[i] = new end end
					WireLib.TriggerOutput(w, name, arr)
				end
			end
		end
	end
end

-- Copies of `src` in a row: along its axle (side by side, e.g. duals), along its rolling direction, or upward.
-- Improved Stacker only stacks prop_physics, so tires get their own.
function GTire.Stack(src, count, dir, gap, weld, ply)
	local ax = src:GetAxleWorld()
	local u, v = GTire.Basis(ax)
	if v.z < 0 then v = -v end
	local r, w = src:GetRadius(), src:GetWidth()
	local step = ({[0] = ax * (w + gap), u * (2 * r + gap), v * (2 * r + gap)})[dir] or ax * (w + gap)
	local sp = src:GetPhysicsObject()
	local frozen = IsValid(sp) and not sp:IsMotionEnabled()
	local made, last = {}, src
	for i = 1, count do
		if IsValid(ply) and not ply:CheckLimit("gtire_wheel") then break end
		local e = ents.Create("gtire_wheel")
		if not IsValid(e) then break end
		e:RestoreNetworkVars(src:GetNetworkVars())
		e:SetPos(src:GetPos() + step * i)
		e:SetAngles(src:GetAngles())
		e:SetColor(src:GetColor())
		e:SetCollisionGroup(src:GetCollisionGroup())
		e:Spawn() e:Activate()
		local p = e:GetPhysicsObject()
		if IsValid(p) then p:EnableMotion(not frozen) end
		if weld then constraint.Weld(last, e, 0, 0, 0, true) end
		made[#made + 1], last = e, e
		own(e, ply)
		if IsValid(ply) then ply:AddCount("gtire_wheel", e) ply:AddCleanup("gtire_wheel", e) end
	end
	if IsValid(ply) and #made > 0 then
		undo.Create("gtire_wheel") for _, e in ipairs(made) do undo.AddEntity(e) end undo.SetPlayer(ply) undo.Finish()
	end
	return made
end

function TOOL:RightClick(tr)
	local prop = tr.Entity
	if IsValid(prop) and prop:GetClass() == "gtire_wheel" then
		if CLIENT then return true end
		local made = GTire.Stack(prop, math.Clamp(math.floor(self:GetClientNumber("stack_count")), 1, 16),
			math.Clamp(math.floor(self:GetClientNumber("stack_dir")), 0, 2), math.Clamp(self:GetClientNumber("stack_gap"), -50, 200),
			self:GetClientNumber("stack_weld") ~= 0, self:GetOwner())
		return #made > 0
	end
	if not IsValid(prop) or prop:IsPlayer() then return false end
	if not IsValid(prop:GetPhysicsObject()) then return false end
	if CLIENT then return true end
	local ply = self:GetOwner()
	if not ply:CheckLimit("gtire_wheel") then return false end
	local e, roundness = GTire.Replace(prop, function(e) self:ApplyFeel(e) end, ply, self:PickedAxis(tr))
	if not IsValid(e) then return false end
	if roundness > 0.25 then ply:ChatPrint("[GTire] that prop is not round (" .. math.floor(roundness * 100) .. "% off); used its larger dimension.") end
	return true
end

-- Reload on a tire: copy its settings into the tool. Reload on a prop: print the size we would use.
function TOOL:Reload(tr)
	local e = tr.Entity
	if not IsValid(e) then return false end
	if CLIENT then return true end
	local ply = self:GetOwner()
	if e:GetClass() == "gtire_wheel" then
		for k, v in pairs({radius = e:GetRadius(), width = e:GetWidth(), aspect = e:GetAspect(), mass = e:GetTireMass(),
			pressure = e:GetPressure(), softness = e:GetSoftness(), mode = e:GetMode(), spherical = e:GetSpherical() and 1 or 0, soft = e:GetSoft() and 1 or 0,
			autofit = e:GetAutoFit() and 1 or 0, treadshare = e:GetTreadShare(),
			hiderim = e:GetHideRim() and 1 or 0, segments = e:GetSegments(), wheelsqueal = e:GetSqueal() and 1 or 0}) do
			ply:ConCommand("gtire_" .. k .. " " .. v)
		end
	else
		local r, w, _, _, _, ai = measure(e, self:PickedAxis(tr))
		local sph = sphereMod(e)
		local po = e:GetPhysicsObject()
		ply:ChatPrint(string.format("[GTire] prop measures radius %.1f, width %.1f, axle %s, mass %s%s (right click to replace)", r, w, ("XYZ"):sub(ai, ai),
			IsValid(po) and string.format("%.1f", po:GetMass()) or "no physics",
			sph and string.format("; made spherical, radius %.1f, the tire will keep that sphere", sph.radius or r) or ""))
	end
	return true
end

if SERVER then return end

local PREVIEW = Color(90, 200, 255)

-- Outline of the tire a right click would make of the prop aimed at, with its axle.
function TOOL:DrawHUD()
	local tr = LocalPlayer():GetEyeTrace()
	local prop = tr.Entity
	if not IsValid(prop) or prop:GetClass() ~= "prop_physics" then return end
	local r, w, axis, center, _, ai = measure(prop, self:PickedAxis(tr))
	r, w = limits(r, w)
	local u, v = GTire.Basis(axis)
	cam.Start3D()
	for _, side in ipairs({-0.5 * w, 0.5 * w}) do
		local last
		for j = 0, 32 do
			local th = j / 32 * 2 * math.pi
			local p = prop:LocalToWorld(center + axis * side + u * (r * math.cos(th)) + v * (r * math.sin(th)))
			if last then render.DrawLine(last, p, PREVIEW) end
			last = p
		end
	end
	local reach = axis * (w * 0.5 + r * 0.5)
	render.DrawLine(prop:LocalToWorld(center - reach), prop:LocalToWorld(center + reach), color_white)
	cam.End3D()
	local at = prop:LocalToWorld(center + reach):ToScreen()
	draw.SimpleTextOutlined("axle " .. ("XYZ"):sub(ai, ai), "DermaDefaultBold", at.x, at.y, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_BOTTOM, 1, color_black)
end

concommand.Add("gtire_reset_advanced", function()
	RunConsoleCommand("gtire_treadshare", tostring(GTire.TREAD_SHARE))
end)

function TOOL.BuildCPanel(cp)
	cp:Help("Left: spawn. Right: replace the wheel prop you aim at with a tire of the same size (constraints are moved over), or on a tire, stack copies of it. Reload: copy settings / measure a prop.")


	local presets = {
		["Tiny (r 8)"]       = {gtire_radius = 8,    gtire_width = 5,    gtire_aspect = 0.5,  gtire_mass = 8},
		["Normal 205/55R16"] = {gtire_radius = 16.6, gtire_width = 10.8, gtire_aspect = 0.55, gtire_mass = 40},
		["Huge (r 60)"]      = {gtire_radius = 60,   gtire_width = 36,   gtire_aspect = 0.6,  gtire_mass = 600},
		["Monster (r 120)"]  = {gtire_radius = 120,  gtire_width = 70,   gtire_aspect = 0.6,  gtire_mass = 3000},
	}
	cp:AddControl("ComboBox", {MenuButton = 0, Label = "Presets", Options = presets})

	local L = GTire.Limits
	cp:NumSlider("Radius", "gtire_radius", L.rmin, L.rmax, 1)
	cp:NumSlider("Width", "gtire_width", L.wmin, L.wmax, 1)
	cp:NumSlider("Sidewall height", "gtire_aspect", 0.1, 1, 2)
	cp:ControlHelp("Rubber height as a share of the radius: lower is a bigger rim.")
	cp:NumSlider("Mass (kg)", "gtire_mass", 0.5, 5000, 0)
	cp:NumSlider("Pressure", "gtire_pressure", 0, 1, 2)
	cp:NumSlider("Softness", "gtire_softness", 0, 2, 2)
	local combo = cp:ComboBox("Mode", "gtire_mode")
	combo:AddChoice("Realistic (flexing tire)", 0) combo:AddChoice("Simplified (HL2 tire model)", 1)
	cp:CheckBox("Squeal sounds", "gtire_wheelsqueal")
	cp:CheckBox("Hide rim", "gtire_hiderim")
	cp:ControlHelp("Draws only the rubber, so a custom rim (e.g. Prop2Mesh) can be fitted. Physics are unchanged.")
	local segs = cp:NumSlider("Mesh segments", "gtire_segments", GTire.SEG_MIN, GTire.MaxSegments(), 0)
	local think = segs.Think
	function segs:Think()
		if think then think(self) end
		if self:GetMax() ~= GTire.MaxSegments() then self:SetMax(GTire.MaxSegments()) end
	end
	cp:ControlHelp("How many segments the rubber mesh is drawn with - more looks rounder, draws slower.")
	local axle = cp:ComboBox("Replace: axle", "gtire_axis")
	axle:SetSortItems(false)
	axle:AddChoice("Automatic (thinnest side)", 0)
	axle:AddChoice("Prop X", 1) axle:AddChoice("Prop Y", 2) axle:AddChoice("Prop Z", 3)
	axle:AddChoice("The face I aim at", AXIS_FACE)
	cp:ControlHelp("Which way the wheel spins after replacement. The outline on the prop previews it.")
	cp:CheckBox("Spherical collider (makespherical)", "gtire_spherical")
	cp:ControlHelp("On: sphere of the tire radius. Rolls cleanest at very high speed, but it is as wide as it is tall. Off: barrel hull with the real tire width (use this for cars).")
	cp:CheckBox("Physically soft (sprung tread)", "gtire_soft")
	cp:ControlHelp("The tread is a separate body on a spring around a rim-sized hub, so curbs and bumps are absorbed. Pressure and Softness set how much; when fully compressed the rim bottoms out. Off, the tire is rigid and Pressure and Softness do nothing. Made for wheels under load: a loose soft tire in the air hangs its rubber below the rim and collides there, not where it is drawn.")
	cp:CheckBox("Auto-fit spring to the vehicle", "gtire_autofit")
	cp:ControlHelp("Soft tires: the spring is sized for the weight each tire really carries on the vehicle it is on (kept up to date as parts are added or removed), so any car sits on its tires the same way. Off: sized for 10x the tire mass.")

	-- Advanced: collapsed by default, for tuning the soft tire's bodies
	local adv = vgui.Create("DForm", cp)
	adv:SetName("Advanced")
	adv:SetExpanded(false)
	cp:AddItem(adv)
	adv:NumSlider("Tread share", "gtire_treadshare", GTire.TREAD_MIN, GTire.TREAD_MAX, 2)
	adv:ControlHelp(string.format("Soft tires: the tire's mass splits between the tread (the part on the ground) and the hub your constraints hold - the tread gets this share of both mass and inertia, the hub keeps the rest. The total always stays the mass you set, and weight tools only see the hub. Lower grips less and lets the tread twist on the hub. Default %.2f.", GTire.TREAD_SHARE))
	if cp.Button then cp:Button("Reset advanced to defaults", "gtire_reset_advanced") end

	cp:Help("Stacking: right click a GTire to place copies of it in a row.")
	cp:NumSlider("Copies", "gtire_stack_count", 1, 16, 0)
	local sd = cp:ComboBox("Direction", "gtire_stack_dir")
	sd:AddChoice("Along the axle (side by side)", 0) sd:AddChoice("Rolling direction", 1) sd:AddChoice("Up", 2)
	cp:NumSlider("Gap", "gtire_stack_gap", -50, 200, 1)
	cp:CheckBox("Weld each copy to the previous one", "gtire_stack_weld")
	cp:ControlHelp("Server and display settings: Q menu > Options > GTire.")
end
