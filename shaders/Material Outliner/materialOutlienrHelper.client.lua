-- CURRENTLY BROKEN!!!!

-- This is the tag used to identify stuff you want to outline. Chae it to whatever you want
local TAG: string = "selected"
-- Change this to the material ID you set in materialDefiner.server.lua
local OUTLINE_MATERIAL_ID: string = "2810246167479189535"
-- Lower values reduce the cost of the mask camera but soften small details.
local RESOLUTION: number = 768
local INK_SCALE: number = 0.998

-- You probably don't need to touch these
local CAPTURE_OFFSET: vector = Vector3.new(4096, 4096, 4096)
local MASK_LAYER: number = 0x40000000

local World: World = game.World
local roots: {[Instance]: boolean}, groups: {[Instance]: group} = {}, {}
local hierarchyWatches: {[Instance]: {SignalConnection}}, helpers: {[Instance]: boolean} = {}, {}
local hierarchyDirty: boolean = true
local activeCamera: Instance?, maskCamera: Instance?, binder: Instance?
local restoreLayer: boolean?
local lastPosition: vector?, captureForward: vector?
local lastExtent: number?

type group = {
    operation: boolean,
    mask: Instance?,
    ink: Instance?,
    size: vector?,
    hidden: boolean?,
    rot: vector?,
    inkTarget: vector?,
    inkSize: vector?,
    inkRot: vector?,
    inkView: vector?,
    mesh: string?,
    shape: string?,
    pos: vector?,
}

local function hierarchyChanged(child: Instance)
    if not helpers[child] then hierarchyDirty = true end
end

local function destroyGroup(group: group)
    for _, copy: Instance? in {group.mask, group.ink} do
        if copy then
            if copy:IsAlive() then copy:Destroy() end
            helpers[copy] = nil
        end
    end
end

local function rebuildHierarchy()
    local visited: {[Instance]: boolean}, wanted: {[Instance]: boolean} = {}, {}

    hierarchyDirty = false
    local function visit(node: Instance)
        if visited[node] or helpers[node] or not node:IsAlive() then return end
        visited[node] = true
        local operation: boolean = node:HasComponent("PartOperation")

        local shape: boolean = node:HasComponent("Shape") and not node:HasComponent("Character")
        if operation or shape or node:HasComponent("Mesh") then wanted[node] = operation end

        if operation then return end

        if not hierarchyWatches[node] then
            hierarchyWatches[node] = {
                node.ChildAdded:Connect(hierarchyChanged),
                node.ChildRemoved:Connect(hierarchyChanged),
            }
        end

        for _, child: Instance in node:GetChildren() do visit(child) end
    end

    for root: Instance in roots do visit(root) end
    for node: Instance, connections: {SignalConnection} in hierarchyWatches do
        if not visited[node] or node:HasComponent("PartOperation") then
            for _, connection: SignalConnection in connections do connection:Disconnect() end
            hierarchyWatches[node] = nil
        end
    end
    for target: Instance, group: group in groups do
        if wanted[target] ~= group.operation then
            destroyGroup(group)
            groups[target] = nil
        end
    end
    for target: Instance, operation: boolean in wanted do
        groups[target] = groups[target] or {operation = operation}
    end
end

for _, component: string in {"Shape", "Mesh", "PartOperation"} do
    local function geometryChanged(node: Instance)
        if roots[node] or groups[node] or hierarchyWatches[node] then hierarchyDirty = true end
    end

    World.GetComponentAddedSignal(component):Connect(geometryChanged)
    World.GetComponentRemovedSignal(component):Connect(geometryChanged)
end

local function releaseLayer()
    if restoreLayer and activeCamera and activeCamera:IsAlive() then
        local lens: CameraLensComponent = activeCamera.CameraLens
        lens.cullMask = bit32.bor(lens.cullMask, MASK_LAYER)
    end
    activeCamera, restoreLayer = nil, nil
end

local function makeCamera()
    maskCamera = Instance.Camera()
    local rt: CameraTargetComponent = maskCamera:AddComponent("CameraTarget")
    rt.width = RESOLUTION
    rt.height = RESOLUTION
    rt.transparent = true
    maskCamera.CameraLens.cullMask = MASK_LAYER
    binder = Instance.Part()
    binder.Anchored = true
    binder.Collider = "None"
    binder.RenderDisabled = true
    binder.Albedo = maskCamera
    game.materials.SetParam(OUTLINE_MATERIAL_ID, "cameraMask", binder.Albedo)
end

local function stripOperationCopy(node: Instance)
    if node:HasComponent(World.Pair("Tag", TAG)) then node:RemoveComponent(World.Pair("Tag", TAG)) end
    if node:HasComponent("ScriptRef") then node:RemoveComponent("ScriptRef") end

    for _, child: Instance in node:GetChildren() do
        if child:HasComponent("PartOperation") or child:HasComponent("Shape") or child:HasComponent("Mesh") then
            stripOperationCopy(child)
        else
            child:Destroy()
        end
    end
end

