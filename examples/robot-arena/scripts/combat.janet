(import entities/player/animation :as animation)
(import planar :as planar)
(import fbl/ent :as fbl.ent)
(import fbl/phys :as fbl.phys)

(def- attack-range 1.30)
(def punch-half-height 1)
(def punch-alignment 0.66)

(defn- visible-enemy? [from enemy pos]
  (let [hit (fbl.phys/raycast from pos {:sensors false})]
    (= enemy (get hit :body))))

(defn punch!
  "Apply damage and knockback to enemies in reach."
  [state pos data config]
  (let [[fx fz] (data :facing)
        rays @[]]
    (each enemy (state :enemies)
      (let [enemy-data (fbl.ent/data enemy)
            target (fbl.ent/get-pos enemy)
            [dx dz] (planar/direction pos target)]
        (when
          (and
           (> (enemy-data :health) 0)
           (< (planar/distance pos target) (config :punch-reach))
           (< (math/abs (- (pos 1) (target 1))) punch-half-height)
           (> (+ (* dx fx) (* dz fz)) punch-alignment))
          (let [hit (fbl.phys/raycast pos target {:sensors false})
                connected (= enemy (get hit :body))]
            (array/push rays {:from pos :to (or (get hit :pos) target) :hit connected})
            (when connected
              (let [force (config :knockback)]
                (update enemy-data :health dec)
                (put enemy-data :stun 0.38)
                (put enemy-data :flash 0.28)
                (put enemy-data :windup nil)
                (fbl.phys/apply-impulse! enemy [(* dx force) 2 (* dz force)])
                (when (zero? (enemy-data :health))
                  (update state :score inc))))))))
    (put data :punch-rays rays)))

(defn can-strike?
  "Check enemy attack range and line of sight."
  [enemy pos target]
  (and (< (planar/distance pos target) attack-range)
       (< (math/abs (- (pos 1) (target 1))) 0.85)
       (visible-enemy? target enemy pos)))

(defn damage-player!
  "Apply enemy damage when the player's grace period has ended."
  [state]
  (let [data (fbl.ent/data (state :player))]
    (when (zero? (data :grace))
      (put data :grace 0.95)
      (update data :health dec)
      (if (zero? (data :health))
        (do (animation/start! data :die) (put state :result :lost))
        (animation/start! data :damage)))))
