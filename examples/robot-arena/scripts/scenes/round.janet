(import entities/enemy :as enemy)
(import entities/enemy/visual :as enemy-visual)
(import entities/player :as player)
(import scenes/arena :as arena)
(import fbl/camera :as fbl.camera)
(import fbl/ent :as fbl.ent)
(import fbl/game :as fbl.game)
(import fbl/input :as fbl.input)
(import fbl/phys :as fbl.phys)

(defn create!
  "Spawn the player and enemies and set up the follow camera."
  [state]
  (let [enemy-meshes (enemy-visual/load!)]
    (player/create! state)
    (put state :enemies (map |(enemy/create! enemy-meshes $) arena/spawns))
    (put state :score 0)
    (put state :paused false)
    (fbl.game/set-time-scale! 1)
    (fbl.camera/set-mode! :follow {:target (state :player) :offset [0 9 10] :lerp 9})))

(defn destroy!
  "Release the round's entities."
  [state]
  (fbl.ent/remove-by-origin! :robot-arena)
  (fbl.game/set-time-scale! 1)
  (table/clear state))

(defn- pad-hit! [state enemy]
  (let [data (fbl.ent/data enemy)]
    (when (and (> (data :health) 0) (zero? (data :stun)))
      (update data :health dec)
      (put data :stun 0.45)
      (put data :flash 0.28)
      (put data :windup nil)
      (when (zero? (data :health))
        (update state :score inc)))))

(defn- process-pad! [state]
  (let [pad (arena/pad)]
    (each ev (fbl.phys/contact-events)
      (when (and pad (get ev :sensor) (= (get ev :type) :added))
        (let [a (get ev :a)
              b (get ev :b)]
          (each enemy (state :enemies)
            (when (or (= enemy a) (= enemy b))
              (pad-hit! state enemy))))))))

(defn update!
  "Run one round of gameplay or restart the round."
  [state dt config]
  (if (fbl.input/just-pressed? :restart)
    (do
      (destroy! state)
      (create! state))
    (when (not (state :paused))
      (player/update! state dt config)
      (let [target (fbl.ent/get-pos (state :player))]
        (when (= (state :score) (length arena/spawns)) (put state :result :won))
        (enemy/update! state target dt config)
        (process-pad! state)
        (arena/update! dt)))))
