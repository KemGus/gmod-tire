-- A soft tire is two bodies, hub and tread, whose rotation is locked by an engine joint that gives a little. Torque
-- another addon puts on the hub (an ACE/ACF gearbox's drive and brake) turned the hub alone and wound the joint up,
-- and ACE's brake, which a wheel touching the ground damps, swung the light hub until the engine removed the tire
-- (brake 10 on the research/t9_drift.lua car; hard tires took it). So torque about the axle is shared between hub
-- and tread by their inertia: both turn as one wheel, and the tread on the ground takes it as a hard tire does.
local PHYS = FindMetaTable("PhysObj")
GTire.RawApplyTorqueCenter = GTire.RawApplyTorqueCenter or PHYS.ApplyTorqueCenter
local raw = GTire.RawApplyTorqueCenter

function PHYS:ApplyTorqueCenter(tq)
	local e = self:GetEntity()
	local ring = IsValid(e) and e._ring
	if not ring or not IsValid(ring) or not self:IsMotionEnabled() then return raw(self, tq) end
	local rp = ring:GetPhysicsObject()
	if not IsValid(rp) or not rp:IsMotionEnabled() then return raw(self, tq) end
	local ax = e:GetAxleLocal()
	local ih, ir = (ax * self:GetInertia()):Length(), (ax * rp:GetInertia()):Length()
	local a = e:GetAxleWorld()
	local along = a * (tq:Dot(a) * ir / (ih + ir))
	raw(self, tq - along)
	raw(rp, along)
end
