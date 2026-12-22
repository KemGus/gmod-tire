--- Library for interfacing with GTire entities
-- @name gtire
-- @class library
-- @libtbl gtire_library
SF.RegisterLibrary("gtire")

local checkluatype = SF.CheckLuaType
local checkpermission = SF.Permissions.check
local registerprivilege = SF.Permissions.registerPrivilege

registerprivilege("entities.gtire", "GTire", "Allows the user to control GTire tires", { entities = {} })

return function(instance)

local checktype = instance.CheckType
local ents_methods = instance.Types.Entity.Methods
local getent = instance.Types.Entity.Unwrap or instance.Types.Entity.GetEntity

local function isTire(ent)
	return IsValid(ent) and ent:GetClass() == "gtire_wheel"
end

--- Sets a GTire's pressure (0-1). Only matters on soft tires.
-- @server
-- @param number pressure The pressure to set (0-1)
function ents_methods:gtireSetPressure(p)
	local this = getent(self)

	checkluatype(p, TYPE_NUMBER)
	if not isTire(this) then SF.Throw("Entity is not a GTire", 2) end

	checkpermission(instance, this, "entities.gtire")

	local ok, why = GTire.SetPressure(this, instance.player, p)
	if not ok then SF.Throw(why, 2) end
end

--- Returns a GTire's pressure (0-1)
-- @server
-- @return number The pressure
function ents_methods:gtireGetPressure()
	local this = getent(self)
	if not isTire(this) then SF.Throw("Entity is not a GTire", 2) end
	return this:GetPressure()
end

--- Returns a GTire's tread deflection in units (soft tires, else 0)
-- @server
-- @return number The deflection
function ents_methods:gtireDeflection()
	local this = getent(self)
	if not isTire(this) then SF.Throw("Entity is not a GTire", 2) end
	return this._defl or 0
end

end
