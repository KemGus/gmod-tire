-- Q menu > Options > GTire: server-wide and per-client settings that do not belong on the spawn tool.
hook.Add("PopulateToolMenu", "GTire_Options", function()
	spawnmenu.AddToolMenuOption("Options", "GTire", "GTire_Settings", "Settings", "", "", function(cp)
		cp:ClearControls()

		cp:Help("Server (admins only)")
		local warn = vgui.Create("DLabel", cp)
		warn:SetWrap(true) warn:SetAutoStretchVertical(true) warn:SetTextColor(Color(255, 170, 0))
		function warn:Think()
			local raise = GetConVar("gtire_raise_angvel"):GetBool()
			local txt = raise and string.format("WARNING: GTire raises the global physics angular velocity cap to %d deg/s (stock ~7272) so fast wheels do not hit it. This affects all physics objects.", GetConVar("gtire_maxangvel"):GetInt())
				or "Angular velocity cap is NOT raised: wheels are limited to the stock cap (~122 km/h for a 16-unit wheel)."
			if self._t ~= txt then self._t = txt self:SetText(txt) self:SizeToContentsY() end
		end
		cp:AddItem(warn)
		cp:CheckBox("Raise angular velocity cap", "gtire_raise_angvel")
		cp:NumSlider("Angular velocity cap (deg/s)", "gtire_maxangvel", 7272, 200000, 0)
		cp:CheckBox("Squeal sounds", "gtire_squeal")

		cp:Help("Experimental")
		cp:NumSlider("Collision sides (0 = auto)", "gtire_hullsides", 0, 128, 0)
		cp:Help("Round shapes in Source physics like to creep and roll on their own when parked. More sides make it less likely but not gone, and cost more to build. Applies to tires spawned or rebuilt after changing it.")

		cp:Help("Client (this PC only)")
		cp:CheckBox("Spin marker on rim", "gtire_spin_marker")
		cp:CheckBox("Always draw simplified model", "gtire_force_simple")
		cp:NumSlider("Mesh segments", "gtire_segments", 12, 64, 0)
		cp:NumSlider("LOD distance", "gtire_lod_dist", 100, 3000, 0)
	end)
end)
