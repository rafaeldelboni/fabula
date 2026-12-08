# combat/fight.janet — combat resolution and the player-side combat
# verbs: damage/knockback/death, the frontal punch (pointer-facing
# cone), the pointer beam, orb pickups, mob contact damage and the
# hazard-pad poll. Sensor/trigger polls ride fbl.phys/overlap-sphere.

(import fbl/camera :as fbl.camera)
(import fbl/ent :as fbl.ent)
(import fbl/input :as fbl.input)
(import fbl/phys :as fbl.phys)
(import fbl/scene :as fbl.scene)
(import combat/config :as cfg)
(import combat/state :as world)
(import combat/util :as util)

(defn damage-enemy!
  "One hit: hp in ent/data, impulse knockback + stun, death cleanup."
  [enemy-id damage knock-x knock-z]
  (def enemy-data (fbl.ent/data enemy-id))
  (put enemy-data :hp
       (max 0 (- (or (enemy-data :hp) cfg/enemy-max-hp) damage)))
  (def death-spot (fbl.ent/get-pos enemy-id))
  (if (<= (enemy-data :hp) 0)
    (do
      (put (world/state :enemy-id-set) enemy-id nil)
      (put world/state :kill-count (+ 1 (world/state :kill-count)))
      # every other kill drops a health orb where the enemy fell
      (when (= 0 (mod (world/state :kill-count) 2))
        (def orb-id
          (fbl.phys/body-add!
            {:origin :orbs :shape {:kind :sphere :size [0.25]}
             :pos [(death-spot 0) 0.3 (death-spot 2)] :motion :static}))
        (put (world/state :orb-id-set) orb-id true)
        (array/push (world/state :orb-list) orb-id))
      (fbl.phys/body-remove! enemy-id))
    (do
      # the impulse arc is physics's job (velocity writes would eat it),
      # so the mob sits out a stun window instead
      (fbl.phys/apply-impulse! enemy-id
                               [knock-x (* cfg/punch-knockback 0.5) knock-z])
      (put enemy-data :stun cfg/enemy-stun-frames))))

(defn hurt-player! [damage]
  (def player-id (world/state :player-id))
  (when (and player-id (world/state :scene-active))
    (def player-data (fbl.ent/data player-id))
    (def remaining-hp
      (max 0 (- (or (player-data :hp) cfg/player-max-hp) damage)))
    (put player-data :hp remaining-hp)
    (put world/state :hurt-flash 0.7)
    (when (= remaining-hp 0)
      (put world/state :scene-active false)
      (print "combat: player down — kills " (world/state :kill-count))
      (fbl.scene/switch! :gameover))))

(defn melee-punch!
  "The frontal punch: overlap poll around the chest, hits only what is
  in the pointer-facing cone (point blank always connects)."
  []
  (when (fbl.input/just-pressed? :punch)
    (def player-id (world/state :player-id))
    (def player-pos (fbl.ent/get-pos player-id))
    (def chest [(player-pos 0) (+ (player-pos 1) 0.3) (player-pos 2)])
    (def facing-x (math/sin (world/state :aim-yaw)))
    (def facing-z (math/cos (world/state :aim-yaw)))
    (each candidate (fbl.phys/overlap-sphere chest cfg/punch-radius)
      (when (get (world/state :enemy-id-set) candidate)
        (def enemy-pos (fbl.ent/get-pos candidate))
        (def distance
          (util/planar-distance enemy-pos (player-pos 0) (player-pos 2)))
        (def [knock-x knock-z]
          (util/unit-xz-direction (- (enemy-pos 0) (player-pos 0))
                                  (- (enemy-pos 2) (player-pos 2))
                                  distance))
        # point blank always connects; otherwise the facing cone decides
        (when (or (< distance cfg/punch-point-blank)
                  (>= (+ (* knock-x facing-x) (* knock-z facing-z))
                      cfg/melee-front-dot))
          (damage-enemy! candidate
                         cfg/punch-damage
                         (* cfg/punch-knockback knock-x)
                         (* cfg/punch-knockback knock-z)))))
    (put world/state :pulse-ring-frames cfg/punch-ring-frames)
    (put world/state :punch-pose-frames cfg/punch-pose-frames)))

