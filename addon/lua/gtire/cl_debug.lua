-- Client half of gtire_debugdraw: keeps the newest packet per tire and draws it every frame anchored to
-- the entity's own position, so the overlay tracks a moving tire instead of leaving ghosts. Everything is
-- depth-tested (writeZ false: the ground still hides lines under it) and entries stale past 0.3 s drop.
GTire.DbgDraw = GTire.DbgDraw or {} -- [hub entindex] = last packet

local COL = {
	axle = Color(255, 255, 255), J = Color(90, 255, 90), Jff = Color(90, 200, 255),
	roll = Color(255, 90, 90), hit = Color(255, 220, 90), text = Color(255, 255, 255),
}

net.Receive("gtire_dbg", function()
	local now = CurTime()
	for _ = 1, net.ReadUInt(8) do
		local hub = net.ReadEntity()
		local ring = net.ReadEntity()
		local e = {
			t = now, hub = hub, ring = ring,
			ax = net.ReadVector(),
			grounded = net.ReadBool(),
			J = net.ReadVector(),
			Jff = net.ReadVector(),
			hit = net.ReadBool() and net.ReadVector() or nil,
			drag = net.ReadBool() and net.ReadVector() or nil,
			defl = net.ReadFloat(),
			loadKg = net.ReadFloat(),
			w = net.ReadFloat(),
			r = net.ReadFloat(),
		}
		if IsValid(hub) then GTire.DbgDraw[hub:EntIndex()] = e end
	end
end)

local function arrow(from, vec, col)
	render.DrawLine(from, from + vec, col, false)
	local head = vec * 0.1
	render.DrawLine(from + vec, from + vec - head + Vector(0, 0, head:Length() * 0.5), col, false)
end

-- A small cross, three axis lines through the point.
local function cross(pos, s, col)
	render.DrawLine(pos - Vector(s, 0, 0), pos + Vector(s, 0, 0), col, false)
	render.DrawLine(pos - Vector(0, s, 0), pos + Vector(0, s, 0), col, false)
	render.DrawLine(pos - Vector(0, 0, s), pos + Vector(0, 0, s), col, false)
end

local function drawTire(e)
	local hub = e.hub
	local pos = hub:GetPos()
	local r = e.r > 0 and e.r or 16.6
	-- white: the axle through the hub
	render.DrawLine(pos - e.ax * r, pos + e.ax * r, COL.axle, false)
	-- the contact point: the server's ground hit, else radius under the contact body
	local cp = e.hit and (pos + e.hit) or nil
	if not cp and e.grounded then
		local base = IsValid(e.ring) and e.ring:GetPos() or pos
		cp = Vector(base.x, base.y, base.z - r)
	end
	-- green: spring impulse on the hub, pointing up off it (the spring pushes hub and tread apart)
	local l = e.J:Length()
	if l > 1e-3 then arrow(pos, -e.J:GetNormalized() * math.min(l * 0.03, r * 2), COL.J) end
	-- cyan: learned load as the ground reaction, from the contact point up toward the hub
	l = e.Jff:Length()
	if cp and l > 1e-3 then
		local up = (pos - cp):GetNormalized()
		render.DrawLine(cp, cp + up * math.min(l * 0.03, r), COL.Jff, false)
	end
	-- red: rolling drag at the contact point, horizontal, opposite the travel direction
	if cp and e.drag then arrow(cp, e.drag * r * 0.75, COL.roll) end
	-- yellow: where the ground trace hit
	if e.hit then cross(cp, 3, COL.hit) end
	-- one text line per tire, billboarded above it
	local txt = e.grounded
		and string.format("defl %.1f  load %.0f kg  g +  w %.1f", e.defl, e.loadKg, e.w)
		or string.format("air  w %.1f", e.w)
	local ang = Angle(0, LocalPlayer():EyeAngles().y - 90, 90)
	cam.Start3D2D(pos + Vector(0, 0, r + 14), ang, math.max(r / 60, 0.15))
	draw.SimpleText(txt, "Default", 0, 0, COL.text, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
	cam.End3D2D()
end

hook.Add("PostDrawTranslucentRenderables", "GTire_DbgDraw", function()
	local now = CurTime()
	for idx, e in pairs(GTire.DbgDraw) do
		if not IsValid(e.hub) or now - e.t > 0.3 then
			GTire.DbgDraw[idx] = nil
		else
			drawTire(e)
		end
	end
end)
