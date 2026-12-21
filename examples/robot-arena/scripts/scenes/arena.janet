(import fbl/draw :as fbl.draw)
(import fbl/ent :as fbl.ent)
(import fbl/nav :as fbl.nav)
(import fbl/phys :as fbl.phys)
(import fbl/render :as fbl.render)

(def size 13)
(def blocker-size [1.25 0.85 1.25])
(def blockers [[-4 0.85 -2] [3 0.85 -3] [-3 0.85 4] [5 0.85 3]])
(def walls [{:pos [-13 0.4 0] :half [0.25 0.4 13]}
            {:pos [13 0.4 0] :half [0.25 0.4 13]}
            {:pos [0 0.4 -13] :half [13 0.4 0.25]}
            {:pos [0 0.4 13] :half [13 0.4 0.25]}])
(def spawns [[-8 0 -8] [0 0 -10] [8 0 -8] [-9 0 2] [9 0 2] [0 0 10]])
(def pad-pos [8 0.08 8])
(def pad-half [1.6 0.08 1.6])
(def pad-mesh-half 1.6)
(def pad-grid-n 8)

(var pad-id nil)
(var pad-mesh nil)
(var pad-tris nil)
(var pad-texture nil)
(var pad-time 0)
(var active-rig nil)

(defn pad
  "Return the shock pad sensor body id."
  []
  pad-id)

(defn- pad-grid
  "Build the pad surface grid: [flat verts tris uvs]."
  []
  (let [n (+ pad-grid-n 1)
        step (/ (* 2 pad-mesh-half) pad-grid-n)
        verts @[]
        uvs @[]
        tris @[]]
    (for iz 0 n
      (for ix 0 n
        (let [x (- (* ix step) pad-mesh-half)
              z (- (* iz step) pad-mesh-half)]
          (array/push verts x 0 z)
          (array/push uvs (/ ix pad-grid-n) (/ iz pad-grid-n)))))
    (for iz 0 pad-grid-n
      (for ix 0 pad-grid-n
        (let [a (+ (* iz n) ix)
              b (inc a)
              c (+ a n)
              d (inc c)]
          (array/push tris a c b b c d))))
    [verts tris uvs]))

(defn- pad-wave-verts [time]
  (let [n (+ pad-grid-n 1)
        step (/ (* 2 pad-mesh-half) pad-grid-n)
        verts @[]]
    (for iz 0 n
      (for ix 0 n
        (let [x (- (* ix step) pad-mesh-half)
              z (- (* iz step) pad-mesh-half)
              r (math/sqrt (+ (* x x) (* z z)))
              y (* 0.045 (math/sin (- (* r 4.0) (* time 5.0))))]
          (array/push verts x y z))))
    verts))

(defn- box-soup
  "Make a navmesh obstacle from a box collider."
  [[x y z] [hx hy hz]]
  (let [x0 (- x hx)
        x1 (+ x hx)
        y0 (- y hy)
        y1 (+ y hy)
        z0 (- z hz)
        z1 (+ z hz)]
    {:verts [x0 y0 z0  x1 y0 z0  x1 y0 z1  x0 y0 z1
             x0 y1 z0  x1 y1 z0  x1 y1 z1  x0 y1 z1]
     :tris [0 1 2  0 2 3  4 7 6  4 6 5  0 4 5  0 5 1
            1 5 6  1 6 2  2 6 7  2 7 3  3 7 4  3 4 0]}))

(defn- static-box! [pos half]
  (fbl.phys/body-add! {:origin :arena-world :shape {:kind :box :size half}
                       :pos pos :motion :static}))

(defn create!
  "Build the arena geometry, colliders, and navigation mesh."
  [radius]
  (let [edge (- size 0.25)
        soups @[
          {:verts [(- edge) 0 edge  edge 0 edge  edge 0 (- edge)  (- edge) 0 (- edge)]
           :tris [0 1 2  0 2 3]}]]
    (each pos blockers
      (array/push soups (box-soup pos blocker-size)))
    (fbl.nav/bake! soups {:radius radius})

    (static-box! [0 -0.5 0] [size 0.5 size])
    (each wall walls
      (static-box! (wall :pos) (wall :half)))
    (each pos blockers
      (static-box! pos blocker-size))

    (let [width (* 2 size)
          floor (fbl.render/gen-mesh! {:kind :cube :size [width 1 width]
                                       :texture "examples/robot-arena/assets/floor.png"}
                                      [0.30 0.45 0.50])
          block (fbl.render/gen-mesh! {:kind :cube :size (map |(* 2 $) blocker-size)
                                       :texture "examples/robot-arena/assets/pillar.png"}
                                      [0.50 0.65 0.72])
          batch (fbl.render/bake! (map |{:mesh block :pos $} blockers))
          wall-x (fbl.render/gen-mesh! {:kind :cube :size [0.5 0.8 26]} [0.18 0.25 0.29])
          wall-z (fbl.render/gen-mesh! {:kind :cube :size [26 0.8 0.5]} [0.18 0.25 0.29])]
      (fbl.ent/new! :arena-world {:mesh floor :pos [0 -0.5 0]})
      (fbl.ent/new! :arena-world {:mesh batch})
      (each wall walls
        (fbl.ent/new! :arena-world {:mesh (if (= ((wall :half) 0) 0.25) wall-x wall-z)
                                    :pos (wall :pos)}))
      (set pad-id (fbl.phys/body-add!
                    {:origin :arena-world :shape {:kind :box :size pad-half}
                     :pos pad-pos :motion :static :sensor true
                     :layer 3 :mask [0 3]}))
      (let [[verts tris uvs] (pad-grid)
            pad-image (fbl.render/gen-image!
                        {:kind :gradient-radial :size [32 32] :density 0.35
                         :inner [255 220 140 255] :outer [135 62 24 255]})
            pad-tex (fbl.render/image->texture! pad-image {:filter :bilinear :wrap :clamp})]
        (fbl.render/unload-image! pad-image)
        (set pad-tris tris)
        (set pad-texture pad-tex)
        (set pad-mesh (fbl.render/mesh-new! {:verts verts :tris tris :uvs uvs}))
        (set pad-time 0)
        (let [pad-entity (fbl.ent/new! :arena-world
                                       {:mesh pad-mesh
                                        :pos [(pad-pos 0) (+ (pad-pos 1) 0.14) (pad-pos 2)]})]
          (fbl.ent/set-material! pad-entity
                                 {:albedo-map pad-tex
                                  :tint [0.95 0.55 0.22]
                                  :emissive [0.35 0.16 0.04]})))
      (let [light (fbl.render/light-add! {:kind :directional :dir [0.5 0.9 -0.35]
                                          :color [1 0.93 0.81]
                                          :cast-shadows true})]
        (set active-rig {:light light :pad pad-id})
        active-rig))))

(defn update!
  "Animate the shock pad's runtime mesh surface."
  [dt]
  (when (and pad-mesh pad-tris)
    (set pad-time (+ pad-time dt))
    (fbl.render/mesh-update! pad-mesh {:verts (pad-wave-verts pad-time) :tris pad-tris})))

(defn destroy!
  "Release the arena geometry, shock pad, and light."
  [rig]
  (fbl.ent/remove-by-origin! :arena-world)
  (fbl.render/light-remove! (rig :light))
  (when pad-texture (fbl.render/unload-texture! pad-texture))
  (set pad-id nil)
  (set pad-mesh nil)
  (set pad-tris nil)
  (set pad-texture nil)
  (set pad-time 0)
  (set active-rig nil))
