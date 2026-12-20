--!strict

local Signal = require("@luduvo/signal")
local StateComponent = assert(Component.Find("State")) :: Component<string>

export type ServerEntity = Entity
export type StateBindingInit = InputBindingInit
export type InputActionPlus = InputAction & {
    Pressed: Signal.Signal<Entity>,
    Released: Signal.Signal<Entity>,
}

export type StateHandle = {
    Entering: Signal.Signal<StateHandle?>,
    Exiting: Signal.Signal<StateHandle?>,
    read Exists: (self: StateHandle) -> boolean,
    read GetBinding: (self: StateHandle) -> InputActionPlus?,
    read Kill: (self: StateHandle) -> (),
    Name: string,
    Entity: Entity,
    Enabled: boolean,
}

export type State = StateHandle & {
    read Enter: (self: State) -> (),
    read Bind: (self: State, kind: InputActionKind, binding: InputBindingInit) -> InputActionPlus,
    read Enable: (self: State, enabled: boolean) -> (),
}

export type CrippledState = StateHandle & {
    read Bind: (self: CrippledState) -> InputActionPlus?,
}

local events = {
    Net = {
        Subscribe = Net.ToServer("Subscribe", {
            Entity = Field.Entity(), SubState = false, Generation = 0,
        }, { Reliable = true }),
        UpdateState = Net.ToClients("UpdateState", {
            Entity = Field.Entity(), StateName = "", Enabled = true, IsTransition = true, Generation = 0,
        }, { Reliable = true }),
        UpdateBindings = Net.ToClients("UpdateBindings", {
            Entity = Field.Entity(), StateName = "", Action = Field.Entity(), Generation = 0,
        }, { Reliable = true }),
    },
    Local = {
        StateChanging = Signal.new() :: Signal.Signal<Entity, StateHandle?, StateHandle?>,
        BindingsChanged = Signal.new() :: Signal.Signal<Entity, string, InputActionPlus, Entity>,
        StateToggled = Signal.new() :: Signal.Signal<Entity, string, boolean>,
        StateReset = Signal.new() :: Signal.Signal<Entity>,
    },
}

type Binding = {
    Entity: Entity,
    Input: InputActionPlus,
    Pressed: Connection,
    Released: Connection,
    Owned: boolean,
}

type EntityStates = {
    States: { [string]: StateHandle },
    Bindings: { [string]: Binding },
    InputContext: Entity?,
}

local entries: { [Entity]: EntityStates } = {}
local stateMethods = {}
local mirrorMethods = {}
local stateMetatable = { __index = stateMethods }
local mirrorMetatable = { __index = mirrorMethods }

local function getState(entity: Entity, name: string): StateHandle?
    local entry = entries[entity]

    return if entry then entry.States[name] else nil
end

local function getCurrent(entity: Entity): StateHandle?
    local entry = entries[entity]
    if not entry then return nil end

    local name: string? = (entity :: any).State

    return if name then entry.States[name] else nil
end

local function removeBinding(entry: EntityStates, name: string)
    local binding = entry.Bindings[name]
    if not binding then return end

    entry.Bindings[name] = nil

    binding.Pressed:Disconnect()
    binding.Released:Disconnect()
    binding.Input.Pressed:DisconnectAll()
    binding.Input.Released:DisconnectAll()

    if binding.Owned and binding.Entity:IsAlive() then
        binding.Entity:Destroy()
    end
end

local function resetState(entity: Entity)
    local entry = entries[entity]
    if not entry then return end

    entries[entity] = nil

    for _, state in entry.States do
        state.Entering:DisconnectAll()
        state.Exiting:DisconnectAll()
    end

    for name in entry.Bindings do
        removeBinding(entry, name)
    end

    if entry.InputContext and entry.InputContext:IsAlive() then
        entry.InputContext:Destroy()
    end

    events.Local.StateReset:Fire(entity)
end

StateComponent.Removed:Connect(resetState)

local function exists(self: StateHandle): boolean
    return getState(self.Entity, self.Name) == self
end

local function getBinding(self: StateHandle): InputActionPlus?
    local entry = entries[self.Entity]
    local binding = entry and entry.Bindings[self.Name]
    return if binding and binding.Entity:IsAlive() then binding.Input else nil
end

