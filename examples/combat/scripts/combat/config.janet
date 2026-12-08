# combat/config.janet — pure data: the arena layout, gameplay
# tunables, the robot clip indexes and the palette. No engine calls
# and no state: everything here reloads wholesale with the game. The
# animation indexes come from robot.glb's file order — the engine's
# load log prints the same list (Dance 0, Death 1, Idle 2, Jump 3, No
# 4, Punch 5, Running 6, Sitting 7, Standing 8, ThumbsUp 9, Walking
# 10, WalkJump 11, Wave 12, Yes 13); never re-derive from a truncated
# log.

# --- arena layout (x/z are the two horizontal coords of a spot) ---

(def floor-half-width 22)
(def floor-half-length 14)
(def wall-list
  [[0 0.7 -14.3 22.8 0.7 0.6]
   [0 0.7 14.3 22.8 0.7 0.6]
   [-22.3 0.7 0 0.6 0.7 14.8]
   [22.3 0.7 0 0.6 0.7 14.8]])
(def pillar-spots [[-6 5] [6 5] [-6 -5] [6 -5]])
(def pillar-half-extents [0.5 1.5 0.5])
(def crate-spots [[-3 0.35 -6] [4 0.35 -8]])
(def crate-half-extent 0.35)
(def turret-position [18 0.75 11])
(def hazard-pad-center [-12 0 9])
(def hazard-pad-radius 2.4)

# --- gameplay tunables ---

(def player-max-hp 100)
(def player-spawn [0 0.9 0])
(def walk-speed 5)
(def jump-speed 6.5)
(def camera-follow-offset [0 8 12])
(def camera-follow-lerp 5)

(def enemy-max-hp 120)
(def enemy-base-speed 2.6)
(def enemy-aggro-radius 12)
(def enemy-repath-frames 40)
(def enemy-stun-frames 40)

(def punch-radius 2.0)
(def punch-damage 60)
(def punch-knockback 14)
(def punch-ring-frames 16)
(def punch-pose-frames 26)  # hold the punch clip roughly a full swing
(def punch-point-blank 0.9)  # inside this range the punch always connects
(def melee-front-dot 0.2)  # facing-cone threshold (~+-78 degrees)
(def mob-avoid-radius 1.2)  # mobs keep this much space to each other
(def mob-avoid-strength 2.2)
(def beam-range 40)
(def beam-damage 40)
(def beam-flash-frames 8)
(def contact-radius 1.3)
(def contact-damage 7)
(def contact-cooldown-seconds 1.2)
(def hazard-interval-seconds 1.0)
(def hazard-damage 8)
(def pickup-radius 1.4)
(def orb-heal 25)
(def turret-range 12)
(def turret-interval-seconds 1.6)
(def turret-shot-speed 9)
(def projectile-lifetime-frames 240)
(def projectile-blast-radius 0.8)
(def projectile-damage 8)
(def wave-idle-seconds 3)

# --- robot clip indexes (see the header) + body fitting ---

(def anim-idle 2)
(def anim-jump 3)
(def anim-punch 5)
(def anim-walk 10)
(def anim-jump-frame-length 42)  # Robot_Jump = 43 frames; play one loop
# Poses advance in half-frame units per rendered frame (2 = one clip
# frame per rendered frame): the punch swing is double speed, the jump
# is half speed so its single loop spans the physical airtime (~1.33 s
# at the character's jump speed) instead of ending early.
(def pose-advance-walk 2)
(def pose-advance-punch 4)
(def pose-advance-jump 1)
(def punch-pose-frame-limit 50)  # punch clip = 51 frames, hold the last
(def robot-scale 0.75)
# capsule center -> feet (half-height + radius); the mesh origin is
# the robot's feet, so the entity y is this drop regardless of scale.
(def robot-feet-drop 0.8)

# --- palette [r g b] 0-255 ---

(def color-floor [38 120 62])
(def color-wall [70 70 78])
(def color-crate [230 126 34])
(def color-crate-wire [146 43 33])
(def color-turret [130 140 150])
(def color-barrel [90 90 100])
(def color-hazard [190 60 40])
(def color-hazard-wire [230 120 90])
(def color-orb [170 240 170])
(def color-shot [250 210 90])
(def color-beam [120 220 255])
(def color-pulse [240 240 120])
(def color-aim [200 200 200])
(def color-hud [35 45 55])
(def color-hurt [240 70 55])
(def color-healthy [46 204 113])