local function makeCopy(target: Instance, operation: boolean): Instance
    local p: Instance = if operation then target:Clone() else Instance.Part()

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
local function sync(target: Instance, group: group, cameraPos: vector)
    local operation: boolean = group.operation
    local mesh: string? = target.Mesh
    local shape: string? = if target:HasComponent("Shape") then target.Shape.Type else nil
    if not operation and not mesh and not shape then return end

    if not group.mask then
        group.mask = makeCopy(target, operation)
        group.ink = makeCopy(target, operation)
        helpers[group.mask], helpers[group.ink] = true, true
        group.mask.Name = "CoverageOutlineMask"
        group.mask:AddComponent("RenderMask").mask = MASK_LAYER
        group.mask.material = "Plastic"
        group.mask.Transparency = 0
        group.ink.Name = "CoverageOutlineInk"
        group.ink.material = OUTLINE_MATERIAL_ID
        group.ink.Transparency = 0
        -- An operation treats child parts as operands, so its copies stay at World level.
        if not operation then
            group.mask.Parent = target
            group.ink.Parent = target
        end
    end

    if not operation and (group.mesh ~= mesh or group.shape ~= shape) then
        for _, copy: Instance? in {group.mask, group.ink} do
            if copy then
                if mesh then
                    copy.Mesh = mesh
                else
                    if copy:HasComponent("Mesh") then copy:RemoveComponent("Mesh") end
                    copy.Shape.Type = shape
                end
            end
        end

        group.mesh, group.shape = mesh, shape
    end

    local size: vector, hidden: boolean = target.Size, target.RenderDisabled

    if group.size ~= size then
        group.mask.Size = size
        group.size = size
    end
    if group.hidden ~= hidden then
        group.mask.RenderDisabled, group.ink.RenderDisabled = hidden, hidden
        group.hidden = hidden
    end

    local pos: vector, rot: vector = target.Position, target.RotationVector

    if group.pos ~= pos or group.rot ~= rot then
        group.mask:PivotTo(pos + CAPTURE_OFFSET, rot)

        group.pos, group.rot = pos, rot
    end

    local inkSize: vector = size * INK_SCALE
    local view: vector = cameraPos - pos
    local previousView: vector? = group.inkView
    local reposition: boolean = not previousView

    if previousView then
        local change: vector = view - previousView
        reposition = vector.dot(change, change) > 0.000625 * vector.dot(view, view)
    end
    if group.inkSize ~= inkSize then
        group.ink.Size = inkSize
        group.inkSize = inkSize
    end
    if reposition or group.inkTarget ~= pos or group.inkRot ~= rot then
        local inkPos: vector = pos + view * (1 - INK_SCALE)
        group.ink:PivotTo(inkPos, rot)
        group.inkTarget, group.inkRot, group.inkView = pos, rot, view
    end
end

local function track(target: Instance)
    roots[target] = true
    hierarchyDirty = true
end

local function untrack(target: Instance)
    roots[target] = nil
    hierarchyDirty = true
end

World.GetComponentAddedSignal(World.Pair("Tag", TAG)):Connect(track)
World.GetComponentRemovedSignal(World.Pair("Tag", TAG)):Connect(untrack)

function Update(dt: number)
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

    local camera: Instance? = World.Camera
    if not camera then return end

    if not maskCamera then makeCamera() end
    if camera ~= activeCamera then
        releaseLayer()
        activeCamera = camera
        local lens: CameraLensComponent = camera.CameraLens
        restoreLayer = bit32.btest(lens.cullMask, MASK_LAYER)
        lens.cullMask = bit32.band(lens.cullMask, bit32.bnot(MASK_LAYER))
    end

    local count: number, center: vector = 0, Vector3.zero
    for target: Instance, group: group in groups do
        sync(target, group, camera.Position)
        if group.pos and not group.hidden then
            count += 1
            center += (group.pos - center) / count
        end
    end
    if count == 0 then return end

    local pos: vector = camera.Position
    local toward: vector = center - pos
    local forward: vector = camera:TransformDirection(Vector3.new(0, 0, -1))
    local extent: number = 1.4
    local compact: boolean = vector.magnitude(toward) > 0.01

    if compact then
        toward = vector.normalize(toward)
        for _, group: group in groups do
            if group.pos and not group.hidden then
                local delta: vector = group.pos - pos
                local depth: number = vector.dot(delta, toward)
                local radius: number = vector.magnitude(group.size) * 0.5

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
        local right: vector = camera:TransformDirection(Vector3.new(1, 0, 0))
        local point: vector = pos + forward * 8
        local middle: vector = World.WorldToScreen(point)
        local side: vector = World.WorldToScreen(point + right * 8)
        local focal: number = math.abs(side.x - middle.x)
        if focal < 1 or middle.x < 1 or middle.y < 1 then return end

        extent = math.max(middle.x, middle.y) / focal * 1.2
    end
    if not captureForward or vector.dot(captureForward, forward) < 0.999 then
        local up: vector = if math.abs(forward.y) < 0.98 then Vector3.yAxis else Vector3.zAxis
        local basis: vector = rotation.look(forward, up)
        maskCamera.RotationVector = basis

        game.materials.SetParam(OUTLINE_MATERIAL_ID, "cameraForward", forward)
        captureForward = forward
    end
    if not lastExtent or math.abs(extent - lastExtent) > 0.001 * extent then
        maskCamera.CameraLens.fovY = 2 * math.atan(extent)
        game.materials.SetParam(OUTLINE_MATERIAL_ID, "halfProjection", 0.5 / extent)
        lastExtent = extent
    end
    if lastPosition ~= pos then
        maskCamera.Position = pos + CAPTURE_OFFSET
        lastPosition = pos
    end
end
