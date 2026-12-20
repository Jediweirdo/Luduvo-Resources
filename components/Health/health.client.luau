local EASE_SECONDS = 0.2

local HURT_FRACTION = 5 / 100
local HURT_SECONDS = 1.5
local SHOWN_SIZE = UIVector.fromScale(1, 1)
local SHOWN_POSITION = UIVector.fromScale(0, 0)
local BLOWN_SIZE = UIVector.fromScale(2.5, 2.5)
local BLOWN_POSITION = UIVector.fromScale(-0.75, -0.75)

World.DefineComponent("NoHurtEffect") -- someone come up with a better name...
-- Luduvo bug is making component tags not replicate right on the client so I have to put it in both places

local hurtEffect = Prefabs.Spawn("ImageLabel", {
    Image = {
        Image = "72057594037932703"
    },
    Box = {
        Size = SHOWN_SIZE,
        Position = SHOWN_POSITION
    },
    UIHidden = true,
    Parent = self
})

local healthBar = self:Add(Component.ProgressBar)

local progressTween: Tween? = nil
local targetFraction: number? = nil

local function setProgress(fraction: number, snap: boolean?)
    if not snap and fraction == targetFraction then return end
    targetFraction = fraction

    if snap then
        if progressTween and progressTween:IsValid() then
            progressTween:Kill()
        end

        progressTween = nil
        healthBar.Progress = fraction
    else
        progressTween = Tween.Play(self, Component.ProgressBar.Progress, fraction, EASE_SECONDS, {
            Transition = "Cubic",
            Ease = "Out",
        })
    end
end

local function bindAvatar()
    local myself: Entity = Players.Local.Avatar

    if not myself then
        self.UIHidden = true
        setProgress(0, true)
        return
    end

    local health

    myself:On(Component.Health.Changed, function()
        health = myself.Health
    	self.UIHidden = not health or health.Max <= 0

        if not health then return end

    	local fraction = math.clamp(health.Current / health.Max, 0, 1) or 0

    	setProgress(fraction, fraction == 0)
    end)

    myself:On(Component.HealthChange.Changed, function()
        if not health and health.Max < 0 or not myself.HealthChange then return end

        if myself.HealthChange.Amount / health.Max <= HURT_FRACTION then return end
        if myself.NoHurtEffect then return end

        local hurtTransform = hurtEffect.Box
        hurtTransform.Position = SHOWN_POSITION
        hurtTransform.Size = SHOWN_SIZE

        hurtEffect.UIHidden = false
        local hurtAnim: Tween = Tween.Create(hurtEffect, HURT_SECONDS, {Transition = "Quad", Ease = "In"})
        :To(Component.Box.Position, BLOWN_POSITION):To(Component.Box.Size, BLOWN_SIZE):Play()

        hurtAnim.Finished:Connect(function(reason)
            if reason == "Completed" then hurtEffect.UIHidden = true end
        end)
    end)
end


Players.Local:On(Component.Avatar.Changed, bindAvatar)

bindAvatar()
