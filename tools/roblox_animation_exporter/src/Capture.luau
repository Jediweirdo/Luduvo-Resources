local Capture = {}

local expectedParents = {
    Torso = "HumanoidRootPart",
    Head = "Torso",
    ["Left Arm"] = "Torso",
    ["Right Arm"] = "Torso",
    ["Left Leg"] = "Torso",
    ["Right Leg"] = "Torso",
}

local function getSelection(selection)
    local rig, sequence
    for _, object in selection do
        if object:IsA("Model") then
            assert(not rig, "Select one R6 rig model.")
            rig = object
        elseif object:IsA("KeyframeSequence") then
            assert(not sequence, "Select one saved KeyframeSequence.")
            sequence = object
        end
    end
    assert(rig and sequence, "Select the R6 rig and its saved KeyframeSequence together in Explorer.")
    return rig, sequence
end

local function captureMotors(rig)
    local motors = {}
    for _, joint in rig:GetDescendants() do
        if not joint:IsA("Motor6D") then
            continue
        end

        local parent, part = joint.Part0, joint.Part1
        if parent and part and expectedParents[part.Name] == parent.Name
            and part:IsDescendantOf(rig) and parent:IsDescendantOf(rig)
        then
            assert(not motors[part.Name], "The rig has duplicate motors for " .. part.Name .. ".")
            motors[part.Name] = {
                c0 = { joint.C0:GetComponents() },
                c1 = { joint.C1:GetComponents() },
            }
        end
    end

    for name in expectedParents do
        assert(motors[name], "Missing R6 Motor6D for " .. name .. ". Select the original R6 rig.")
    end
    return motors
end

function Capture.selection(selection)
    local rig, sequence = getSelection(selection)
    local motors = captureMotors(rig)
    local keyframes = {}

    for _, keyframe in sequence:GetKeyframes() do
        local poses = {}
        local markers = {}
        for _, instance in keyframe:GetDescendants() do
            if instance:IsA("Pose") then
                table.insert(poses, {
                    name = instance.Name,
                    cframe = { instance.CFrame:GetComponents() },
                    weight = instance.Weight,
                    easing = instance.EasingStyle.Value,
                })
            elseif instance:IsA("KeyframeMarker") then
                table.insert(markers, instance.Name)
            end
        end

        table.insert(keyframes, {
            time = keyframe.Time,
            poses = poses,
            markers = markers,
        })
    end
    assert(#keyframes > 0, "The selected sequence has no keyframes.")

    return {
        version = 1,
        name = sequence.Name,
        loop = sequence.Loop,
        motors = motors,
        keyframes = keyframes,
    }
end

return Capture
