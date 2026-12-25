--!strict

World.DefineComponent("State", "", { Scope = "Client" })

local characterState = require("./Shared/state")
local events = characterState.Events
local net = events.Net

export type State = characterState.State
export type CrippledState = characterState.CrippledState
export type StateHandle = characterState.StateHandle

type Watch = {
    States: { [string]: true },
    Generation: number,
    Sent: boolean,
}

local entitySubscriptions: { [Entity]: Watch } = {}
local nextGeneration = 0

local function toServerEntity(entity: Entity): characterState.ServerEntity
    return (entity :: unknown) :: characterState.ServerEntity
end

--- Type checker shenanigans to "convert" a server entity back to a normal entity
local function toNormalEntity(entity: characterState.ServerEntity): Entity
    return (entity :: unknown) :: Entity
end

type StateMessage = {
    Entity: Entity?,
    StateName: string,
    Enabled: boolean,
    IsTransition: boolean,
    Generation: number,
}

type BindingMessage = {
    Entity: Entity?,
    StateName: string,
    Action: Entity?,
    Generation: number,
}

local subscribe = (net.Subscribe :: unknown) :: ServerMsg<{ Entity: Entity?, SubState: boolean, Generation: number }>
local updateState = (net.UpdateState :: unknown) :: ClientMsg<StateMessage>
local updateBindings = (net.UpdateBindings :: unknown) :: ClientMsg<BindingMessage>

local function stopWatching(entity: Entity, entitySubscription: Watch)
    entitySubscriptions[entity] = nil
    if entitySubscription.Sent and entity:IsAlive() then
        Net.Send(subscribe, { Entity = entity, SubState = false, Generation = entitySubscription.Generation })
    end
end

events.Local.StateReset:Connect(function(entity)
    local localEntity: Entity = toNormalEntity(entity)
    local entitySubscription = entitySubscriptions[localEntity]
    if entitySubscription then
        stopWatching(localEntity, entitySubscription)
    end
end)

Net.On(updateState, function(data: { Entity: Entity?, Generation: number, StateName: string, Enabled: boolean, IsTransition: boolean })
    local entity = data.Entity
    if not entity then return end

    local entitySubscription = entitySubscriptions[entity]
    if entitySubscription and entitySubscription.Generation == data.Generation then
        characterState.ApplyCrippled(toServerEntity(entity), data.StateName, data.Enabled, data.IsTransition)
    end
end)

Net.On(updateBindings, function(data: { Entity: Entity?, Action: Entity?, Generation: number, StateName: string })
    local entity, action = data.Entity, data.Action
    if not entity or not action then return end

    local entitySubscription = entitySubscriptions[entity]
    if entitySubscription and entitySubscription.Generation == data.Generation then
        characterState.ApplyCrippledBinding(toServerEntity(entity), data.StateName, toServerEntity(action))
    end
end)

--- This is a Server Entity that goes through buracracy to be accepted by the holy type checker
local function convertToServerEntity(entityOrState: Entity | StateHandle): characterState.ServerEntity | StateHandle
    if type(entityOrState) == "table" then
        return entityOrState
    end

    return toServerEntity(entityOrState)
end

local function onLocalState(state: State)
    local entity = toNormalEntity(state.Entity)
    local entitySubscription = entitySubscriptions[entity]

    if entitySubscription then
        entitySubscription.States[state.Name] = nil

        if next(entitySubscription.States) == nil then
            stopWatching(entity, entitySubscription)
        end
    end

end

local function onReplicatedState(state: CrippledState)
    local entity = toNormalEntity(state.Entity)
    local entitySubscription = entitySubscriptions[entity]

    if not entitySubscription then
        nextGeneration += 1
        entitySubscription = { States = {}, Generation = nextGeneration, Sent = false }
        entitySubscriptions[entity] = entitySubscription
    end

    local subscribed = entitySubscription.States[state.Name] == true
    entitySubscription.States[state.Name] = true

    if not subscribed or not entitySubscription.Sent then
        local sent = Net.Send(subscribe, { Entity = entity, SubState = true, Generation = entitySubscription.Generation })

        entitySubscription.Sent = entitySubscription.Sent or sent
        if not sent then
            warn(`[StateManager] Unable to Sync State with server for {entity.Name}!`)
        end
    end

end

local function overrideBinding(serverAction: characterState.ServerEntity, kind: InputActionKind, serverBinding: characterState.StateBindingInit)
    local action = toNormalEntity(serverAction)
    assert(action.InputBinding, "[StateManager] No input bindings were made on the server in this binding!")

    local input = assert(action.InputAction, "[StateManager] The provided entity does not have an InputAction component!")
    assert(input.Kind == kind, "[StateManager] Crippled States cannot change input kinds!")

    local binding = serverBinding :: InputBindingInit
    local fields = Component.InputBinding

    action:Override(fields.Inputs, binding.Inputs or {})
    action:Override(fields.Negative, binding.Negative or {})
    action:Override(fields.Up, binding.Up or {})
    action:Override(fields.Down, binding.Down or {})
    action:Override(fields.Left, binding.Left or {})
    action:Override(fields.Right, binding.Right or {})
    action:Override(fields.Stick, binding.Stick)
    action:Override(fields.UIButton, binding.UIButton)
    action:Override(fields.Keybind, binding.Keybind)

    return function()
        action:ClearOverride(fields.Inputs)
        action:ClearOverride(fields.Negative)
        action:ClearOverride(fields.Up)
        action:ClearOverride(fields.Down)
        action:ClearOverride(fields.Left)
        action:ClearOverride(fields.Right)
        action:ClearOverride(fields.Stick)
        action:ClearOverride(fields.UIButton)
        action:ClearOverride(fields.Keybind)
    end
end

characterState.ConfigureClient(onLocalState, onReplicatedState, overrideBinding)

return {
    fromReplicated = function(entityOrState: Entity | StateHandle, name: string?): CrippledState
        return characterState.fromReplicated(convertToServerEntity(entityOrState), name)
    end,
    new = function(entityOrState: Entity | StateHandle, name: string?, activate: boolean?): State
        return characterState.new(convertToServerEntity(entityOrState), name, activate)
    end,
    Set = function(entity: Entity, state: string | StateHandle, isReplicated: boolean?)
        characterState.Set(toServerEntity(entity), state, isReplicated)
    end,
    Get = function(entity: Entity, name: string)
        return characterState.Get(toServerEntity(entity), name)
    end,
    SetStateEnabled = function(entity: Entity, name: string, enabled: boolean)
        characterState.SetStateEnabled(toServerEntity(entity), name, enabled)
    end,
    Bind = function(entity: Entity, name: string, kind: InputActionKind, binding: InputBindingInit, scope: (string | StateHandle)?)
        return characterState.BindInput(toServerEntity(entity), name, kind, (binding :: unknown) :: characterState.StateBindingInit, scope)
    end,
    Reset = function(entity: Entity)
        characterState.Reset(toServerEntity(entity))
    end,
    Signals = {
        StateChanging = events.Local.StateChanging,
        BindingsChanged = events.Local.BindingsChanged,
        StateToggled = events.Local.StateToggled,
    },
}
