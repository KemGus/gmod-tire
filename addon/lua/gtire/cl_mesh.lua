-- Procedural tire geometry. Two material zones so textures can be authored later:
--   "rubber"  -> materials/gtire/rubber.vmt   (tread + sidewalls)
--   "rim"     -> materials/gtire/rim.vmt      (wheel disc / barrel)
-- Wheel axle is local +Y; the profile is revolved around it. UV: u = along the profile (0..1),
-- v = around the circumference (0..1), so a tread or sidewall texture maps without distortion.
local M = {}
GTire.Mesh = M

local cos, sin, pi = math.cos, math.sin, math.pi
local FLIP = false -- flip triangle winding if a build shows inside-out

M.Mat = {
	rubber = Material("gtire/rubber"),
	rim    = Material("gtire/rim"),
}

-- Profile points are {y, rho, deformWeight}. deformWeight is 0 at the bead and 1 at the tread.
function M.Profiles(r, w, aspect)
	local h = GTire.SidewallHeight(r, aspect)
	local rr = r - h
	local rubber = {
		{-0.43 * w, 0.995 * rr},
		{-0.50 * w, rr + 0.40 * h},
		{-0.47 * w, rr + 0.80 * h},
		{-0.33 * w, r - 0.03 * h},
		{-0.12 * w, r},
		{ 0.12 * w, r},
		{ 0.33 * w, r - 0.03 * h},
		{ 0.47 * w, rr + 0.80 * h},
		{ 0.50 * w, rr + 0.40 * h},
		{ 0.43 * w, 0.995 * rr},
	}
	local rim = {
		{-0.28 * w, 0},
		{-0.30 * w, 0.15 * rr},
		{-0.38 * w, 0.75 * rr},
		{-0.42 * w, 0.97 * rr},
		{-0.44 * w, rr},
		{ 0.44 * w, rr},
		{ 0.42 * w, 0.97 * rr},
		{ 0.38 * w, 0.75 * rr},
		{ 0.30 * w, 0.15 * rr},
		{ 0.28 * w, 0},
	}
	return {rubber = rubber, rim = rim}, rr, h
end

