World.DefineComponent("Health", {
    Max = 100,
    Current = 100,
})
World.DefineComponent("HealthChange", {
    Culprit = Field.Entity,
    Amount = 0,
    Attempted = 0,
    At = 0,
    Before = 0,
    Cause = Field.Optional("")
})

World.DefineComponent("Invincible", {To = Field.List(""), All = true}) -- Luduvo errors if you tried to make list fields optional, so...
World.DefineComponent("CanOverheal")
World.DefineComponent("NoHurtEffect") -- someone come up with a better name...

local metadata = {}

local function TakeDamage(victim: Entity, damage: number, culprit: Entity?, cause: string?)
    local health = victim.Health
    if not health then return end
    local applied = damage

    local immunity = victim.Invincible
    if damage > 0 and immunity and (immunity.All or (cause and table.find(immunity.To, cause))) then
        local causes = immunity.To
        if immunity.All or (cause and table.find(causes, cause)) then
            applied = 0
        end
    else
        metadata[victim] = { Culprit = culprit, Cause = cause, Attempt = damage}
    end

    local current = math.max(0, health.Current - applied)

    health.Current = current
    if applied == 0 then
        victim.HealthChange = {
            Culprit = culprit,
            Before = current,
            Amount = 0,
            Attempted = damage,
            At = os.clock(),
            Cause = cause
        }
    end
end

Component.Character.Added:Connect(function(character: Entity)
    local health = character:Add(Component.Health)
    local before = health.Current

    character:On(Component.Health.Changed, function()
        if not health then return end

        local state = character.Character
        local ourMetadata = metadata[character]

        if not character.CanOverheal then health.Current = math.min(health.Current, health.Max) end

        health.Current = math.max(0, health.Current)

        if health.Max <= 0 then error(`{character.Name}.Health: Max Health cannot be 0 or less. Remove Health instead`) end

        local change = before - health.Current

        character.HealthChange = {
            Culprit = ourMetadata.Culprit,
            Before = before,
            Amount = change,
            Attempted = ourMetadata.Attempt or change,
            At = os.clock(),
            Cause = ourMetadata.Cause
        }

        metadata[character] = nil -- TakeDamage's culprit

        before = health.Current

        if health.Current > 0 or not state then return end

        state:SetState("Dead")
    end)

    character:On(Component.Character.State.Changed, function()
        if character.Character.Changed ~= "Dead" then return end

        character.Health = 0
    end)
end)

return {
    TakeDamage = TakeDamage,
}
