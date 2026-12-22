-- gtire_debug [seconds]: logs what each soft tire's spring does every physics step, for bug reports.
-- Aim at a tire to log only that one (otherwise every soft tire is logged), reproduce the problem, and the log is
-- written to garrysmod/data/gtire_debug/ when the time runs out or on gtire_debug_stop.
local MAX_ROWS = 60000

local COLS = {"t", "tire", "calls", "grounded", "groundHit", "held", "hubFrozen", "radius", "defl", "loadKg", "tau",
	"x0z", "dz", "vrelz", "Jz", "hubZ", "ringZ", "hubVz", "ringVz",
	"hubX", "hubY", "hubTilt", "ringOffXY", "ringOffAx", "chX", "chY", "chZ", "chP", "chYaw", "chR",
	"hubSpin", "ringSpin", "jdrag", "fwdSpeed"}

local function tell(ply, msg)
	msg = "[GTire] " .. msg
	if IsValid(ply) then ply:PrintMessage(HUD_PRINTCONSOLE, msg) ply:ChatPrint(msg) else print(msg) end
end

local function aimedTire(ply)
	if not IsValid(ply) then return end
	local e = ply:GetEyeTrace().Entity
	if IsValid(e) and e:GetClass() == "gtire_tread" then e = e.Hub end
	if IsValid(e) and e:GetClass() == "gtire_wheel" then return e end
end

