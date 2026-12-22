-- Tread ring of a soft GTire. Created and owned by a gtire_wheel hub; never spawned on its own.
-- Invisible (the hub draws the whole tire) and invisible to ray traces, so the physgun and tools always
-- land on the hub, which is what constraints must attach to.
ENT.Type = "anim"
ENT.Base = "base_anim"
ENT.PrintName = "GTire tread"
ENT.Spawnable = false
ENT.DoNotDuplicate = true
ENT.PhysgunDisabled = true
ENT.m_tblToolsAllowed = {}

function ENT:TestCollision(start, delta, isbox)
	if isbox then return true end
end

if CLIENT then
	function ENT:Draw() end
	return
end

AddCSLuaFile()

function ENT:Initialize()
	self:SetModel("models/hunter/misc/sphere025x025.mdl")
	self:SetNoDraw(true)
	self:DrawShadow(false)
end

-- Mass and inertia are set by the hub (its share of the tire's).
function ENT:Setup(hub, r, w, aspect, ax, spherical, mat)
	self.Hub = hub
	if not GTire.InitCollider(self, r, w, aspect, ax, spherical, mat) then return false end
	self:SetMoveType(MOVETYPE_VPHYSICS)
	local p = self:GetPhysicsObject()
	if not IsValid(p) then return false end
	p:SetMaterial(mat)
	p:SetDamping(0, 0)
	p:Wake()
	return true
end

-- Impact sounds come from the tread, which is what actually touches things.
function ENT:PhysicsCollide(data)
	if IsValid(self.Hub) then self.Hub:PhysicsCollide(data) end
end
