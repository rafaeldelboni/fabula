# combat/enemies.janet — the mobs: wave spawning (the game-hook wave
# director), find-path chase with separation steering, list/set GC,
# turret projectiles and the turret's line-of-sight shooting. Mob ids
# live in the world state (enemy-list + enemy-id-set); hp and stun
# frames live in fbl.ent/data.

(import fbl/draw :as fbl.draw)
(import fbl/ent :as fbl.ent)
(import fbl/nav :as fbl.nav)
(import fbl/phys :as fbl.phys)
(import combat/config :as cfg)
(import combat/state :as world)
(import combat/fight :as fight)
(import combat/util :as util)

# A navmesh point 5-10 units from (cx cz); fixed fallback otherwise.
(defn ring-spawn [cx cz]
  (var chosen nil)
  (var tries 24)
  (while (and (nil? chosen) (> tries 0))
    (-- tries)
    (when-let [candidate (fbl.nav/random-point)]
      (def distance (util/planar-distance candidate cx cz))
      (when (and (>= distance 5) (<= distance 10))
        (set chosen candidate))))
  (or chosen [(+ cx 7) 0 cz]))

(defn spawn-enemy!
  "One mob: a dynamic sphere whose speed jitters around the base so
  waves arrive spread out."
  [cx cz]
  (def spawn-point (ring-spawn cx cz))
  (def enemy-id
    (fbl.phys/body-add!
      {:origin :enemies :shape {:kind :sphere :size [0.55]}
       :pos [(spawn-point 0) 0.6 (spawn-point 2)]
       :mass 6 :restitution 0.1 :friction 0.5 :angular-damping 0.8}))
  (put (fbl.ent/data enemy-id) :hp cfg/enemy-max-hp)
  (array/push (world/state :enemy-list)
              @{:id enemy-id
                :path @[]
                :waypoint-index 0
                :repath-countdown 0
                :speed (+ 2.0 (* 1.2 (math/random)))})
  (put (world/state :enemy-id-set) enemy-id true))

(defn spawn-wave!
  "A wave sized by the wave number, spawned in a ring around the
  player."
  []
  (def player-pos
    (if-let [player-id (world/state :player-id)]
      (fbl.ent/get-pos player-id)
      [0 0 0]))
  (var to-spawn (+ 2 (max 1 (min (world/state :wave-number) 4))))
  (while (> to-spawn 0)
    (-- to-spawn)
    (spawn-enemy! (player-pos 0) (player-pos 2)))
  (print "combat: wave " (world/state :wave-number) " spawned"))

(defn run-wave-director!
  "The fbl.game/set-update! hook: arm the wave cooldown, and spawn the
  next wave when the field is clear."
  [tick]
  (def world-table world/state)
  (when (and (world-table :scene-active)
             (> (world-table :wave-cooldown) 0))
    (put world-table :wave-cooldown
         (- (world-table :wave-cooldown) (tick :delta))))
  (when (and (world-table :scene-active)
             (<= (world-table :wave-cooldown) 0)
             (empty? (world-table :enemy-list)))
    (put world-table :wave-number (+ 1 (world-table :wave-number)))
    (put world-table :wave-cooldown cfg/wave-idle-seconds)
    (spawn-wave!)))

(defn avoid-neighbors!
  "Separation steering: push away from neighbors in the poll sphere,
  weighted by how close they are."
  [enemy-id mob-pos walk-x walk-z]
  (var steer-x 0)
  (var steer-z 0)
  (each other (fbl.phys/overlap-sphere mob-pos cfg/mob-avoid-radius)
    (when (and (get (world/state :enemy-id-set) other)
               (not= other enemy-id))
      (def other-pos (fbl.ent/get-pos other))
      (def separation-x (- (mob-pos 0) (other-pos 0)))
      (def separation-z (- (mob-pos 2) (other-pos 2)))
      (def separation-length
        (math/sqrt (+ (* separation-x separation-x)
                      (* separation-z separation-z))))
      (when (> separation-length 0.001)
        (def weight (* cfg/mob-avoid-strength
                       (/ (- cfg/mob-avoid-radius separation-length)
                          cfg/mob-avoid-radius)))
        (set steer-x (+ steer-x (* weight (/ separation-x separation-length))))
        (set steer-z (+ steer-z (* weight (/ separation-z separation-length)))))))
  [(+ walk-x steer-x) (+ walk-z steer-z)])

(defn follow-path!
  "Walk the mob toward its next waypoint, preserving the falling
  component (set-velocity! writes all three axes)."
  [enemy]
  (def enemy-id (enemy :id))
  (def mob-pos (fbl.ent/get-pos enemy-id))
  (def path (enemy :path))
  (var waypoint-index (enemy :waypoint-index))
  (var walk-x 0)
  (var walk-z 0)
  (when (< waypoint-index (length path))
    (def waypoint (path waypoint-index))
    (def dx (- (waypoint 0) (mob-pos 0)))
    (def dz (- (waypoint 2) (mob-pos 2)))
    (def leg-length (math/sqrt (+ (* dx dx) (* dz dz))))
    (if (< leg-length 0.5)
      (put enemy :waypoint-index (+ waypoint-index 1))
      (do
        (set walk-x (* (or (enemy :speed) cfg/enemy-base-speed) (/ dx leg-length)))
        (set walk-z (* (or (enemy :speed) cfg/enemy-base-speed) (/ dz leg-length))))))
  # mobs give each other room (they still collide, but steering keeps
  # them from stacking into one point)
  (def [steered-x steered-z] (avoid-neighbors! enemy-id mob-pos walk-x walk-z))
  (def falling-velocity (get (fbl.phys/body-velocity enemy-id) 1))
  (fbl.phys/set-velocity! enemy-id [steered-x falling-velocity steered-z]))

