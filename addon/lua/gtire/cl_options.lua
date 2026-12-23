-- Q menu > Options > GTire: server-wide and per-client settings that do not belong on the spawn tool.
hook.Add("PopulateToolMenu", "GTire_Options", function()
	spawnmenu.AddToolMenuOption("Options", "GTire", "GTire_Settings", "Settings", "", "", function(cp)
		cp:ClearControls()

		cp:Help("Server (admins only)")
		local function warnText()
			return GetConVar("gtire_raise_angvel"):GetBool() and string.format("WARNING: GTire raises the global physics angular velocity cap to %d deg/s (stock ~7272) so fast wheels do not hit it. This affects all physics objects.", GetConVar("gtire_maxangvel"):GetInt())
				or "Angular velocity cap is NOT raised: wheels are limited to the stock cap (~122 km/h for a 16-unit wheel)."
		end
		local warn = cp:Help(warnText())
		warn:SetTextColor(Color(255, 170, 0))
		local wthink = warn.Think
		function warn:Think()
			if wthink then wthink(self) end
			local txt = warnText()
			if self:GetText() ~= txt then self:SetText(txt) end
		end
		cp:CheckBox("Raise angular velocity cap", "gtire_raise_angvel")
		cp:NumSlider("Angular velocity cap (deg/s)", "gtire_maxangvel", 7272, 200000, 0)
		cp:CheckBox("Squeal sounds", "gtire_squeal")
		cp:NumSlider("Max mesh segments for clients", "gtire_segments_max", GTire.SEG_MIN, GTire.SEG_MAX, 0)

		cp:Help("Experimental")
		cp:NumSlider("Collision sides (0 = auto)", "gtire_hullsides", 0, 128, 0)
		cp:Help("Round shapes in Source physics like to creep and roll on their own when parked. More sides make it less likely but not gone, and cost more to build. Applies to tires spawned or rebuilt after changing it.")

		cp:Help("Client (this PC only)")
		cp:CheckBox("Spin marker on rim", "gtire_spin_marker")
		cp:CheckBox("Always draw simplified model", "gtire_force_simple")
		local segs = cp:NumSlider("Mesh segments cap", "gtire_segmentcap", GTire.SEG_MIN, GTire.MaxSegments(), 0)
		local think = segs.Think
		function segs:Think()
			if think then think(self) end
			if self:GetMax() ~= GTire.MaxSegments() then self:SetMax(GTire.MaxSegments()) end
		end
		cp:ControlHelp("The most detail this PC draws, however the wheels are built. Lower draws faster.")
		cp:NumSlider("LOD distance", "gtire_lod_dist", 100, 3000, 0)
	end)
end)
