-- Adapted from WildPaintBrush's code that does the same thing but
-- specialized only for the right hand. This animates regardless of
-- where... for better or worse

-- CURRENTLY BROKEN!!!1
local tools = require("@luduvo/tools")
-- Add this as an attachment to the tool and it should work
local BODY_PARTS = {
    "RightArm",
    "LeftArm",
    "Head",
    "Torso",
    "RightLeg",
    "LeftLeg",
}
local bodyPart = BODY_PARTS[self.Tool.GripHand] -- move this inside the functions if the tool placement gets updated dynamically

self.Equipped:Connect(function()
    local character = self:FindAncestor(Component.Character)
    local limb = character:Find(bodyPart.Name)
    if not character or limb.LimbPose.Rotation == 90 then return end

    character.AnimLayers[7] = {
        clip = "idle",
        speed = 0,
        mask = Animation.Part[bodyPart],
        loop = true,
        weight = 1
    }

    local equipTween = Tween.Play(limb, Component.LimbPose.Rotation, Vector3.new(90, 0, 0), 1)

    equipTween.Finished:Connect(function()
        character.AnimLayers[7] = nil
    end)
end)

self.Unequipped:Connect(function()
    local character = self:FindAncestor(Component.Character)
    local limb = character:Find(bodyPart.Name)
    if not character or limb.LimbPose.Rotation == 0 then return end

    character.AnimLayers[7] = nil

    Tween.Play(limb, Component.LimbPose.Rotation, Vector3.new(0, 0, 0), 1)
end)
