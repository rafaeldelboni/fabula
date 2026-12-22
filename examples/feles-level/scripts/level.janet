(import fbl/ent :as fbl.ent)
(import fbl/nav :as fbl.nav)
(import fbl/phys :as fbl.phys)
(import fbl/render :as fbl.render)

(def- origin :feles-level)
(def radius 0.38)
(def half-height 0.42)
(def- character-center (+ half-height radius))
(def- room-shadow-strength 0.35)
(def- shadow-handoff-width 6)

(defn- transform-point [m [x y z]]
  [(+ (* (m 0) x) (* (m 4) y) (* (m 8) z) (m 12))
   (+ (* (m 1) x) (* (m 5) y) (* (m 9) z) (m 13))
   (+ (* (m 2) x) (* (m 6) y) (* (m 10) z) (m 14))])

(defn- box-props [node]
  (let [[lo hi] (node :bounds)
        center (map (fn [a b] (* 0.5 (+ a b))) lo hi)
        size (map (fn [a b s] (* 0.5 (- b a) (math/abs s))) lo hi (node :world-scale))]
    {:origin origin :motion :static
     :pos (transform-point (node :world-matrix) center)
     :rot (node :world-rot)
     :shape {:kind :box :size size}}))

(defn- trimesh-props [node]
  {:origin origin :motion :static :shape {:kind :mesh :mesh (node :mesh)}})

(def- colliders {["static" "box"] box-props
                 ["static" "trimesh"] trimesh-props})

(defn- light! [node]
  (let [light (node :light)
        m (node :world-matrix)
        kind (keyword (light :type))
        spot (light :spot)
        pos (node :world-pos)
        deg (/ 180 math/pi)
        intensity (or (light :intensity) 1)
        dir (if (= kind :directional) [(m 8) (m 9) (m 10)]
              [(- (m 8)) (- (m 9)) (- (m 10))])
        id (fbl.render/light-add!
             {:kind kind :pos pos :dir dir :color (or (light :color) [1 1 1])
              :intensity (if (= kind :directional) intensity (/ intensity 18))
              :range (or (light :range) 25)
              :inner-deg (* deg (get spot :innerConeAngle 0))
              :outer-deg (* deg (get spot :outerConeAngle (/ math/pi 4)))
              :shadow-bias 0.0001})]
    {:id id :kind kind :pos pos :name (node :name)}))

(defn update-shadow! [state [x y z]]
  (var nearest nil)
  (var distance math/inf)
  (var next-distance math/inf)
  (each light (state :lights)
    (when (= :spot (light :kind))
      (let [[lx ly lz] (light :pos)
            dx (- lx x)
            dy (- ly y)
            dz (- lz z)
            length-sq (+ (* dx dx) (* dy dy) (* dz dz))]
        (if (< length-sq distance)
          (do (set next-distance distance)
              (set distance length-sq)
              (set nearest light))
          (set next-distance (min next-distance length-sq))))))
  (when nearest
    (let [margin (- (math/sqrt next-distance) (math/sqrt distance))
          t (min 1 (/ margin shadow-handoff-width))
          fade (* t t (- 3 (* 2 t)))
          strength (- 1 (* (- 1 room-shadow-strength) fade))
          old (state :shadow-light)]
      (when (and old (not= old nearest))
        (fbl.render/light-set! (old :id) {:cast-shadows false}))
      (when (or (not= old nearest) (not= strength (state :shadow-strength)))
        (fbl.render/light-set! (nearest :id) {:cast-shadows true :shadow-strength strength})
        (put state :shadow-light nearest)
        (put state :shadow-strength strength)))))

(defn- character! [pos]
  (fbl.phys/character-new! {:origin origin :pos pos :half-height half-height :radius radius}))

(defn- player! [state _ node]
  (put state :player (character! (node :world-pos))))

(defn- enemy! [state nodes node]
  (let [[x y z] (node :world-pos)
        children (map (fn [i] (nodes i)) (node :children))
        patrol (filter (fn [child] (= "patrol-point" (get-in child [:extras :game_type]))) children)
        ordered (sort-by (fn [child] (get-in child [:extras :patrol_order])) patrol)
        m (node :world-matrix)
        yaw (math/atan2 (- (+ (m 0) (m 8))) (- (+ (m 2) (m 10))))]
    (array/push (state :enemies)
      @{:id (character! [x (+ y character-center) z])
        :speed (get-in node [:extras :enemy_speed])
        :patrol (map (fn [child] (child :world-pos)) ordered)
        :target 0 :corner 0 :path nil :retry 0 :yaw yaw})))

(defn- vision-pose [[x y z] yaw]
  (let [fx (math/sin yaw)
        fz (math/cos yaw)]
    {:pos [(+ x (* 0.5 fx)) (+ (- y character-center) 2.8) (+ z (* 0.5 fz))]
     :dir [(* 4.5 fx) -1.5 (* 4.5 fz)]}))