(defn fire-beam!
  "The pointer beam: screen ray + world raycast; the first hit is the
  endpoint, and a landed enemy takes the damage with a knockback."
  []
  (when (fbl.input/just-pressed? :shoot)
    (def pointer-ray (fbl.camera/screen-ray))
    (def ray-origin (pointer-ray :pos))
    (def ray-direction (pointer-ray :dir))
    (def ray-end
      [(+ (ray-origin 0) (* (ray-direction 0) cfg/beam-range))
       (+ (ray-origin 1) (* (ray-direction 1) cfg/beam-range))
       (+ (ray-origin 2) (* (ray-direction 2) cfg/beam-range))])
    (var beam-end ray-end)
    (if-let [hit (fbl.phys/raycast ray-origin ray-end)]
      (do
        (set beam-end (hit :pos))
        (def struck-body (hit :body))
        (when (and struck-body (get (world/state :enemy-id-set) struck-body))
          (def struck-pos (fbl.ent/get-pos struck-body))
          (def [knock-x knock-z]
            (util/unit-xz-direction (- (struck-pos 0) (ray-origin 0))
                                    (- (struck-pos 2) (ray-origin 2))
                                    (util/planar-distance struck-pos
                                                          (ray-origin 0)
                                                          (ray-origin 2))))
          (damage-enemy! struck-body
                         cfg/beam-damage
                         (* cfg/punch-knockback knock-x)
                         (* cfg/punch-knockback knock-z))))
      nil)
    (array/clear (world/state :beam-start))
    (array/concat (world/state :beam-start) ray-origin)
    (array/clear (world/state :beam-end))
    (array/concat (world/state :beam-end) beam-end)
    (put world/state :beam-flash-frames cfg/beam-flash-frames)))

(defn collect-pickups!
  "Health orbs picked up inside the pickup radius (same sensor poll
  family: the player position is the trigger)."
  []
  (def player-id (world/state :player-id))
  (def player-pos (fbl.ent/get-pos player-id))
  (each candidate (fbl.phys/overlap-sphere player-pos cfg/pickup-radius)
    (when (get (world/state :orb-id-set) candidate)
      (def player-data (fbl.ent/data player-id))
      (put player-data :hp
           (min cfg/player-max-hp
                (+ (or (player-data :hp) 0) cfg/orb-heal)))
      (put (world/state :orb-id-set) candidate nil)
      (fbl.phys/body-remove! candidate))))

(defn orbs-gc!
  "Orbs list + set GC; pickups remove bodies mid-frame."
  []
  (util/filter-dead-ids! (world/state :orb-list) (world/state :orb-id-set))
  (util/scrub-dead-keys! (world/state :orb-id-set)))

(defn apply-contact-damage!
  "Mobs touching the player hurt them on a cooldown, with a shove away
  from the attacker."
  [dt]
  (def world-table world/state)
  (when (> (world-table :contact-cooldown) 0)
    (put world-table :contact-cooldown
         (max 0 (- (world-table :contact-cooldown) dt))))
  (when (<= (world-table :contact-cooldown) 0)
    (def player-id (world-table :player-id))
    (def player-pos (fbl.ent/get-pos player-id))
    (var closest-enemy nil)
    (var closest-distance 999)
    (each candidate (fbl.phys/overlap-sphere player-pos cfg/contact-radius)
      (when (get (world/state :enemy-id-set) candidate)
        (def enemy-pos (fbl.ent/get-pos candidate))
        (def distance
          (util/planar-distance enemy-pos (player-pos 0) (player-pos 2)))
        (when (< distance closest-distance)
          (set closest-distance distance)
          (set closest-enemy candidate))))
    (when closest-enemy
      (put world-table :contact-cooldown cfg/contact-cooldown-seconds)
      (hurt-player! cfg/contact-damage)
      (def attacker-pos (fbl.ent/get-pos closest-enemy))
      (def [shove-x shove-z]
        (util/unit-xz-direction (- (player-pos 0) (attacker-pos 0))
                                (- (player-pos 2) (attacker-pos 2))
                                closest-distance))
      (def player-velocity (fbl.phys/character-velocity player-id))
      (fbl.phys/character-set-velocity!
        player-id
        [(* 5 shove-x) (max (player-velocity 1) 1.5) (* 5 shove-z)]))))

(defn poll-hazard!
  "The hazard pad is a standing sensor: poll the pad center, tick the
  player's health while inside."
  [dt]
  (def pad cfg/hazard-pad-center)
  (def player-id (world/state :player-id))
  (when (util/entity-sensed? [(pad 0) 1.0 (pad 2)]
                             cfg/hazard-pad-radius
                             player-id)
    (def world-table world/state)
    (put world-table :hazard-timer (+ (world-table :hazard-timer) dt))
    (when (>= (world-table :hazard-timer) cfg/hazard-interval-seconds)
      (put world-table :hazard-timer 0)
      (hurt-player! cfg/hazard-damage))))
