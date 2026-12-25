World.DefineComponent("Seat2", {Occupant = Field.Entity})

Component.Seat2.Added:Connect(function(thing: Entity)
    local Seat2 = thing.Seat2
    thing:On(Component.Collider.Touched, function(hit: Entity)
        if Seat2.Occupant then return end

        hit = hit.Parent or hit
        local Character = hit.Character

        if not hit or not Character then return end

        if Character.State == "Seated" then return end
        Character:SetState("Seated")

        hit:MoveTo(
            thing.Position + thing.Rotation:Apply(
            Vector3.new(0, thing.Size.Y, 0))
        , thing.Rotation)
        hit.Weld = {Target = thing}

        Seat2.Occupant = hit

        hit:On(Component.Character.State.Changed, function()
            if Character.State ~= "Jumping" then return end

            hit:Remove(Component.Weld)
            Seat2.Occupant = nil
        end)
    end)
end)
