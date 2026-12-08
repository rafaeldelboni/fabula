# combat/state.janet — the shared mutable component map. Every game
# module reads and writes this one table instead of module-level vars;
# reloads drop game modules and the fresh arena re-creates the run, so
# the bag resets per session exactly like the old single-file vars did.

(def state
  @{# -- player --
    :player-id nil
    :robot-handle nil
    :player-mesh nil
    :player-grounded false
    :player-moving false
    # -- camera / aim --
    :camera-first-person false
    :walk-yaw 0  # facing from the last movement (first-person camera)
    :aim-yaw 0  # facing from the pointer; drives the body and the punch
    :aim-marker [0 0]
    :aim-on-ground false
    # -- combat timers --
    :contact-cooldown 0
    :hazard-timer 0
    :hurt-flash 0
    :pulse-ring-frames 0
    :punch-pose-frames 0
    # -- beam --
    :beam-flash-frames 0
    :beam-start @[0 0 0]
    :beam-end @[0 0 0]
    # -- run stats --
    :scene-active false
    :hud-paused false
    :kill-count 0
    :wave-number 0
    :wave-cooldown 0
    # -- player body animation --
    :player-anim-index 0
    :player-pose-accumulator 0
    :player-anim-frame 0
    # -- turret / lights --
    :turret-cooldown 1
    :light-phase 0
    :point-light-id nil
    :spot-light-id nil
    # -- entity bookkeeping (see scripting.md "Entity lists") --
    :enemy-list @[]
    :enemy-id-set @{}
    :orb-list @[]
    :orb-id-set @{}
    :projectile-list @[]
    :crate-list @[]})
