--!strict

World.DefineComponent("State", "", { Scope = "Client" })

local characterState = require("./characterState")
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

Net.On(updateState, function(data)
    local entity = data.Entity
    if not entity then return end
    local entitySubscription = entitySubscriptions[entity]
    if entitySubscription and entitySubscription.Generation == data.Generation then
        characterState.ApplyReplicated(toServerEntity(entity), data.StateName, data.Enabled, data.IsTransition)
    end
end)

Net.On(updateBindings, function(data)
    local entity, action = data.Entity, data.Action
    if not entity or not action then return end

    local entitySubscription = entitySubscriptions[entity]
    if entitySubscription and entitySubscription.Generation == data.Generation then
        characterState.ApplyReplicatedBinding(toServerEntity(entity), data.StateName, toServerEntity(action))
    end
end)

--- This is a Server Entity that goes through buracracy to be accepted by the holy type checker
local function convertToServerEntity(entityOrState: Entity | StateHandle): characterState.ServerEntity | StateHandle
    if type(entityOrState) == "table" then
        return entityOrState
    end

    return toServerEntity(entityOrState)
end

local function new(entityOrState: Entity | StateHandle, name: string?, activate: boolean?): State
    local state = characterState.new(convertToServerEntity(entityOrState), name)
    local entity = toNormalEntity(state.Entity)
    local entitySubscription = entitySubscriptions[entity]

    if entitySubscription then
        entitySubscription.States[state.Name] = nil

        if next(entitySubscription.States) == nil then
            stopWatching(entity, entitySubscription)
        end
    end

    if activate then
        state:Enter()
    end

    return state
end

local function fromReplicated(entityOrState: Entity | StateHandle, name: string?): CrippledState
    local state = characterState.fromReplicated(convertToServerEntity(entityOrState), name)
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

    return state
end

World.PlayerListTeams = {
  Names = {"Team1", "Team2"}
  Ids = {1, 2},
  Colors = {
    Color.fromRGB(255, 0, 0), -- This is the color red
    Color.fromRGB(0, 0, 255) -- This is the color blue
  }
}

return {
    fromReplicated = fromReplicated,
    new = new,
    Set = function(entity: Entity, state: string | StateHandle, isReplicated: boolean?)
        characterState.Set(toServerEntity(entity), state, isReplicated)
    end,
    Get = function(entity: Entity, name: string)
        return characterState.Get(toServerEntity(entity), name)
    end,
    SetStateEnabled = function(entity: Entity, name: string, enabled: boolean)
        characterState.SetStateEnabled(toServerEntity(entity), name, enabled)
    end,
    Bind = function(entity: Entity, name: string, kind: InputActionKind, binding: InputBindingInit)
        return characterState.BindInput(toServerEntity(entity), name, kind, (binding :: unknown) :: characterState.StateBindingInit)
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
