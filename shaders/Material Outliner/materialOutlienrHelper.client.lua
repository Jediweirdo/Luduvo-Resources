local world = game.World
local tag = world.Pair("Tag", "selected")
local material = "2810246167479189535"
-- Lower values reduce the cost of the mask camera but soften small details.
local maskResolution = 768
local captureOffset = Vector3.new(4096, 4096, 4096)
local maskLayer = 0x40000000
local roots, groups = {}, {}
local hierarchyWatches, helpers = {}, {}
local hierarchyDirty = true
local activeCamera, restoreLayer, maskCamera, binder
local lastPosition, captureForward, lastExtent

local function track(target)
    roots[target] = true
    hierarchyDirty = true
end

local function untrack(target)
    roots[target] = nil
    hierarchyDirty = true
end

world.GetComponentAddedSignal(tag):Connect(track)
world.GetComponentRemovedSignal(tag):Connect(untrack)
for target in world.Each(tag) do track(target) end

local function hierarchyChanged(child)
    if not helpers[child] then hierarchyDirty = true end
end

local function destroyGroup(group)
    for _, copy in {group.mask, group.ink} do
        if copy:IsAlive() then copy:Destroy() end
        helpers[copy] = nil
    end
end

local function rebuildHierarchy()
    hierarchyDirty = false
    local visited, wanted = {}, {}
    local function visit(node)
        if visited[node] or helpers[node] or not node:IsAlive() then return end
        visited[node] = true
        local operation = node:HasComponent("PartOperation")
        -- The character root's primitive is a collider. Its body is drawn by the limbs.
        local shape = node:HasComponent("Shape") and not node:HasComponent("Character")
        if operation or shape or node:HasComponent("Mesh") then wanted[node] = operation end
        -- A CSG result already renders all its operands as one surface.
        if operation then return end
        if not hierarchyWatches[node] then
            hierarchyWatches[node] = {
                node.ChildAdded:Connect(hierarchyChanged),
                node.ChildRemoved:Connect(hierarchyChanged),
            }
        end
        for _, child in node:GetChildren() do visit(child) end
    end

    for root in roots do visit(root) end
    for node, connections in hierarchyWatches do
        if not visited[node] or node:HasComponent("PartOperation") then
            for _, connection in connections do connection:Disconnect() end
            hierarchyWatches[node] = nil
        end
    end
    for target, group in groups do
        if wanted[target] ~= group.operation then
            destroyGroup(group)
            groups[target] = nil
        end
    end
    for target, operation in wanted do
        groups[target] = groups[target] or {operation = operation}
    end
end

for _, component in {"Shape", "Mesh", "PartOperation"} do
    local function geometryChanged(node)
        if roots[node] or groups[node] or hierarchyWatches[node] then hierarchyDirty = true end
    end
    world.GetComponentAddedSignal(component):Connect(geometryChanged)
    world.GetComponentRemovedSignal(component):Connect(geometryChanged)
end

local function releaseLayer()
    if restoreLayer and activeCamera and activeCamera:IsAlive() then
        local lens = activeCamera.CameraLens
        lens.cullMask = bit32.bor(lens.cullMask, maskLayer)
    end
    activeCamera, restoreLayer = nil, nil
end

local function makeCamera()
    maskCamera = Instance.Camera()
    local rt = maskCamera:AddComponent("CameraTarget")
    rt.width = maskResolution
    rt.height = maskResolution
    rt.transparent = true
    maskCamera.CameraLens.cullMask = maskLayer
    binder = Instance.Part()
    binder.Anchored = true
    binder.Collider = "None"
    binder.RenderDisabled = true
    binder.Albedo = maskCamera
    game.Materials.SetParam(material, "cameraMask", binder.Albedo)
end

local function stripOperationCopy(node)
    if node:HasComponent(tag) then node:RemoveComponent(tag) end
    if node:HasComponent("ScriptRef") then node:RemoveComponent("ScriptRef") end
    for _, child in node:GetChildren() do
        if child:HasComponent("PartOperation") or child:HasComponent("Shape") or child:HasComponent("Mesh") then
            stripOperationCopy(child)
        else
            child:Destroy()
        end
    end
end

local function makeCopy(target, operation)
    local p = if operation then target:Clone() else Instance.Part()
    if operation then
        stripOperationCopy(p)
        p.UsePartColor = true
    end
    p.Anchored = true
    p.Collider = "None"
    p.ShadowOff = true
    return p
end

