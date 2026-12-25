local birdsEyeLens = World.DefineComponent("BirdsEyeLens", {
    Offset = Vector3.new(0, 10, 12), -- offset from its normal position
    Yaw = 0, -- yaw angle the camera faces in radians
    Pitch = math.rad(-80), -- pitch angle the camera faces in radians
    MinDistance = 1, -- minimum distance the camera can be from the player if canZoom is enabled
    MaxDistance = 24, -- maximum distance the camera can be from the player if canZoom is enabled
    Distance = 20, -- current distance the camera is from the player if canZoom is enabled
    canZoom = true, -- whether the camera can be zoomed in/out
    canOrbit = false, -- whether the camera's yaw can changed by the player
})

local oldCameras: {[Entity]: Entity} = {}
local camLock: {[Entity]: {Connection}} = {}

local zoomInPressed = false
local zoomOutPressed = false

local OLD_CAM_NAME = "OLDDDDD CAM"

function setCamera(cam: Entity, birdsEyeData)
    cam:Set({
        Position = cam.Position + birdsEyeData.Offset,
        OrthographicLens = {
            Size = math.clamp(birdsEyeData.Distance, birdsEyeData.MinDistance, birdsEyeData.MaxDistance)
        },
        CameraOrbit = {
            Yaw = birdsEyeData.Yaw,
            Pitch = 0,
            Active = true,
            FadeEnabled = false,
            MaxDistance = birdsEyeData.Distance,
            MinDistance = birdsEyeData.Distance,
            Distance = birdsEyeData.Distance,
            PitchPull = 0,
            PitchLimit = 0.0001, -- actually stops the flickering glitch. Keep number as small as humanly possible
            Punch = Vector3.new(birdsEyeData.Pitch, 0, 0),
            PunchOffset = Vector3.new(0,
                -birdsEyeData.Distance * math.sin(birdsEyeData.Pitch),
                birdsEyeData.Distance * ( 1 - math.cos(birdsEyeData.Pitch) )
            ),
        },
    })

    -- helps fix the glitchy cam when you move your player around a lot
    cam.InputSteer = birdsEyeData.canOrbit
end

birdsEyeLens.Added:Connect(function(cam)
    local oldName = string.find(cam.Name, OLD_CAM_NAME)

    if oldName then
        cam:Remove(birdsEyeLens)
        return
    end

    oldName = cam.Name

    cam.Name ..= "'s " .. OLD_CAM_NAME

    oldCameras[cam] = cam:Clone() -- views update in real time so I cant just keep the camView itself

    -- luduvo bug doesn't clone these hahahahahahhaha
    oldCameras[cam].InputSteer = cam.InputSteer
    oldCameras[cam].InputMove = cam.InputMove

    cam.Name = oldName

    local birdsEyeData = cam.BirdsEyeLens
    local shiftLockZoomContext = World.Find("Platform/ShiftLock/CameraZoom")
    local shiftLockZoomIn = shiftLockZoomContext and shiftLockZoomContext:Find("ZoomIn")
    local shiftLockZoomOut = shiftLockZoomContext and shiftLockZoomContext:Find("ZoomOut")
    local shiftLockZoomStep = shiftLockZoomContext and shiftLockZoomContext:Find("ZoomStep")

    setCamera(cam, birdsEyeData)

    camLock[cam] = { -- Connections to lock the camera orbit. Dies in BirdsEyeLens.Removed
        -- do error checking when the offset stuff changes
        cam:On(birdsEyeLens.Changed, function()
            local birdsEyeLens = cam.BirdsEyeLens
            if not birdsEyeLens then return end

            local min = birdsEyeData.MinDistance
            local max = birdsEyeData.MaxDistance

            if min < 0 then
                error("[BirdsEyeLens] Min is too low!")
            end

            if max < 0 then
                error("[BirdsEyeLens] Max is too low!")
            end

            if max < min then
                error("[BirdsEyeLens] Min is greater than max!")
            end

            setCamera(cam, birdsEyeData)
        end),

        cam:On(Component.OrthographicLens.Size.Changed, function()
            birdsEyeData.Distance = cam.OrthographicLens.Size -- gets clamped in setCamera via birdseye changed event
        end),
        cam:On(Component.CameraOrbit.Yaw.Changed, function()
            local lastYaw = birdsEyeData.Yaw

            if not birdsEyeData.canOrbit then
                cam.CameraOrbit.Yaw = lastYaw
                return
            end
            local yaw = cam.CameraOrbit.Yaw

            birdsEyeData.Yaw += yaw - lastYaw
        end),
    }

    if shiftLockZoomContext and (not shiftLockZoomIn or not shiftLockZoomOut or not shiftLockZoomStep) then
        warn("[BirdsEyeLens] Shiftlock exists, but BirdsEyeLens cannot find the button zoom controls!")
    end
    -- this solution disables shiftlock's zoom stuff, so this recreates it (assuming it exists)
    if shiftLockZoomIn then
        table.insert(camLock[cam], shiftLockZoomIn:On(Component.InputAction.Pressed, function()
            zoomInPressed = true
        end))
        table.insert(camLock[cam], shiftLockZoomIn:On(Component.InputAction.Released, function()
            zoomInPressed = false
        end))
    end
    if shiftLockZoomOut then
        table.insert(camLock[cam], shiftLockZoomOut:On(Component.InputAction.Pressed, function()
            zoomOutPressed = true
        end))
        table.insert(camLock[cam], shiftLockZoomOut:On(Component.InputAction.Released, function()
            zoomOutPressed = false
        end))
    end
    if shiftLockZoomStep then
        table.insert(camLock[cam], shiftLockZoomStep:On(Component.InputAction.Pressed, function()
            -- can't test these because a Luduvo bug doesn't save InputBinding renames
            -- I just lifted these from the shiftlock zoom platform code, so change if broken
            local ZOOM_STEP_NEAR = 10
            local ZOOM_STEP_FAR = 20

           	if birdsEyeData.Distance > (ZOOM_STEP_NEAR + ZOOM_STEP_FAR) / 2 then
        		birdsEyeData.Distance = ZOOM_STEP_NEAR
        	else
        		birdsEyeData.Distance = ZOOM_STEP_FAR
        	end
        end))
    end
end)

