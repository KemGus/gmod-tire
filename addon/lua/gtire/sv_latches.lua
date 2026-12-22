-- Wire weld latches hold the entities they weld in Ent1/Ent2. Chips use them as handbrakes and low-speed holds on the
-- wheels (the BTR's Mobility Control), and pointing at the removed prop they welded nothing, so the brakes went.
-- Returns {latch = was welded} for the latches on `prop`, with their welds removed.
function GTire.ReleaseLatches(prop)
	local list = {}
	for _, l in ipairs(ents.FindByClass("gmod_wire_latch")) do
		if l.Ent1 == prop or l.Ent2 == prop then
			list[l] = IsValid(l.Constraint)
			if l.Remove_Weld then l:Remove_Weld() end
		end
	end
	return list
end

function GTire.RetargetLatches(list, old, new)
	for l, welded in pairs(list) do
		if IsValid(l) then
			if l.Ent1 == old then l.Ent1, l.Bone1 = new, 0 end
			if l.Ent2 == old then l.Ent2, l.Bone2 = new, 0 end
			if welded and l.Create_Weld then l:Create_Weld() end
		end
	end
end