-- Scale about the perspective camera so the ink keeps its screen silhouette
-- while keeping the ink in front throughout transparency changes.
local inkScale = 0.998
local function sync(target, group, cameraPos)
    local operation = group.operation
    local mesh = target.Mesh
    local shape = if target:HasComponent("Shape") then target.Shape.Type else nil
    if not operation and not mesh and not shape then return end
    if not group.mask then
        group.mask = makeCopy(target, operation)
        group.ink = makeCopy(target, operation)
        helpers[group.mask], helpers[group.ink] = true, true
        group.mask.Name = "CoverageOutlineMask"
        group.mask:AddComponent("RenderMask").mask = maskLayer
        group.mask.Material = "Plastic"
        group.mask.Transparency = 0
        group.ink.Name = "CoverageOutlineInk"
        group.ink.Material = material
        group.ink.Transparency = 0
        -- An operation treats child parts as operands, so its copies stay at world level.
        if not operation then
            group.mask.Parent = target
            group.ink.Parent = target
        end
    end
    if not operation and (group.mesh ~= mesh or group.shape ~= shape) then
        for _, copy in {group.mask, group.ink} do
            if mesh then
                copy.Mesh = mesh
            else
                if copy:HasComponent("Mesh") then copy:RemoveComponent("Mesh") end
                copy.Shape.Type = shape
            end
        end
        group.mesh, group.shape = mesh, shape
    end
    local size, hidden = target.Size, target.RenderDisabled
    if group.size ~= size then
        group.mask.Size = size
        group.size = size
    end
    if group.hidden ~= hidden then
        group.mask.RenderDisabled, group.ink.RenderDisabled = hidden, hidden
        group.hidden = hidden
    end
    local pos, rot = target.Position, target.RotationVector
    if group.pos ~= pos or group.rot ~= rot then
        group.mask:PivotTo(pos + captureOffset, rot)

        group.pos, group.rot = pos, rot
    end

    local inkSize = size * inkScale
    -- The depth bias moves by just 0.2% of camera travel. Reposition it
    -- after 2.5% of viewing distance (about 0.05 pixels at a 1000px focal length).
    local view = cameraPos - pos
    local previousView = group.inkView
    local reposition = not previousView
    if previousView then
        local change = view - previousView
        reposition = vector.dot(change, change) > 0.000625 * vector.dot(view, view)
    end
    if group.inkSize ~= inkSize then
        group.ink.Size = inkSize
        group.inkSize = inkSize
    end
    if reposition or group.inkTarget ~= pos or group.inkRot ~= rot then
        local inkPos = pos + view * (1 - inkScale)
        group.ink:PivotTo(inkPos, rot)
        group.inkTarget, group.inkRot, group.inkView = pos, rot, view
    end
end

function Update(dt)
    if hierarchyDirty then rebuildHierarchy() end
    if not next(groups) then
        if maskCamera then
            releaseLayer()
            binder:Destroy()
            maskCamera:Destroy()
            binder, maskCamera, lastPosition, captureForward, lastExtent = nil, nil, nil, nil, nil
        end
        return
    end
    local camera = world.Camera
    if not camera then return end
    if not maskCamera then makeCamera() end
    if camera ~= activeCamera then
        releaseLayer()
        activeCamera = camera
        local lens = camera.CameraLens
        restoreLayer = bit32.btest(lens.cullMask, maskLayer)
        lens.cullMask = bit32.band(lens.cullMask, bit32.bnot(maskLayer))
    end
    local count, center = 0, Vector3.zero
    for target, group in groups do
        sync(target, group, camera.Position)
        if group.pos and not group.hidden then
            count += 1
            center += (group.pos - center) / count
        end
    end
    if count == 0 then return end

    -- Aim the mask at the outlined geometry. Turning in place then costs no
    -- camera or material updates, and a reused mask stays in the same projection.
    local pos = camera.Position
    local toward = center - pos
    local forward = camera:TransformDirection(Vector3.new(0, 0, -1))
    local extent = 1.4
    local compact = vector.magnitude(toward) > 0.01
    if compact then
        toward = vector.normalize(toward)
        for _, group in groups do
            if group.pos and not group.hidden then
                local delta = group.pos - pos
                local depth = vector.dot(delta, toward)
                local radius = vector.magnitude(group.size) * 0.5
                if depth - radius <= 0 or vector.magnitude(delta - toward * depth) + radius > depth - radius then
                    compact = false
                    break
                end
            end
        end
    end
    if compact then
        forward = toward
    else
        local right = camera:TransformDirection(Vector3.new(1, 0, 0))
        local point = pos + forward * 8
        local middle = world.WorldToScreen(point)
        local side = world.WorldToScreen(point + right * 8)
        local focal = math.abs(side.x - middle.x)
        if focal < 1 or middle.x < 1 or middle.y < 1 then return end
        extent = math.max(middle.x, middle.y) / focal * 1.2
    end
    if not captureForward or vector.dot(captureForward, forward) < 0.999 then
        local up = if math.abs(forward.y) < 0.98 then Vector3.yAxis else Vector3.zAxis
        local basis = rotation.look(forward, up)
        maskCamera.RotationVector = basis

        game.Materials.SetParam(material, "cameraForward", forward)
        captureForward = forward
    end
    if not lastExtent or math.abs(extent - lastExtent) > 0.001 * extent then
        maskCamera.CameraLens.fovY = 2 * math.atan(extent)
        game.Materials.SetParam(material, "halfProjection", 0.5 / extent)
        lastExtent = extent
    end
    if lastPosition ~= pos then
        maskCamera.Position = pos + captureOffset
        lastPosition = pos
    end
end
