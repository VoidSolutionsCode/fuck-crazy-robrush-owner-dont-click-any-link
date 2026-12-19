local Init = require(script.Parent.Init)


return Init.new({
    evidenceCapacity = 256,
    evidenceCoalescing = {
        windowSeconds = 5,
        categories = { actions = true, combat = true, combat_effects = true },
    },

    characterMotion = {
        sampleInterval = 0.2,
        integrity = {
            maxSampleGap = 0.85,
            inversionSeconds = 1.5,
            invertedUpDot = -0.7,
            seatRecoverySeconds = 0.8,
            maxJumpRise = 16,
            jumpObservationSeconds = 0.5,
            insideSeconds = 0.6,
            maxReliablePingMs = 250,
        },
        probeDistance = 6,
        profile = {
            windowSeconds = 1.5,
            speed = 24,
            distanceTolerance = 8,
            maxSampleGap = 1.25,
            requiredWindows = 2,
            airSeconds = 4,
            flightObservationSeconds = 2.5,
            flightVerticalTolerance = 4,
            upDot = 0.35,
            orientationSeconds = 1.5,
        },
    },
    vehicleMotion = { sampleInterval = 0.12, maxSamples = 24, contactHold = 0.75 },
    combatEffects = {
        canDamage = function(_, target)
            return target.kind == "npc" and target.faction == "training_enemy"
        end,
    },
    weapons = {
        Training = { interval = 0.5, magazineSize = 12, range = 45, damage = 10, maxOriginDistance = 5 },
    },
})