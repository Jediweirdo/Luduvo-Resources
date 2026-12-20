--!strict

World.DefineComponent("State", "", { Scope = "Server" })

local characterState = require("./characterState")
local events = characterState.Events
local net = events.Net

export type State = characterState.State
export type CrippledState = characterState.CrippledState
type StateHandle = characterState.StateHandle

type Subscriptions = {
    Players: { [Entity]: number },
    Destroyed: Connection,
}

local subscriptions: { [Entity]: Subscriptions } = {}
local disconnects: { [Entity]: Connection } = {}

local function removeTarget(entity: Entity, entry: Subscriptions)
    subscriptions[entity] = nil
    entry.Destroyed:Disconnect()
end

local function sendState(player: Entity, entity: Entity, state: StateHandle?, generation: number)
    Net.SendTo(player, net.UpdateState, {
        Entity = entity,
        StateName = if state then state.Name else "",
        Enabled = if state then state.Enabled else true,
        IsTransition = true,
        Generation = generation,
    })
end

local function onSubscribe(player: Entity, data: { Entity: Entity?, SubState: boolean, Generation: number })
    local entity = data.Entity
    if not entity or not entity:IsAlive() then return end

    local entry = subscriptions[entity]
    if not data.SubState then
        if entry and entry.Players[player] == data.Generation then
            entry.Players[player] = nil
            if next(entry.Players) == nil then
                removeTarget(entity, entry)
            end
        end

        return
    end

    if not entry then
        entry = {
            Players = {},
            Destroyed = entity:Once(Entity.Destroyed, function()
                subscriptions[entity] = nil
            end),
        }
        subscriptions[entity] = entry
    end
    entry.Players[player] = data.Generation
    if not disconnects[player] then
        disconnects[player] = player:Once(Entity.Destroyed, function()
            disconnects[player] = nil
            for watched, subscription in subscriptions do
                subscription.Players[player] = nil
                if next(subscription.Players) == nil then
                    removeTarget(watched, subscription)
                end
            end
        end)
    end

    local state = characterState.GetCurrent(entity)
    sendState(player, entity, state, data.Generation)
    if state then
        local action = characterState.GetBindingEntity(entity, state.Name)
        if action then
            Net.SendTo(player, net.UpdateBindings, {
                Entity = entity, StateName = state.Name, Action = action, Generation = data.Generation,
            })
        end
    end
end

Net.On(net.Subscribe, onSubscribe)

events.Local.StateChanging:Connect(function(entity, _, nextState)
    local entry = subscriptions[entity]
    if not entry then return end

    for player, generation in entry.Players do
        sendState(player, entity, nextState, generation)
    end
end)

events.Local.BindingsChanged:Connect(function(entity, name, _, action)
    local entry = subscriptions[entity]
    if not entry then return end

    for player, generation in entry.Players do
        Net.SendTo(player, net.UpdateBindings, {
            Entity = entity, StateName = name, Action = action, Generation = generation,
        })
    end
end)

events.Local.StateToggled:Connect(function(entity, name, enabled)
    local entry = subscriptions[entity]
    if not entry then return end

    for player, generation in entry.Players do
        Net.SendTo(player, net.UpdateState, {
            Entity = entity, StateName = name, Enabled = enabled, IsTransition = false, Generation = generation,
        })
    end
end)

return {
    new = characterState.new,
    Set = characterState.Set,
    BindInputs = characterState.BindInput,
    Get = characterState.Get,
    SetStateEnabled = characterState.SetStateEnabled,
    Signals = {
        StateChanging = events.Local.StateChanging,
        BindingsChanged = events.Local.BindingsChanged,
        StateToggled = events.Local.StateToggled,
    },
}