stateMethods.Exists = exists
stateMethods.GetBinding = getBinding
mirrorMethods.Exists = exists
mirrorMethods.GetBinding = getBinding
mirrorMethods.Bind = getBinding

local function register(entity: Entity, name: string, mirrored: boolean): StateHandle
    local entry = entries[entity]
    if not entry then
        local created: EntityStates = { States = {}, Bindings = {}, InputContext = nil :: Entity? }
        entries[entity] = created
        entry = created
        entity:Add(StateComponent)
    end

    local state = entry.States[name]
    local metatable = if mirrored then mirrorMetatable else stateMetatable

    if state then
        if getmetatable(state) ~= metatable then
            removeBinding(entry, name)
            setmetatable(state, metatable)
        end
        return state
    end

    state = setmetatable({
        Name = name,
        Entity = entity,
        Enabled = true,
        Entering = Signal.new() :: Signal.Signal<StateHandle?>,
        Exiting = Signal.new() :: Signal.Signal<StateHandle?>,
    }, metatable) :: StateHandle
    entry.States[name] = state
    return state
end

local function setState(entity: Entity, state: string | StateHandle, isReplicated: boolean?)
    local nextState: StateHandle?
    if type(state) == "string" then
        if state ~= "" then
            nextState = getState(entity, state) or register(entity, state, isReplicated == true)
        end
    else
        nextState = state
        if nextState.Entity ~= entity or not nextState:Exists() then
            error(`[StateManager] State "{nextState.Name}" is not registered for {entity.Name}!`, 3)
        end
    end

    local currentState = getCurrent(entity)
    if currentState == nextState then return end
    if nextState and not nextState.Enabled and not isReplicated then
        error(`[StateManager] State "{nextState.Name}" is not enabled!`, 3)
    end

    if currentState then
        currentState.Exiting:Fire(nextState)
    end
    if nextState then
        nextState.Entering:Fire(currentState)
    end

    (entity :: any).State = if nextState then nextState.Name else ""
    events.Local.StateChanging:Fire(entity, currentState, nextState)
end

local function setStateEnabled(entity: Entity, name: string, enabled: boolean)
    local state = getState(entity, name)
    if not state then
        error(`[StateManager] State "{name}" does not exist on {entity.Name}!`, 3)
    end
    if state.Enabled == enabled then return end

    state.Enabled = enabled

    local binding = state:GetBinding()
    if binding then
        binding.Enabled = enabled
    end

    events.Local.StateToggled:Fire(entity, name, enabled)
end

local function setupBinding(entity: Entity, name: string, action: Entity, owned: boolean?): InputActionPlus
    local entry = assert(entries[entity], `[StateManager] Unable to find a state entry for {entity.Name}! Is it registered?`)
    local existing = entry.Bindings[name]
    if existing and existing.Entity == action then
        return existing.Input
    end

    local inputAction = assert(action.InputAction, `[StateManager] "{action.Name}" has no InputAction!`)
    local wrapper = setmetatable({
        Pressed = Signal.new() :: Signal.Signal<Entity>,
        Released = Signal.new() :: Signal.Signal<Entity>,
    }, { -- Stack overflow magic. No need to even pretend to understand it...
        __index = function(_, key: string)
            local member = (inputAction :: any)[key]
            if type(member) == "function" then
                return function(_, ...)
                    return (member :: (InputAction, ...any) -> ...any)(inputAction, ...)
                end
            end
            return member
        end,

        __newindex = inputAction,
    })
    local binding = (wrapper :: unknown) :: InputActionPlus

    removeBinding(entry, name)
    entry.Bindings[name] = {
        Entity = action,
        Input = binding,
        Owned = owned == true,
        -- Wraps InputAction's signals to a signal made by me so that
        -- I can take care of cleanup while the enduser uses them
        Pressed = action:On(Component.InputAction.Pressed, function(player)
            binding.Pressed:Fire(player)
        end),
        Released = action:On(Component.InputAction.Released, function(player)
            binding.Released:Fire(player)
        end),
    }
    events.Local.BindingsChanged:Fire(entity, name, binding, action)

    return binding
end

