--!strict
local NESTED_STATE_SYMBOL = '/'

local Signal = require("@luduvo/signal")
local StateComponent = assert(Component.Find("State")) :: Component<string>

export type ServerEntity = Entity
export type StateBindingInit = InputBindingInit
export type InputActionPlus = InputAction & {
    Pressed: Signal.Signal<Entity>,
    Released: Signal.Signal<Entity>,
    Scope: string,
}

export type StateHandle = {
    Entering: Signal.Signal<StateHandle?, StateHandle?>,
    Exiting: Signal.Signal<StateHandle?, StateHandle?>,
    read Exists: (self: StateHandle) -> boolean,
    read GetBinding: (self: StateHandle) -> InputActionPlus?,
    read Kill: (self: StateHandle) -> (),
    StateName: string,
    Path: { string },
    Parent: StateHandle?,
    Depth: number,
    Name: string,
    Entity: Entity,
    Enabled: boolean,
}

export type State = StateHandle & {
    read Enter: (self: State) -> (),
    read Bind: (self: State, kind: InputActionKind, binding: InputBindingInit, scope: (string | StateHandle)?) -> InputActionPlus,
    read Enable: (self: State, enabled: boolean) -> (),
    read new: (self: State, name: string, activate: boolean?) -> State,
}

export type CrippledState = StateHandle & {
    read Bind: (self: CrippledState, kind: InputActionKind?, binding: InputBindingInit?, scope: (string | StateHandle)?) -> InputActionPlus?,
    read new: (self: CrippledState, name: string) -> CrippledState,
}

local events = {
    Net = {
        Subscribe = Net.ToServer("Subscribe", {
            Entity = Field.Entity(), SubState = false, Generation = 0,
        }, { Reliable = true }),
        UpdateState = Net.ToClients("UpdateState", {
            Entity = Field.Entity(), StateName = '', Enabled = true, IsTransition = true, Generation = 0,
        }, { Reliable = true }),
        UpdateBindings = Net.ToClients("UpdateBindings", {
            Entity = Field.Entity(), StateName = '', Action = Field.Entity(), Generation = 0,
        }, { Reliable = true }),
    },
    Local = {
        StateChanging = Signal.new() :: Signal.Signal<Entity, StateHandle?, StateHandle?>,
        BindingsChanged = Signal.new() :: Signal.Signal<Entity, string, InputActionPlus, Entity>,
        StateToggled = Signal.new() :: Signal.Signal<Entity, string, boolean>,
        StateReset = Signal.new() :: Signal.Signal<Entity>,
    },
}

type BindingInfo = {
    Entity: Entity,
    Input: InputActionPlus,
    Pressed: Connection,
    Released: Connection,
    Owned: boolean,
    ClearOverride: (() -> ())?,
}

type TransitionQueueEntry = {
    State: StateHandle,
    IsCrippled: boolean,
}

type EntityStates = {
    States: { [string]: StateHandle },
    Bindings: { [string]: BindingInfo },
    TransitionQueue: { TransitionQueueEntry },
    InputContext: Entity?,
}


local entries: { [Entity]: EntityStates } = {}
local stateMethods = {}
local crippleMethods = {} -- cripple = a read only state (outside of bindings)
local stateMetatable = { __index = stateMethods }
local crippleMetatable = { __index = crippleMethods }
local overrideBinding: ((Entity, InputActionKind, InputBindingInit) -> (() -> ()))?
local onLocalState: ((State) -> ())?
local onReplicatedState: ((CrippledState) -> ())?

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
    if binding.ClearOverride and binding.Entity:IsAlive() then
        binding.ClearOverride()
    end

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
crippleMethods.Exists = exists
crippleMethods.GetBinding = getBinding

