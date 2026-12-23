-- GTire: standalone parametric tire/wheel entity. No dependencies on ACE, Primitive or any other addon.
GTire = GTire or {}
GTire.Version = "1.1.0"

GTire.MODE_REAL, GTire.MODE_SIMPLE, GTire.MODE_HOLO = 0, 1, 2
GTire.DEFAULT_ANGVEL = 90000 -- deg/s; stock gmod cap is ~7272, which limits a 16.6u wheel to ~122 km/h
GTire.Limits = {rmin = 3, rmax = 250, wmin = 1, wmax = 200}
-- Soft tires: the tread's mass and inertia, as a share of the tire's, on top of the hub (which keeps the whole set
-- mass: constraints act on it). Measured on the driven-car rig (tests/lua/drive.lua): at 0.1 the tread creeps and
-- tilts on the hub, 0.33 brakes at half the rate of a hard tire, 0.5 tracks and brakes close to one.
GTire.TREAD_SHARE, GTire.TREAD_MIN, GTire.TREAD_MAX = 0.5, 0.25, 1
GTire.REBOUND = 0.6 -- share of k*x the compressed spring pushes with while extending (rubber hysteresis)
GTire.REBOUND_V = 10 -- extension speed (u/s) where the full REBOUND share applies, ramped in below it
GTire.TENSION = 0.25 -- share of radial impulse the stretched carcass may pull with

GTire.SEG_MIN, GTire.SEG_MAX = 12, 128 -- drawn mesh segments around the circumference

-- Sidewall (rubber) height of a tire: `aspect` is a share of the radius, so the rim keeps its size whatever the width.
-- The 0.65 keeps the old default look (0.55 of a 10.8 wide, 16.6 radius tire).
function GTire.SidewallHeight(r, aspect)
	return math.Clamp(aspect * 0.65 * r, r * 0.06, r * 0.75)
end

CreateConVar("gtire_raise_angvel", "1", {FCVAR_ARCHIVE, FCVAR_REPLICATED, FCVAR_NOTIFY},
	"Let GTire raise physenv MaxAngularVelocity globally (needed for fast wheels). 0 = never touch it.")
CreateConVar("gtire_maxangvel", tostring(GTire.DEFAULT_ANGVEL), {FCVAR_ARCHIVE, FCVAR_REPLICATED},
	"Angular velocity cap (deg/s) GTire sets when gtire_raise_angvel is 1.")
CreateConVar("gtire_squeal", "1", {FCVAR_ARCHIVE, FCVAR_REPLICATED}, "Enable tire squeal sounds.")
CreateConVar("gtire_hullsides", "0", {FCVAR_ARCHIVE, FCVAR_REPLICATED},
	"Collision hull sides per tire (0 = auto, else 32-128). Experimental: round convex shapes in Source physics tend to creep/roll on their own; more sides make it less likely, not gone.")

CreateConVar("gtire_segments_max", "64", {FCVAR_ARCHIVE, FCVAR_REPLICATED},
	"Most mesh segments per tire a client may draw with (12-128). Each client caps it further with gtire_segmentcap.")

function GTire.MaxSegments()
	return math.Clamp(GetConVar("gtire_segments_max"):GetInt(), GTire.SEG_MIN, GTire.SEG_MAX)
end

AddCSLuaFile("gtire/cl_mesh.lua")
AddCSLuaFile("gtire/cl_lang.lua")
AddCSLuaFile("gtire/cl_options.lua")
-- developer tools ship only in dev checkouts; release builds leave them out
if file.Exists("gtire/cl_debug.lua", "LUA") then AddCSLuaFile("gtire/cl_debug.lua") end

if CLIENT then
	include("gtire/cl_mesh.lua")
	include("gtire/cl_lang.lua")
	include("gtire/cl_options.lua")
	if file.Exists("gtire/cl_debug.lua", "LUA") then include("gtire/cl_debug.lua") end
	return
end

if file.Exists("gtire/sv_debug.lua", "LUA") then include("gtire/sv_debug.lua") end
include("gtire/sv_latches.lua")
include("gtire/sv_torque.lua")
include("gtire/sv_ace.lua")

function GTire.ApplyAngCap()
	local ps = physenv.GetPerformanceSettings()
	local cur = ps.MaxAngularVelocity
	if not GetConVar("gtire_raise_angvel"):GetBool() then
		if GTire.SetAngVel and math.abs(cur - GTire.SetAngVel) < 1 then
			ps.MaxAngularVelocity = GTire.OrigAngVel
			physenv.SetPerformanceSettings(ps)
		end
		GTire.SetAngVel, GTire.OrigAngVel = nil, nil
		return false
	end
	local want = GetConVar("gtire_maxangvel"):GetFloat()
	if GTire.SetAngVel and math.abs(cur - GTire.SetAngVel) < 1 then
		want = math.max(want, GTire.OrigAngVel)
	elseif cur >= want then
		return false
	end
	GTire.OrigAngVel = GTire.OrigAngVel or cur
	ps.MaxAngularVelocity = want
	physenv.SetPerformanceSettings(ps)
	GTire.SetAngVel = want
	return true, GTire.OrigAngVel, want
end

local function announce()
	local changed, from, to = GTire.ApplyAngCap()
	if changed then
		MsgC(Color(255, 170, 0), "[GTire] WARNING: ", color_white,
			string.format("physenv MaxAngularVelocity raised globally %d -> %d deg/s so fast wheels do not hit the engine cap.\n", from, to),
			"        This affects every physics object. Set gtire_raise_angvel 0 to opt out.\n")
	else
		MsgC(Color(120, 220, 120), "[GTire] ", color_white, "loaded (angular velocity cap untouched).\n")
	end
end
hook.Add("InitPostEntity", "GTire_Boot", announce)
hook.Add("PostCleanupMap", "GTire_Boot", function() GTire.ApplyAngCap() end)
if GAMEMODE then announce() end
cvars.AddChangeCallback("gtire_raise_angvel", function() GTire.ApplyAngCap() end, "gtire")
cvars.AddChangeCallback("gtire_maxangvel", function() GTire.ApplyAngCap() end, "gtire")
