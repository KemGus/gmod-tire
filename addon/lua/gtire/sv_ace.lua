-- ACE/ACF gearboxes link only a few entity classes, and a pasted gearbox makes its links again: a duplicated vehicle on
-- GTires came out with none, so no drive and no brakes. For the time of the call the tire gives a prop's class.
local ENTITY = FindMetaTable("Entity")

hook.Add("InitPostEntity", "GTire_GearboxLink", function()
	local box = scripted_ents.GetStored("acf_gearbox")
	local link = box and box.t.Link
	if not link then return end
	function box.t:Link(target, ...)
		if not IsValid(target) or target:GetClass() ~= "gtire_wheel" then return link(self, target, ...) end
		local getClass = ENTITY.GetClass
		ENTITY.GetClass = function(e) return e == target and "prop_physics" or getClass(e) end
		local res = {pcall(link, self, target, ...)}
		ENTITY.GetClass = getClass
		if not res[1] then error(res[2], 0) end
		GTire.RefreshWheelLinks(target)
		return unpack(res, 2)
	end
end)