(defn- create-enemy-lights! [state]
  (each enemy (state :enemies)
    (let [pos (fbl.ent/get-pos (enemy :id))
          pose (vision-pose pos (enemy :yaw))
          light (fbl.render/light-add!
                  (merge pose {:kind :spot :range 20 :intensity 5
                               :inner-deg 45 :outer-deg 45 :cast-shadows false}))]
      (put enemy :light light)
      (put enemy :light-pos pos))))

(defn update-enemy-light! [enemy pos dt]
  (let [[vx _ vz] (fbl.phys/character-velocity (enemy :id))
        yaw (enemy :yaw)
        turn (if (> (+ (* vx vx) (* vz vz)) 0.01)
               (- (math/atan2 vx vz) yaw)
               0)
        angle (math/atan2 (math/sin turn) (math/cos turn))
        next-yaw (+ yaw (* angle (min 1 (* 10 dt))))]
    (when (or (not= next-yaw yaw) (not= (enemy :light-pos) pos))
      (put enemy :yaw next-yaw)
      (put enemy :light-pos pos)
      (fbl.render/light-set! (enemy :light) (vision-pose pos next-yaw)))))

(defn toggle-enemy-lights! [state]
  (let [enabled (not (state :enemy-lights))]
    (each enemy (state :enemies)
      (fbl.render/light-set! (enemy :light) {:enabled enabled}))
    (put state :enemy-lights enabled)))

(defn- score! [state _ node]
  (array/push (state :scores) @{:pos (node :world-pos) :collected false}))

(defn- area! [state _ node]
  (array/push (state :areas)
    @{:pos (node :world-pos) :half-size (map math/abs (node :world-scale))
      :type (get-in node [:extras :area_type]) :inside false}))

(def- markers {"player" player! "enemy" enemy! "score" score! "area" area!})

(def- unit-sphere {:kind :sphere :size [1 12 16]})
(def- actor-scale [radius (+ half-height radius) radius])
(def- score-scale [0.35 0.35 0.35])

(defn- actor-view! [id mesh]
  (fbl.ent/new! origin {:mesh mesh :position-source id :scale actor-scale}))

(defn- create-views! [state]
  (let [player-mesh (fbl.render/gen-mesh! unit-sphere [0.23 0.71 0.78])]
    (actor-view! (state :player) player-mesh))
  (when (not (empty? (state :enemies)))
    (let [mesh (fbl.render/gen-mesh! unit-sphere [0.85 0.21 0.17])]
      (each enemy (state :enemies)
        (actor-view! (enemy :id) mesh))))
  (when (not (empty? (state :scores)))
    (let [mesh (fbl.render/gen-mesh! unit-sphere [0.88 0.54 0.10])]
      (each score (state :scores)
        (put score :view (fbl.ent/new! origin {:mesh mesh :pos (score :pos) :scale score-scale}))))))

(defn unload! [state]
  (when (state :nav) (fbl.nav/bake! nil {}))
  (each light (state :lights) (fbl.render/light-remove! (light :id)))
  (each enemy (state :enemies)
    (when-let [light (enemy :light)] (fbl.render/light-remove! light)))
  (fbl.ent/remove-by-origin! origin)
  (table/clear state))

(defn load! [state asset title]
  (merge-into state {:lights @[] :enemies @[] :scores @[] :areas @[] :bodies @[]
                     :collected 0 :enemy-lights true})
  (try
    (let [nodes (fbl.render/gltf-nodes asset)
          active (filter (fn [node] (node :active)) nodes)
          meshes (keep (fn [node] (node :mesh)) active)
          statics @[]]
      (each node active
        (let [extras (node :extras)
              type (get extras :collider_type)
              shape (get extras :collider_shape)
              spawn (get markers (get extras :game_type))]
          (when type
            (let [build (assert (get colliders [type shape]) (string "Unsupported collider on " (node :name)))
                  body (build node)]
              (fbl.phys/body-add! body)
              (array/push (state :bodies) body)
              (when (= type "static") (array/push statics (node :mesh)))))
          (when spawn (spawn state nodes node))
          (when (node :light) (array/push (state :lights) (light! node)))))
      (assert (state :player) "Missing player marker")
      (let [exit (assert (find |(= "level-end" ($ :type)) (state :areas)) "Missing exit marker")
            start-z ((fbl.ent/get-pos (state :player)) 2)
            exit-z ((exit :pos) 2)]
        (put state :preload-z (+ start-z (* 0.75 (- exit-z start-z)))))
      (fbl.nav/bake! statics {:radius radius})
      (put state :nav true)
      (fbl.ent/new! origin {:mesh (fbl.render/bake! meshes)})
      (create-views! state)
      (create-enemy-lights! state)
      (update-shadow! state (fbl.ent/get-pos (state :player)))
      (fbl.render/set-ambient! [0.30 0.32 0.36])
      (fbl.render/set-gamma! true)
      (print (string title " loaded: " (length (state :bodies)) " colliders, "
                     (length (state :lights)) " lights, " (length statics) " nav sources, "
                     (length (state :enemies)) " enemies, " (length (state :scores)) " scores, "
                     (length (state :areas)) " exit areas")))
    ([err] (unload! state) (error err))))