local function register(entity: Entity, name: string, crippled: boolean): StateHandle
    local entry = entries[entity]
    if not entry then
        local created: EntityStates = { States = {}, Bindings = {}, TransitionQueue = {}, InputContext = nil :: Entity? }
        entries[entity] = created
        entry = created
        entity:Add(StateComponent)
    end

    local state = entry.States[name]
    local metatable = if crippled then crippleMetatable else stateMetatable

    if state then -- upgrades/downgrades a state to and from being crippled
        if getmetatable(state) ~= metatable then
            removeBinding(entry, name)
            setmetatable(state, metatable)
        end
        return state
    end

    local path = name:split(NESTED_STATE_SYMBOL)
    local parentName = table.concat(path, NESTED_STATE_SYMBOL, 1, #path - 1)

    state = setmetatable({
        StateName = path[#path],
        Name = name,
        Entity = entity,
        Enabled = true,
        Path = path,
        Depth = #path,
        Parent = if #path > 1 then getState(entity, parentName) or register(entity, parentName, crippled) else nil,
        Entering = Signal.new() :: Signal.Signal<StateHandle?>,
        Exiting = Signal.new() :: Signal.Signal<StateHandle?>,
    }, metatable) :: StateHandle
    entry.States[name] = state

    return state
end

local function setState(entity: Entity, state: string | StateHandle, isCrippled: boolean?)
    local nextState: StateHandle?
    local nextStatePath: { string } = {}

    if type(state) == "string" then
        if state ~= '' then
            nextState = getState(entity, state) or register(entity, state, isCrippled == true)

            nextStatePath = state:split(NESTED_STATE_SYMBOL)
        end
    else
        nextState = state
        if nextState.Entity ~= entity or not nextState:Exists() then
            error(`[StateManager] State "{nextState.Name}" is not registered for {entity.Name}!`, 3)
        end

        nextStatePath = nextState.Path
    end

    local startingState = getCurrent(entity)
    local startingStatePath: { string } = if startingState then startingState.Path else {}
    if startingState == nextState then return end

    if nextState and not nextState.Enabled and not isCrippled then
        error(`[StateManager] State "{nextState.Name}" is not enabled!`, 3)
    end
    local smallestPathLength = math.min(#startingStatePath, #nextStatePath)
    local lastCommonState: StateHandle?

    for i = 1, smallestPathLength do
        if startingStatePath[i] ~= nextStatePath[i] then break end

        lastCommonState = getState(entity, table.concat(startingStatePath, NESTED_STATE_SYMBOL, 1, i))
    end

    local currentState = startingState
    while currentState and currentState ~= lastCommonState do
        currentState.Exiting:Fire(nextState, lastCommonState)

        local binding = currentState:GetBinding()
        if binding and not (nextState and nextState.Name:find(binding.Scope)) then
            binding.Enabled = false
        end

        currentState = currentState.Parent
    end

    local function sendEntering(state: StateHandle?)
        if not state then return end

        if state ~= lastCommonState then sendEntering(state.Parent) end

        state.Entering:Fire(startingState, lastCommonState)

        local binding = state:GetBinding()
        if binding and nextState and nextState.Name:find(binding.Scope) then binding.Enabled = state.Enabled end -- disabled states should stay disabled
    end
    sendEntering(nextState)

    entity.State = if nextState then nextState.Name else '' -- more broken typecheck
    events.Local.StateChanging:Fire(entity, startingState, nextState)
end

local function queueStateChange(entity: Entity, state: string | StateHandle, isCrippled: boolean?)
    local entry = entries[entity]
    local queuedState: StateHandle
    if not entry then error(`[StateManager] No entry found for {entity.Name}!`, 3) end

    if type(state) == 'string' then
        queuedState = assert(getState(entity, state), `[StateManager] State "{state}" does not exist on {entity.Name}!`)
    else
        queuedState = state
    end

    table.insert(entry.TransitionQueue, { State = queuedState, IsCrippled = isCrippled == true })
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

local function setupBinding(entity: Entity, name: string, action: Entity, owned: boolean?, scope: string?): InputActionPlus
    local entry = assert(entries[entity], `[StateManager] Unable to find a state entry for {entity.Name}! Is it registered?`)
    local existing = entry.Bindings[name]
    if existing and existing.Entity == action then
        if scope ~= nil then
            existing.Input.Scope = scope
        end
        return existing.Input
    end

    local inputAction = assert(action.InputAction, `[StateManager] "{action.Name}" has no InputAction!`)
    local wrapper = setmetatable({
        Pressed = Signal.new() :: Signal.Signal<Entity>,
        Released = Signal.new() :: Signal.Signal<Entity>,
        Scope = scope or "", -- Keep this key on the wrapper even without a scope.
    }, {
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
    local binding = wrapper :: InputActionPlus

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

local function bindInput(entity: Entity, name: string, kind: InputActionKind, binding: InputBindingInit, scope: (string | StateHandle)?): InputActionPlus
    local state = assert(getState(entity, name), `[StateManager] Unable to find a state entry "{name}" for entity "{entity.Name}"! Is it registered?`)

    local isCrippled = getmetatable(state) ~= stateMetatable
    if not state:Exists() then
        error(`[StateManager] You cannot bind input to a state that does not exist!`)
    end

    local entry = entries[entity]
    local scopePath = if typeof(scope) == "string" or scope == nil then scope else scope.Name
    local existing = entry.Bindings[name]

    if isCrippled then
        local override = assert(overrideBinding, "[StateManager] Cannot override a replicated input action on the server!")

        assert(existing and existing.Entity:IsAlive(), "[StateManager] Wait for the replicated input action before rebinding.")
        existing.ClearOverride = override(existing.Entity, kind, binding)

        if scopePath ~= nil then existing.Input.Scope = scopePath end
        events.Local.BindingsChanged:Fire(entity, name, existing.Input, existing.Entity)

        return existing.Input
    end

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
        action:Set(newActionParams)

        return setupBinding(entity, name, action, true, scopePath)
    else
        action = World.Spawn(newActionParams) -- reason 999999 why luau type checker pmo
    end

    return setupBinding(entity, name, action, true, scopePath)
end

function crippleMethods.Bind(self: CrippledState, kind: InputActionKind?, binding: InputBindingInit?, scope: (string | StateHandle)?): InputActionPlus?
    if kind == nil and binding == nil then return getBinding(self) end
    return bindInput(self.Entity, self.Name, assert(kind, "Expected an input action kind"), assert(binding, "Expected an input binding"), scope)
end

local function denyCripples(state: StateHandle)
    if getmetatable(state) ~= stateMetatable or not state:Exists() then
        error("[StateManager] This state is crippled! Preform this action on the server first, or disable server replication and upgrade to state with .new(crippledState)!", 3)
    end
end

function stateMethods.Enter(self: State)
    denyCripples(self)
    queueStateChange(self.Entity, self)
end

function stateMethods.Bind(self: State, kind: InputActionKind, binding: InputBindingInit, scope: (string | StateHandle)?): InputActionPlus
    return bindInput(self.Entity, self.Name, kind, binding, scope)
end

function stateMethods.Enable(self: State, enabled: boolean)
    denyCripples(self)
    setStateEnabled(self.Entity, self.Name, enabled)
end

local function getStatePath(entityOrState: Entity | StateHandle, name: string?): (Entity, string)
    if type(entityOrState) == "table" then
        return entityOrState.Entity, entityOrState.Name
    end
    if not name or name == '' then
        error("[StateManager] A state name is required", 3)
    end
    return entityOrState, name
end

local function newState(entityOrState: Entity | StateHandle, name: string?, activate: boolean?): State
    local entity, stateName = getStatePath(entityOrState, name)
    local state = register(entity, stateName, false) :: State
    if onLocalState then onLocalState(state) end
    if activate then
        setState(entity, state)
    end
    return state
end

local function fromCrippled(entityOrState: Entity | StateHandle, name: string?): CrippledState
    local entity, stateName = getStatePath(entityOrState, name)
    local state = register(entity, stateName, true) :: CrippledState
    if onReplicatedState then onReplicatedState(state) end
    return state
end

local function childPath(parent: StateHandle, name: string): string
    assert(parent:Exists(), "[StateManager] Cannot create a child of an unregistered state.")
    assert(#name > 0 and not name:find(NESTED_STATE_SYMBOL, 1, true), "[StateManager] Expected a single child state name.")
    return parent.Name .. NESTED_STATE_SYMBOL .. name
end

function stateMethods.new(self: State, name: string, activate: boolean?): State
    return newState(self.Entity, childPath(self, name), activate)
end

function crippleMethods.new(self: CrippledState, name: string): CrippledState
    return fromCrippled(self.Entity, childPath(self, name))
end

local function applyCrippled(entity: Entity, name: string, enabled: boolean, transition: boolean)
    if name ~= '' then
        local state = getState(entity, name) or register(entity, name, true)
        if getmetatable(state) == crippleMetatable then
            setStateEnabled(entity, name, enabled)
        end
    end
    if transition then
        setState(entity, name, true)
    end
end

local function applyCrippledBinding(entity: Entity, name: string, action: Entity)
    local state = getState(entity, name) or register(entity, name, true)
    if getmetatable(state) == crippleMetatable then
        setupBinding(entity, name, action)
    end
end

local function getBindingEntities(entity: Entity): { [string]: Entity }
    local entry = entries[entity]
    local actions = {}
    if entry then
        for name, binding in entry.Bindings do
            if binding.Entity:IsAlive() then actions[name] = binding.Entity end
        end
    end
    return actions
end

-- not entirely sure if a world query was the right choice for this, but it is the choice I made :p
World.Query(Component.State):System("ProcessStateQueue", function(query: Query1)
    for entity, stateName in query do
        local entry = entries[entity]
        if not entry then
            register(entity, stateName, false)
            entry = assert(entries[entity], `[StateManager] Unable to register a state for entity "{tostring(entity)}"!`)
        end

        while next(entry.TransitionQueue) do
            local item = entry.TransitionQueue[1]

            if item.State:Exists() and item.State.Enabled then
                setState(entity, item.State, item.IsCrippled)
            end

            table.remove(entry.TransitionQueue, 1)
        end
    end
end)

return {
    -- shared
    new = newState,
    Get = getState,
    GetCurrent = getCurrent,
    Set = queueStateChange,
    SetStateEnabled = setStateEnabled,
    Events = events,
    BindInput = bindInput,
    -- for the clients
    fromReplicated = fromCrippled,
    ConfigureClient = function(createdLocal: (State) -> (), createdReplicated: (CrippledState) -> (), rebind: (Entity, InputActionKind, InputBindingInit) -> (() -> ()))
        onLocalState = createdLocal
        onReplicatedState = createdReplicated
        overrideBinding = rebind
    end,
    ApplyCrippled = applyCrippled,
    ApplyCrippledBinding = applyCrippledBinding,
    Reset = resetState,
    -- for the server
    GetBindingEntities = getBindingEntities
}
