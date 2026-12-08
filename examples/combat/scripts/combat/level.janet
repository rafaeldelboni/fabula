# combat/level.janet — building the arena: static bodies, the navmesh
# soup (which also feeds the bake), the floor mesh + baked pillar
# batch, the lights, and the player body asset. Only spawn functions
# live here; nothing runs at module load.

(import fbl/ent :as fbl.ent)
(import fbl/nav :as fbl.nav)
(import fbl/phys :as fbl.phys)
(import fbl/render :as fbl.render)
(import combat/config :as cfg)
(import combat/state :as world)

(defn soup-add-ground [soup]
  (def base-index (div (length (soup :verts)) 3))
  (each vertex [(- cfg/floor-half-width) 0 (- cfg/floor-half-length)
                (- cfg/floor-half-width) 0 cfg/floor-half-length
                cfg/floor-half-width 0 cfg/floor-half-length
                cfg/floor-half-width 0 (- cfg/floor-half-length)]
    (array/push (soup :verts) vertex))
  (each tri [base-index (+ base-index 1) (+ base-index 2)
             base-index (+ base-index 2) (+ base-index 3)]
    (array/push (soup :tris) tri)))

(defn soup-add-box [soup px py pz hx hy hz]
  (def base-index (div (length (soup :verts)) 3))
  (each corner [[(- px hx) (- py hy) (- pz hz)]
                [(+ px hx) (- py hy) (- pz hz)]
                [(+ px hx) (- py hy) (+ pz hz)]
                [(- px hx) (- py hy) (+ pz hz)]
                [(- px hx) (+ py hy) (- pz hz)]
                [(+ px hx) (+ py hy) (- pz hz)]
                [(+ px hx) (+ py hy) (+ pz hz)]
                [(- px hx) (+ py hy) (+ pz hz)]]
    (each vertex corner (array/push (soup :verts) vertex)))
  (each tri [4 5 6  4 6 7  0 1 5  0 5 4  2 3 7  2 7 6
             3 0 4  3 4 7  1 2 6  1 6 5]
    (array/push (soup :tris) (+ base-index tri))))

(defn load-player-body-asset
  "Load the robot glb (native path first, bundle-relative fallback)."
  []
  (var found nil)
  (each path ["assets/examples/robot.glb" "robot.glb"]
    (when (nil? found)
      (def load-fiber (fiber/new (fn [] (fbl.render/load-gltf path)) :ti))
      (def result (resume load-fiber))
      (when (= (fiber/status load-fiber) :dead) (set found result))))
  found)

(defn spawn-level! []
  # Static bodies: floor slab, walls, pillars.
  (fbl.phys/body-add!
    {:origin :level
     :shape {:kind :box :size [cfg/floor-half-width 0.5 cfg/floor-half-length]}
     :pos [0 -0.5 0] :motion :static :friction 0.6 :restitution 0})
  (each wall cfg/wall-list
    (fbl.phys/body-add!
      {:origin :level
       :shape {:kind :box :size [(wall 3) (wall 4) (wall 5)]}
       :pos [(wall 0) (wall 1) (wall 2)] :motion :static}))
  (each spot cfg/pillar-spots
    (fbl.phys/body-add!
      {:origin :level :shape {:kind :box :size cfg/pillar-half-extents}
       :pos [(spot 0) 1.5 (spot 1)] :motion :static}))
  # Pushable crates: dynamic bodies that collide, never baked into the
  # navmesh or the pillar batch.
  (each spot cfg/crate-spots
    (def crate-id
      (fbl.phys/body-add!
        {:origin :crates
         :shape {:kind :box
                 :size [cfg/crate-half-extent cfg/crate-half-extent cfg/crate-half-extent]}
         :pos [(spot 0) (spot 1) (spot 2)]
         :mass 5 :restitution 0.05 :friction 0.6 :angular-damping 0.8}))
    (array/push (world/state :crate-list) crate-id))
  # Turret: static cylinder; its line-of-sight ray lives in enemies.janet.
  (fbl.phys/body-add!
    {:origin :level
     :shape {:kind :cylinder :size [0.75 0.7]}
     :pos cfg/turret-position :motion :static})

  # One soup feeds the navmesh bake (floor + walls + pillars only).
  (def soup @{:verts @[] :tris @[]})
  (soup-add-ground soup)
  (each wall cfg/wall-list
    (soup-add-box soup (wall 0) (wall 1) (wall 2) (wall 3) (wall 4) (wall 5)))
  (each spot cfg/pillar-spots
    (soup-add-box soup (spot 0) 1.5 (spot 1)
                  (cfg/pillar-half-extents 0)
                  (cfg/pillar-half-extents 1)
                  (cfg/pillar-half-extents 2)))
  (fbl.nav/bake! [soup] {:radius 0.5})

  # Lit floor mesh + baked pillar batch (one draw call per material).
  (def floor-mesh
    (fbl.render/gen-mesh!
      {:kind :plane
       :size [(* 2 cfg/floor-half-width) (* 2 cfg/floor-half-length) 1 1]}
      [(/ (cfg/color-floor 0) 255) (/ (cfg/color-floor 1) 255) (/ (cfg/color-floor 2) 255)]))
  (fbl.ent/new! :level {:mesh floor-mesh :pos [0 0 0]})
  (def pillar-mesh-blue (fbl.render/gen-mesh! {:kind :cube :size [1 3 1]} [0.55 0.6 0.67]))
  (def pillar-mesh-sand (fbl.render/gen-mesh! {:kind :cube :size [1 3 1]} [0.72 0.6 0.45]))
  (def pillar-bake
    (fbl.render/bake!
      [{:mesh pillar-mesh-blue :pos [-6 1.5 5]}
       {:mesh pillar-mesh-sand :pos [6 1.5 5]}
       {:mesh pillar-mesh-blue :pos [-6 1.5 -5]}
       {:mesh pillar-mesh-sand :pos [6 1.5 -5]}]))
  (def bake-bounds (fbl.render/mesh-bounds pillar-bake))
  (if bake-bounds
    (print "combat: pillar bake y-bounds "
           (string/format "%.1f %.1f"
                          ((bake-bounds :min) 1) ((bake-bounds :max) 1)))
    (print "combat: pillar bake bounds unavailable"))
  (fbl.ent/new! :level {:mesh pillar-bake :pos [0 0 0]})

  # Lights: warm pulsing point over the arena + red spot on the hazard
  # pad. arena-destroy! removes both; restarts re-add them.
  (put world/state :point-light-id
       (fbl.render/light-add!
         {:kind :point :pos [0 7 0] :color [1 0.85 0.6]
          :intensity 0.6 :range 34}))
  (put world/state :spot-light-id
       (fbl.render/light-add!
         {:kind :spot :pos [-12 6 9] :dir [0 -1 0] :color [1 0.35 0.25]
          :intensity 1.2 :range 12 :inner-deg 18 :outer-deg 30}))

  # The player body asset: the pose surface drives a state machine
  # over the mesh entity that spawn-player! creates.
  (put world/state :robot-handle (load-player-body-asset))
  (when-let [handle (world/state :robot-handle)]
    (print "combat: robot nodes " (length (fbl.render/gltf-nodes handle))
           " anims " (fbl.render/anim-count handle))))