-- Normals of a polyline in the (y, rho) plane, outward when the polyline runs -y -> +y.
local function profileNormals(p)
	local n = {}
	for i = 1, #p do
		local a, b = p[math.max(i - 1, 1)], p[math.min(i + 1, #p)]
		local dy, dr = b[1] - a[1], b[2] - a[2]
		local l = math.sqrt(dy * dy + dr * dr)
		if l < 1e-6 then l = 1 end
		n[i] = {-dr / l, dy / l} -- {ny, nrho}
	end
	return n
end

-- Build vertex data for one zone. s[j] radial scale (0..1) and b[j] sidewall bulge per segment, both optional.
-- Returns a flat array of {pos, normal, u, v} per vertex and an index list.
function M.Build(zone, prof, rr, h, N, s, b)
	local p = prof[zone]
	local nrm = profileNormals(p)
	local verts, idx = {}, {}
	local np = #p
	local len, acc = {0}, 0
	for i = 2, np do
		local dy, dr = p[i][1] - p[i - 1][1], p[i][2] - p[i - 1][2]
		acc = acc + math.sqrt(dy * dy + dr * dr)
		len[i] = acc
	end
	local isRubber = zone == "rubber"
	for j = 0, N do
		local jj = j % N
		local th = jj / N * 2 * pi
		local c, sn = cos(th), sin(th)
		local sj = s and s[jj + 1] or 1
		local bj = b and b[jj + 1] or 0
		for i = 1, np do
			local y, rho = p[i][1], p[i][2]
			local ny, nr = nrm[i][1], nrm[i][2]
			if isRubber and (sj < 1 or bj > 0) then
				local d = (rho - rr) / h
				rho = rr + (rho - rr) * sj
				y = y * (1 + bj * sin(pi * math.Clamp(d, 0, 1)))
			end
			verts[#verts + 1] = {
				pos = Vector(rho * c, y, rho * sn),
				normal = Vector(nr * c, ny, nr * sn),
				u = len[i] / acc,
				v = j / N,
			}
		end
	end
	for j = 0, N - 1 do
		for i = 1, np - 1 do
			local a = j * np + i
			local bq, cq, dq = a + 1, a + np, a + np + 1
			if FLIP then
				idx[#idx + 1] = a idx[#idx + 1] = bq idx[#idx + 1] = cq
				idx[#idx + 1] = bq idx[#idx + 1] = dq idx[#idx + 1] = cq
			else
				idx[#idx + 1] = a idx[#idx + 1] = cq idx[#idx + 1] = bq
				idx[#idx + 1] = bq idx[#idx + 1] = cq idx[#idx + 1] = dq
			end
		end
	end
	return verts, idx
end

M.Cache = M.Cache or {}

-- Static IMesh for undeformed tires. Cached by quantised parameters, shared between identical tires.
function M.GetStatic(zone, r, w, aspect, N)
	local key = string.format("%s|%.2f|%.2f|%.2f|%d", zone, r, w, aspect, N)
	local m = M.Cache[key]
	if m and m:IsValid() then return m end
	local prof, rr, h = M.Profiles(r, w, aspect)
	local verts, idx = M.Build(zone, prof, rr, h, N)
	local tris = {}
	for i = 1, #idx do
		local v = verts[idx[i]]
		tris[i] = {pos = v.pos, normal = v.normal, u = v.u, v = v.v}
	end
	m = Mesh(M.Mat[zone])
	m:BuildFromTriangles(tris)
	M.Cache[key] = m
	return m
end

function M.Stats(r, w, aspect, N)
	local prof, rr, h = M.Profiles(r, w, aspect)
	local out = {}
	for _, z in ipairs({"rubber", "rim"}) do
		local v, i = M.Build(z, prof, rr, h, N)
		out[z] = {verts = #v, tris = #i / 3}
	end
	return out
end

-- Immediate-mode draw of a deformed rubber zone (rim is never deformed, use GetStatic for it).
function M.DrawDeformed(r, w, aspect, N, s, b)
	local prof, rr, h = M.Profiles(r, w, aspect)
	local verts, idx = M.Build("rubber", prof, rr, h, N, s, b)
	render.SetMaterial(M.Mat.rubber)
	mesh.Begin(MATERIAL_TRIANGLES, #idx / 3)
	for i = 1, #idx do
		local v = verts[idx[i]]
		mesh.Position(v.pos) mesh.Normal(v.normal) mesh.TexCoord(0, v.u, v.v) mesh.AdvanceVertex()
	end
	mesh.End()
end

-- Rotation taking unit vector `from` onto unit vector `to`, as a Matrix (Rodrigues).
function M.AxleMatrix(from, to)
	local m = Matrix()
	local d = from:Dot(to)
	if d > 0.99999 then return m end
	local ax
	if d < -0.99999 then
		ax = from:Cross(Vector(1, 0, 0))
		if ax:LengthSqr() < 1e-4 then ax = from:Cross(Vector(0, 0, 1)) end
		ax:Normalize()
		d = -1
	else
		ax = from:Cross(to) ax:Normalize()
	end
	local ang = math.acos(math.Clamp(d, -1, 1))
	local c, s = cos(ang), sin(ang)
	local x, y, z = ax.x, ax.y, ax.z
	local t = 1 - c
	m:SetField(1, 1, t * x * x + c)     m:SetField(1, 2, t * x * y - s * z) m:SetField(1, 3, t * x * z + s * y)
	m:SetField(2, 1, t * x * y + s * z) m:SetField(2, 2, t * y * y + c)     m:SetField(2, 3, t * y * z - s * x)
	m:SetField(3, 1, t * x * z - s * y) m:SetField(3, 2, t * y * z + s * x) m:SetField(3, 3, t * z * z + c)
	return m
end
