# combat/draw.janet — the scene overlay drawing: arena furniture,
# tumbling crates, mob spheres tinted by hp, orbs, the hurt ring, the
# punch ring, the beam flash and the pointer aim marker. Entities that
# carry a :mesh are drawn by the engine; everything here is script
# drawn through fbl.draw each frame.

(import fbl/draw :as fbl.draw)
(import fbl/ent :as fbl.ent)
(import fbl/game :as fbl.game)
(import fbl/phys :as fbl.phys)
(import combat/config :as cfg)
(import combat/state :as world)
(import combat/util :as util)

(defn enemy-health-color [enemy-id]
  (def hp (or (get (fbl.ent/data enemy-id) :hp) cfg/enemy-max-hp))
  (util/mix-colors cfg/color-hurt cfg/color-healthy
                   (/ hp cfg/enemy-max-hp)))

(defn draw-scene! []
  (def world-table world/state)
  (fbl.draw/grid! 24 2)
  # hazard pad: red disc + ring
  (def pad cfg/hazard-pad-center)
  (fbl.draw/plane! [(pad 0) 0.03 (pad 2)]
                   [cfg/hazard-pad-radius cfg/hazard-pad-radius]
                   cfg/color-hazard)
  (fbl.draw/sphere-wires! [(pad 0) 0.05 (pad 2)]
                          cfg/hazard-pad-radius cfg/color-hazard-wire)
  (each wall cfg/wall-list
    (fbl.draw/cube-wires! [(wall 0) (wall 1) (wall 2)]
                          [(wall 3) (wall 4) (wall 5)] cfg/color-wall))
  # crates tumble with their body rotation
  (each crate-id (world-table :crate-list)
    (def crate-pos (fbl.phys/body-pos crate-id))
    (def crate-rot (fbl.phys/body-rot crate-id))
    (fbl.draw/cube! crate-pos
                    [cfg/crate-half-extent cfg/crate-half-extent cfg/crate-half-extent]
                    cfg/color-crate crate-rot)
    (fbl.draw/cube-wires! crate-pos
                          [cfg/crate-half-extent cfg/crate-half-extent cfg/crate-half-extent]
                          cfg/color-crate-wire crate-rot))
  (fbl.draw/cylinder! cfg/turret-position 0.75 0.7 cfg/color-turret)
  # mobs: spheres tinted by hp with the remaining path polyline behind
  (each enemy (world-table :enemy-list)
    (def enemy-id (enemy :id))
    (def enemy-pos (fbl.ent/get-pos enemy-id))
    (fbl.draw/sphere! enemy-pos 0.55 (enemy-health-color enemy-id))
    (def path (enemy :path))
    (var path-index (enemy :waypoint-index))
    (while (< (+ path-index 1) (length path))
      (fbl.draw/line! (path path-index) (path (+ path-index 1))
                      (enemy-health-color enemy-id))
      (++ path-index)))
  # orbs pulse with the frame counter
  (each orb-id (world-table :orb-list)
    (def orb-pos (fbl.phys/body-pos orb-id))
    (fbl.draw/sphere! orb-pos
                      (+ 0.25 (* 0.06 (math/sin (/ (fbl.game/frame) 8))))
                      cfg/color-orb))
  # the mesh entity IS the player body; a red ring flashes on hits
  (when (and (world-table :player-id) (> (world-table :hurt-flash) 0))
    (def player-pos (fbl.ent/get-pos (world-table :player-id)))
    (fbl.draw/sphere-wires! player-pos 0.9 cfg/color-hurt))
  # the punch ring expands from the player
  (when (and (world-table :player-id)
             (> (world-table :pulse-ring-frames) 0))
    (def player-pos (fbl.ent/get-pos (world-table :player-id)))
    (def ring-progress (/ (world-table :pulse-ring-frames)
                          cfg/punch-ring-frames))
    (fbl.draw/sphere-wires!
      player-pos
      (+ 0.4 (* cfg/punch-radius (- 1 ring-progress)))
      cfg/color-pulse))
  (when (> (world-table :beam-flash-frames) 0)
    (fbl.draw/line! (world-table :beam-start) (world-table :beam-end)
                    cfg/color-beam)
    (fbl.draw/sphere! (world-table :beam-end) 0.25 cfg/color-beam))
  # pointer aim marker on the ground
  (when (world-table :aim-on-ground)
    (def marker (world-table :aim-marker))
    (fbl.draw/sphere-wires! [(marker 0) 0.05 (marker 1)]
                            0.35 cfg/color-aim)))