local function bindInput(entity: Entity, name: string, kind: InputActionKind, binding: InputBindingInit): InputActionPlus
    local state = assert(getState(entity, name), `[StateManager] Unable to find a state entry "{name}" for entity "{entity.Name}"! Is it registered?`)
    local isCrippled = getmetatable(state) ~= stateMetatable
    if not state:Exists() then
        error(`[StateManager] You cannot bind input to a state that does not exist!`)
    end

    local entry = entries[entity]
    local context = entry.InputContext
    if not context then
        context = World.Spawn({
            InputContext = { Enabled = true, Priority = 9999 },
            Parent = entity,
            Name = "StateManager",
        })
        entry.InputContext = context
    end

    local action = entry.Bindings[name] and entry.Bindings[name].Entity
    local newActionParams = {
        InputAction = { Enabled = state.Enabled, Kind = kind, Replicated = true },
        InputBinding = binding,
        Parent = context,
        Name = name,
    } :: SpawnInit

    if action then
        if isCrippled then
            print("client")
            -- no idea if this will actually work, but I'm begging and pleading
            action:Override(Component.InputAction, newActionParams.InputAction)
            action:Override(Component.InputBinding, newActionParams.InputBinding)
        else
            action:Set(newActionParams)
        end
        print("existed")
        return setupBinding(entity, name, action, true)
    else
        if isCrippled then
            error("[StateManager] Crippled states can only change existing actions! Set the binding in the server first, or disable server replication and upgrade to state with .new(crippledState)!", 3)
        end
        action = World.Spawn(newActionParams)
    end

    return setupBinding(entity, name, action, true)
end

local function denyCripples(state: StateHandle)
    if getmetatable(state) ~= stateMetatable or not state:Exists() then
        error("[StateManager] This state is crippled! Preform this action on the server first, or disable server replication and upgrade to state with .new(crippledState)!", 3)
    end
end

function stateMethods.Enter(self: State)
    denyCripples(self)
    setState(self.Entity, self)
end

function stateMethods.Bind(self: State, kind: InputActionKind, binding: InputBindingInit): InputActionPlus
    return bindInput(self.Entity, self.Name, kind, binding)
end

function stateMethods.Enable(self: State, enabled: boolean)
    denyCripples(self)
    setStateEnabled(self.Entity, self.Name, enabled)
end

local function getStatePath(entityOrState: Entity | StateHandle, name: string?): (Entity, string)
    if type(entityOrState) == "table" then
        return entityOrState.Entity, entityOrState.Name
    end
    if not name or name == "" then
        error("[StateManager] A state name is required", 3)
    end
    return entityOrState, name
end

local function newState(entityOrState: Entity | StateHandle, name: string?, activate: boolean?): State
    local entity, stateName = getStatePath(entityOrState, name)
    local state = (register(entity, stateName, false) :: unknown) :: State
    if activate then
        setState(entity, state)
    end
    return state
end

local function fromReplicated(entityOrState: Entity | StateHandle, name: string?): CrippledState
    local entity, stateName = getStatePath(entityOrState, name)
    return (register(entity, stateName, true) :: unknown) :: CrippledState
end

local function applyReplicated(entity: Entity, name: string, enabled: boolean, transition: boolean)
    if name ~= "" then
        local state = getState(entity, name) or register(entity, name, true)
        if getmetatable(state) == mirrorMetatable then
            setStateEnabled(entity, name, enabled)
        end
    end
    if transition then
        setState(entity, name, true)
    end
end

local function applyReplicatedBinding(entity: Entity, name: string, action: Entity)
    local state = getState(entity, name) or register(entity, name, true)
    if getmetatable(state) == mirrorMetatable then
        setupBinding(entity, name, action)
    end
end

local function getBindingEntity(entity: Entity, name: string): Entity?
    local entry = entries[entity]
    local binding = entry and entry.Bindings[name]
    return if binding and binding.Entity:IsAlive() then binding.Entity else nil
end

return {
    new = newState,
    fromReplicated = fromReplicated,
    Get = getState,
    GetCurrent = getCurrent,
    GetBindingEntity = getBindingEntity,
    Set = setState,
    SetStateEnabled = setStateEnabled,
    SetupBinding = setupBinding,
    BindInput = bindInput,
    ApplyReplicated = applyReplicated,
    ApplyReplicatedBinding = applyReplicatedBinding,
    Reset = resetState,
    Events = events,
}