function GTire.DebugFinish()
	local d = GTire.Debug
	if not d then return end
	GTire.Debug = nil
	timer.Remove("GTire_Debug")
	file.CreateDir("gtire_debug")
	local name = "gtire_debug/" .. os.date("%Y%m%d_%H%M%S") .. ".txt"
	local head = {
		"# GTire " .. GTire.Version .. ", soft spring rev " .. (GTire.SoftRev or "?"),
		"# map " .. game.GetMap() .. ", tickrate " .. math.Round(1 / engine.TickInterval()) .. ", gravity " .. tostring(physenv.GetGravity()),
	}
	for idx, s in pairs(d.tires) do head[#head + 1] = "# tire " .. idx .. ": " .. s end
	head[#head + 1] = table.concat(COLS, "\t")
	file.Write(name, table.concat(head, "\n") .. "\n" .. table.concat(d.rows, "\n") .. "\n")
	tell(d.ply, string.format("debug log: %d rows -> garrysmod/data/%s", #d.rows, name))
end

-- Called by GTire.SoftStep at the end of every step it works out.
function GTire.DebugRow(hub, v)
	local d = GTire.Debug
	if not d or (d.only and d.only ~= hub) then return end
	local idx = hub:EntIndex()
	if not d.tires[idx] then
		local sp = hub._sp
		d.tires[idx] = string.format("radius %.1f width %.1f mass %.1f pressure %.2f softness %.2f travel %.2f k %.0f c %.0f",
			sp.r, sp.w, hub:GetTireMass(), hub:GetPressure(), hub:GetSoftness(), sp.travel, sp.k, sp.c)
	end
	if #d.rows >= MAX_ROWS then return GTire.DebugFinish() end
	-- horizontal pose and the contraption's heaviest part: lean, creep, flop and whole-car rocking are invisible
	-- in the vertical columns (a parked car's log read dead calm while it visibly wobbled)
	local hp = hub:GetPhysicsObject():GetPos()
	local tilt = math.deg(math.asin(math.abs(hub:GetAxleWorld().z)))
	local offXY, offAx = 0, 0
	if IsValid(hub._ring) then
		local rd = hub._ring:GetPhysicsObject():GetPos() - hp
		offXY = Vector(rd.x, rd.y, 0):Length()
		offAx = rd:Dot(hub:GetAxleWorld())
	end
	local chX, chY, chZ, chP, chYaw, chR = 0, 0, 0, 0, 0, 0
	local heavy, hm = nil, 0
	for _, e in ipairs(GTire.OwnParts(hub)) do
		local p = IsValid(e) and e:GetPhysicsObject()
		if IsValid(p) and e:GetClass() ~= "gtire_tread" and e:GetClass() ~= "gtire_wheel" and p:GetMass() > hm then heavy, hm = e, p:GetMass() end
	end
	if IsValid(heavy) then
		local cp, ca = heavy:GetPos(), heavy:GetAngles()
		chX, chY, chZ, chP, chYaw, chR = cp.x, cp.y, cp.z, ca.p, ca.y, ca.r
	end
	-- spin about the axle (deg/s): a flung tire spinning faster than its travel accelerates on friction
	-- while the two converge, which reads exactly like the shimmy it excites
	local ph = hub:GetPhysicsObject()
	local axw = hub:GetAxleWorld()
	-- pose-derived: the reported angular velocity holds contact-solver spin that never becomes motion
	local hs = hub._dbgSpinH or 0
	local rs, jd = hub._dbgSpinR or 0, 0
	if hub._Jdrag then jd = hub._Jdrag:Length() end
	local fw = axw:Cross(Vector(0, 0, 1)):GetNormalized()
	local fwd = hub._dbgVh and hub._dbgVh:Dot(fw) or 0
	d.rows[#d.rows + 1] = string.format("%.3f\t%d\t%s\t%s\t%s\t%s\t%s\t%.1f\t%.3f\t%.1f\t%.3f\t%.3f\t%.3f\t%.1f\t%.0f\t%.2f\t%.2f\t%.1f\t%.1f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.1f\t%.1f\t%.0f\t%.1f",
		CurTime() - d.t0, idx, hub._lastCalls or "?", v.grounded and 1 or 0, v.groundHit, (hub._held or IsValid(hub._ring) and hub._ring._held) and 1 or 0,
		v.hubFixed and 1 or 0, hub._sp.r, v.defl, v.loadKg, v.tau, v.x0z, v.dz, v.vrelz, v.Jz, v.hubZ, v.ringZ, v.hubVz, v.ringVz,
		hp.x, hp.y, tilt, offXY, offAx, chX, chY, chZ, chP, chYaw, chR, hs, rs, jd, fwd)
end

concommand.Add("gtire_debug", function(ply, _, args)
	if IsValid(ply) and not ply:IsAdmin() and not game.SinglePlayer() then return tell(ply, "admins only") end
	if GTire.Debug then GTire.DebugFinish() end
	local secs = math.Clamp(tonumber(args[1]) or 10, 1, 120)
	local only = aimedTire(ply)
	GTire.Debug = {ply = ply, t0 = CurTime(), rows = {}, tires = {}, only = only}
	timer.Create("GTire_Debug", secs, 1, GTire.DebugFinish)
	tell(ply, string.format("logging %s for %d s (soft spring rev %s), gtire_debug_stop to end early",
		only and "tire #" .. only:EntIndex() or "every soft tire", secs, GTire.SoftRev or "?"))
end, nil, "gtire_debug [seconds]: log soft tire spring data to data/gtire_debug/ (aim at a tire to log just that one)")

concommand.Add("gtire_debug_stop", function(ply)
	if IsValid(ply) and not ply:IsAdmin() and not game.SinglePlayer() then return end
	GTire.DebugFinish()
end)

-- Contraption Framework (ACE/ACF) link graph check. One link to a removed entity, or to one without a link table,
-- makes CFW's flood fill error on every later removal in that contraption ("pairs got nil"), and the error stops the
-- other EntityRemoved hooks (Adv Entity Markers then keep the removed entity). Run after each swap and tire removal,
-- so the first broken link is reported with what was just done.
local function describe(e)
	if not IsValid(e) then return "removed entity" end
	local mdl = e:GetModel()
	return string.format("%s #%d%s", e:GetClass(), e:EntIndex(), mdl and (" (" .. mdl .. ")") or "")
end

function GTire.CheckCFW(after, ply)
	if not CFW then return 0 end
	local bad = {}
	for _, e in ipairs(ents.GetAll()) do
		local links = e._links
		if istable(links) then
			for idx, link in pairs(links) do
				local o = Entity(idx)
				if not IsValid(o) then
					bad[#bad + 1] = describe(e) .. " links to #" .. idx .. ", which is removed"
				elseif not istable(o._links) then
					bad[#bad + 1] = describe(e) .. " links to " .. describe(o) .. ", which has no link table"
				elseif o._links[e:EntIndex()] ~= link then
					bad[#bad + 1] = describe(e) .. " links to " .. describe(o) .. ", which does not link back"
				end
			end
		end
	end
	if #bad == 0 then
		if ply ~= false then tell(ply, "CFW links OK" .. (after and (" after " .. after) or "")) end
		return 0
	end
	local head = string.format("CFW link graph broken%s (%d):", after and (" after " .. after) or "", #bad)
	for _, p in player.Iterator() do
		if not IsValid(ply) or p == ply then
			tell(p, head)
			for i = 1, math.min(#bad, 8) do tell(p, "  " .. bad[i]) end
		end
	end
	print("[GTire] " .. head .. "\n  " .. table.concat(bad, "\n  "))
	return #bad
end

-- after a swap or a tire removal: once CFW has made its links (a tick after the constraints)
function GTire.CheckCFWSoon(after)
	if not CFW then return end
	timer.Simple(0.5, function() GTire.CheckCFW(after, false) end)
end

concommand.Add("gtire_cfwcheck", function(ply) GTire.CheckCFW(nil, ply) end, nil,
	"gtire_cfwcheck: look for broken Contraption Framework links (the cause of 'floodFill pairs got nil' errors)")

-- gtire_inertia: mass and inertia of the aimed prop or tire, to compare a GTire with the prop it replaced.
-- Inertia is the physics object's local principal inertia, as GetInertia reports it.
local function physLine(name, p)
	local I = p:GetInertia()
	return string.format("%s: mass %.2f, inertia (%.1f, %.1f, %.1f)", name, p:GetMass(), I.x, I.y, I.z)
end

concommand.Add("gtire_inertia", function(ply)
	if not IsValid(ply) then return end
	local e = ply:GetEyeTrace().Entity
	if IsValid(e) and e:GetClass() == "gtire_tread" then e = e.Hub end
	if not IsValid(e) or not IsValid(e:GetPhysicsObject()) then return tell(ply, "aim at a prop or a tire") end
	local p = e:GetPhysicsObject()
	if e:GetClass() ~= "gtire_wheel" then return tell(ply, physLine(e:GetModel() or e:GetClass(), p)) end

	tell(ply, physLine("tire #" .. e:EntIndex() .. " hub", p))
	local ax = e:GetAxleLocal()
	local spin = (p:GetInertia() * ax):Length()
	local mass = p:GetMass()
	local ring = e._ring
	if IsValid(ring) and IsValid(ring:GetPhysicsObject()) then
		local rp = ring:GetPhysicsObject()
		tell(ply, physLine("tread", rp))
		-- rotation is locked hub to tread, so they spin together; the tread is extra mass on top of the hub's
		spin = spin + (rp:GetInertia() * ax):Length()
		mass = mass + rp:GetMass()
	end
	tell(ply, string.format("total: mass %.2f, spin inertia about the axle %.1f", mass, spin))
	local ki = e.EntityMods and e.EntityMods.gtire_inertia
	if ki and ki.I then
		tell(ply, string.format("replaced prop: mass %.2f, inertia (%.1f, %.1f, %.1f), spin about the axle %.1f",
			ki.mass, ki.I.x, ki.I.y, ki.I.z, (ki.I * ax):Length()))
	else
		tell(ply, "no replaced prop recorded (spawned as a tire, not swapped)")
	end
end, nil, "gtire_inertia: print mass and inertia of the aimed prop or tire")

-- gtire_debugdraw [0/1]: world-space force overlay on every tire. The server only gathers the numbers and
-- sends them as world directions + magnitudes to the players who asked; gtire/cl_debug.lua draws them
-- anchored to the entity each frame, so the overlay tracks a moving tire instead of trailing ghosts, and
-- the lines are depth-tested so the ground hides whatever is under it.
util.AddNetworkString("gtire_dbg")
GTire.DbgDraw = GTire.DbgDraw or {} -- [player] = true for everyone who wants the stream

-- Down in the wheel's own plane, where the contact patch is; nil when the axle is vertical.
local function axleDown(ax)
	local g = physenv.GetGravity():GetNormalized()
	local dn = g - ax * g:Dot(ax)
	local nl = dn:Length()
	if nl < 0.3 then return end
	return dn / nl
end

local function sendDbg(recips)
	local tires = ents.FindByClass("gtire_wheel")
	net.Start("gtire_dbg")
	net.WriteUInt(#tires, 8)
	for _, hub in ipairs(tires) do
		local ring = hub._ring
		local sp = hub._sp
		local ax = hub:GetAxleWorld()
		local pos = hub:GetPos()
		local r = sp and sp.r or hub:GetRadius()
		local down = axleDown(ax)
		-- contact point relative to the hub: the ground trace hit for a soft tire, radius below the
		-- centre for a hard one when its Think trace sees ground
		local coff
		if hub._dbgHit then
			coff = hub._dbgHit - pos
		elseif down and (IsValid(ring) and hub._grounded or not IsValid(ring) and hub._gnd) then
			coff = (IsValid(ring) and (ring:GetPos() - pos) or vector_origin) + down * r
		end
		-- rolling drag direction at the patch: for +w about the axle travel is -(axle x down), so the
		-- drag is axle x down; sign follows the world spin on the contact body
		local drag
		local p = IsValid(ring) and ring:GetPhysicsObject() or hub:GetPhysicsObject()
		local w = IsValid(p) and p:LocalToWorldVector(p:GetAngleVelocity()):Dot(ax) or 0
		hub._dbgW = math.rad(w)
		if down and IsValid(p) and math.abs(w) > 0.5 and (hub._grounded or hub._gnd) then
			drag = ax:Cross(down) * (w > 0 and 1 or -1)
		end
		net.WriteEntity(hub)
		net.WriteEntity(ring or NULL)
		net.WriteVector(ax)
		net.WriteBool(hub._grounded or hub._gnd ~= nil)
		net.WriteVector(hub._dbgJ or vector_origin)
		net.WriteVector(hub._dbgJff or vector_origin)
		net.WriteBool(coff ~= nil)
		if coff then net.WriteVector(coff) end
		net.WriteBool(drag ~= nil)
		if drag then net.WriteVector(drag) end
		net.WriteFloat(hub._defl or 0)
		net.WriteFloat(hub._dbgLoadKg or 0)
		net.WriteFloat(hub._dbgW or 0)
		net.WriteFloat(r)
	end
	net.Send(recips)
end

local function dbgTimer()
	timer.Create("GTire_DbgDraw", 0.05, 0, function()
		local recips = {}
		for ply in pairs(GTire.DbgDraw) do
			if IsValid(ply) then recips[#recips + 1] = ply else GTire.DbgDraw[ply] = nil end
		end
		if #recips == 0 then return timer.Remove("GTire_DbgDraw") end
		sendDbg(recips)
	end)
end

concommand.Add("gtire_debugdraw", function(ply, _, args)
	if IsValid(ply) and not ply:IsAdmin() and not game.SinglePlayer() then return tell(ply, "admins only") end
	local on = tonumber(args[1]) or 1
	if on == 0 then
		GTire.DbgDraw[ply] = nil
		tell(ply, "debug draw off")
		return
	end
	GTire.DbgDraw[ply] = true
	-- always (re)create: a timer of the same name left by the old debugoverlay version would
	-- keep drawing ghosts and the Exists check would never replace it
	dbgTimer()
	tell(ply, "debug draw on: white axle, green spring, cyan learned load, red rolling drag, yellow ground hit")
end, nil, "gtire_debugdraw 0/1: draw the forces acting on each tire")