birdsEyeLens.Removed:Connect(function(cam)
    local oldName = string.find(cam.Name, OLD_CAM_NAME)

    if oldName then return end

    -- I genuinely hate that this happens AFTER the camera is removed. 0 iq design
    local oldCamera = oldCameras[cam]
    if oldCamera == nil or not cam:IsAlive() then return end

    cam.InputSteer = oldCamera.InputSteer
    if camLock[cam] then
        for _, connection in camLock[cam] do
            connection:Disconnect()
        end
        camLock[cam] = nil
    end


    -- ANNNOOOOYYYYYIIINNNNGGGG. It can't take oldCamera.CameraLens directly because it thinks its a table???? WHYYYY
    if oldCamera:Has(Component.Position) then
        cam:Set({
            Position = oldCamera.Position,
        })
    else
        cam:Remove(Component.Position)
    end
    if oldCamera:Has(Component.CameraLens) then
        cam:Set({
            CameraLens = {
                ClipEnabled = oldCamera.CameraLens.ClipEnabled,
                ClipNormal = oldCamera.CameraLens.ClipNormal,
                ClipOffset = oldCamera.CameraLens.ClipOffset,
                CullMask = oldCamera.CameraLens.CullMask,
                FarZ = oldCamera.CameraLens.FarZ,
                FovAxis = oldCamera.CameraLens.FovAxis,
                FovY = oldCamera.CameraLens.FovY,
                NearZ = oldCamera.CameraLens.NearZ
            },
        })
    else
        cam:Remove(Component.CameraLens)
    end

    if oldCamera:Has(Component.OrthographicLens) then -- another thing: I wish I could rely on index checks rather than wordy has
        cam:Set({
            OrthographicLens = {
                Size = oldCamera.OrthographicLens.Size,
            }
        })
    else
        cam:Remove(Component.OrthographicLens)
    end
    if oldCamera:Has(Component.CameraOrbit) then
        cam:Set({
            CameraOrbit = {
                FadeEnabled = oldCamera.CameraOrbit.FadeEnabled,
                MinDistance = oldCamera.CameraOrbit.MinDistance,
                MaxDistance = oldCamera.CameraOrbit.MaxDistance,
                Distance = oldCamera.CameraOrbit.Distance,
                Pitch = oldCamera.CameraOrbit.Pitch,
                PitchPull = oldCamera.CameraOrbit.PitchPull,
                Punch = oldCamera.CameraOrbit.Punch,
                PunchOffset = oldCamera.CameraOrbit.PunchOffset,
            }
        })
    else
        cam:Remove(Component.CameraOrbit)
    end

    oldCameras[cam] = nil
    oldCamera:Destroy()
end)

World.Query(Component.BirdsEyeLens, Component.OrthographicLens):System("WorseCameraZoom", function(query: Query, dt: number)

    -- since the flicker fix inadvertantly also disables native zoom, this recreates it
    -- not the same as default zoom behavior (much more stiff), but close enough
    for cam, birdsEyeData, zoom in query do
        local scroll = Input.Scroll

        if zoomInPressed then scroll = 1 end
        if zoomOutPressed then scroll = -1 end

        if not birdsEyeData.canZoom or scroll == 0 then continue end

        scroll = zoom.Size * (1.3 ^ -scroll) -- vibes. Play with this if it feels off
        local newSize = math.clamp(scroll, birdsEyeData.MinDistance, birdsEyeData.MaxDistance)

        Tween.Play(cam,
            Component.OrthographicLens.Size,
            newSize, .3, -- more vibes. shorter time = less smooth, longer time = more laggy
            {
                Transition = "Cubic",
                Ease = "Out"
            }
        )
    end
end)

return birdsEyeLens