(defn pursue-player!
  "Chase when the player is sensed (aggro is a sensor poll), idling
  with a damped horizontal drift otherwise; the stun window sits out
  knockback arcs instead of writing velocities over them."
  [enemy]
  (def enemy-id (enemy :id))
  (def enemy-data (fbl.ent/data enemy-id))
  (def stun-frames (or (enemy-data :stun) 0))
  (if (> stun-frames 0)
    (put enemy-data :stun (- stun-frames 1))
    (if (util/entity-sensed? (fbl.ent/get-pos enemy-id)
                             cfg/enemy-aggro-radius
                             (world/state :player-id))
      (do
        (put enemy :repath-countdown
             (- (or (enemy :repath-countdown) 0) 1))
        (when (<= (enemy :repath-countdown) 0)
          (put enemy :path
               (or (fbl.nav/find-path (fbl.ent/get-pos enemy-id)
                                      (fbl.ent/get-pos (world/state :player-id)))
                   @[]))
          (put enemy :waypoint-index 1)
          (put enemy :repath-countdown cfg/enemy-repath-frames))
        (follow-path! enemy))
      (do
        # idle: damp horizontal drift, keep the fall
        (def current-velocity (fbl.phys/body-velocity enemy-id))
        (fbl.phys/set-velocity! enemy-id [0 (current-velocity 1) 0])))))

(defn pursue-all! []
  (each enemy (world/state :enemy-list) (pursue-player! enemy)))

(defn enemies-gc!
  "Drop list entries and set keys of enemies that no longer exist —
  the attack code removes bodies mid-frame, so this runs right after
  it and before the step loop reads the list."
  []
  (def enemy-list (world/state :enemy-list))
  (var index (length enemy-list))
  (while (> index 0)
    (-- index)
    (def enemy (get enemy-list index))
    (def enemy-id (enemy :id))
    (when (or (nil? (get (world/state :enemy-id-set) enemy-id))
              (not (fbl.ent/alive? enemy-id)))
      (array/remove enemy-list index)))
  (util/scrub-dead-keys! (world/state :enemy-id-set)))

(defn step-projectiles! [dt]
  (def projectile-list (world/state :projectile-list))
  (var index (length projectile-list))
  (while (> index 0)
    (-- index)
    (def projectile-id (get projectile-list index))
    (def projectile-data (fbl.ent/data projectile-id))
    (def frames-left
      (- (or (projectile-data :frames-left) cfg/projectile-lifetime-frames) 1))
    (var expired (< frames-left 0))
    (put projectile-data :frames-left frames-left)
    (when (not expired)
      # the projectile itself is the sensor: proximity poll vs player
      (when (util/entity-sensed? (fbl.ent/get-pos projectile-id)
                                 cfg/projectile-blast-radius
                                 (world/state :player-id))
        (fight/hurt-player! cfg/projectile-damage)
        (set expired true)))
    (if expired
      (do (array/remove projectile-list index)
          (fbl.phys/body-remove! projectile-id))
      (fbl.draw/sphere! (fbl.ent/get-pos projectile-id) 0.2 cfg/color-shot))))

(defn step-turret! [dt]
  (def turret cfg/turret-position)
  (fbl.draw/line! [(turret 0) 1.4 (turret 2)] [(turret 0) 2.1 (turret 2)] cfg/color-barrel)
  (def world-table world/state)
  (when (> (world-table :turret-cooldown) 0)
    (put world-table :turret-cooldown
         (max 0 (- (world-table :turret-cooldown) dt))))
  (when (<= (world-table :turret-cooldown) 0)
    (put world-table :turret-cooldown cfg/turret-interval-seconds)
    (def player-pos (fbl.ent/get-pos (world-table :player-id)))
    (def aim-eye [(player-pos 0) (+ (player-pos 1) 0.5) (player-pos 2)])
    (def muzzle [(turret 0) 1.9 (turret 2)])
    (def aim-dx (- (aim-eye 0) (muzzle 0)))
    (def aim-dy (- (aim-eye 1) (muzzle 1)))
    (def aim-dz (- (aim-eye 2) (muzzle 2)))
    (def aim-distance
      (math/sqrt (+ (* aim-dx aim-dx) (* aim-dy aim-dy) (* aim-dz aim-dz))))
    (when (< aim-distance cfg/turret-range)
      # blocked when something stands between turret and player
      (def blocked
        (if-let [hit (fbl.phys/raycast muzzle aim-eye)]
          (< (hit :dist) (- aim-distance 0.4))
          false))
      (when (not blocked)
        (def projectile-id
          (fbl.phys/body-add!
            {:origin :projectiles :shape {:kind :sphere :size [0.2]}
             :pos muzzle :mass 1 :restitution 0.3}))
        (fbl.phys/set-velocity!
          projectile-id
          [(* cfg/turret-shot-speed (/ aim-dx aim-distance))
           (+ (* cfg/turret-shot-speed (/ aim-dy aim-distance)) 1.2)
           (* cfg/turret-shot-speed (/ aim-dz aim-distance))])
        (array/push (world/state :projectile-list) projectile-id)))))
