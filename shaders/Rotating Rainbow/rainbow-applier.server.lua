local RAINBOW_SHADER_NAME = "Rainbow_Outline"
local RAINBOW_EVERYTHING = false
local RAINBOW_DISPLACEMENT_PARAM = "colorDisplacement"
local RAINBOW_DISPLACEMENT_SPEED = 1

World.DefineComponent("RainbowMaterial")
local allRainbowMaterials = World.Query(Component.SurfaceMaterial)
if not RAINBOW_EVERYTHING then
    allRainbowMaterials = allRainbowMaterials:With(Component.RainbowMaterial)
end

local function applyRainbowMaterial(entity, materialComponent)
	local ok, material = pcall(Materials.GetMaterial, materialComponent.Material)
	if not ok or not material then
	    warn(`RainbowApplier: Material for Instance {entity.Name} returned "{material}" instead of a valid material name`)
		entity:Remove(Component.RainbowMaterial)
		return
	end

	if material.Shader ~= RAINBOW_SHADER_NAME then
	    material.Shader = RAINBOW_SHADER_NAME

		material.Name += `_RAINBOW_{math.random()}`
		material = Materials.DefineMaterial(material)

		if not material then
			warn(`RainbowApplier: Failed to define material {materialComponent.Material}`)
			entity:Remove(Component.RainbowMaterial)
			return
		end

		materialComponent.Material = material
	end
end

local displacement = 0
allRainbowMaterials:System("RainbowApplier", function(query: Query, dt: number)
	for entity, materialComponent in query do
		applyRainbowMaterial(entity, materialComponent)

		displacement = (displacement + dt * RAINBOW_DISPLACEMENT_SPEED) % 1

		Materials.SetParam(materialComponent.Material, RAINBOW_DISPLACEMENT_PARAM, displacement)
	end
end)
