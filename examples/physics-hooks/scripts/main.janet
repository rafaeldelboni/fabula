(import fbl/camera :as fbl.camera)
(import fbl/draw :as fbl.draw)
(import fbl/ent :as fbl.ent)
(import fbl/input :as fbl.input)
(import fbl/keys :as fbl.keys)
(import fbl/phys :as fbl.phys)
(import fbl/scene :as fbl.scene)

(def state @{})
(def hull-points [[0.7 0 0] [-0.7 0 0] [0 0.7 0] [0 -0.7 0] [0 0 0.7] [0 0 -0.7]])
(def hull-edges [[0 2] [0 3] [0 4] [0 5] [1 2] [1 3] [1 4] [1 5]
                 [2 4] [2 5] [3 4] [3 5]])
(def pad-pos [-9 0.25 4])
(def pad-half [1.5 0.25 1.5])
(def wall-pos [0 1.5 4])
(def wall-half [0.25 1.5 2])

(fbl.input/configure!
  {:key->action {fbl.keys/space :kick fbl.keys/r :reset}})

(defn- rot-y [angle]
  [0 (math/sin (/ angle 2)) 0 (math/cos (/ angle 2))])

(defn- quat-rotate [q v]
  (let [[qx qy qz qw] q
        [vx vy vz] v
        tx (* 2 (- (* qy vz) (* qz vy)))
        ty (* 2 (- (* qz vx) (* qx vz)))
        tz (* 2 (- (* qx vy) (* qy vx)))]
    [(+ vx (* qw tx) (- (* qy tz) (* qz ty)))
     (+ vy (* qw ty) (- (* qz tx) (* qx tz)))
     (+ vz (* qw tz) (- (* qx ty) (* qy tx)))]))

(defn- add-body! [key props]
  (put state key (fbl.phys/body-add! (merge {:origin :hooks} props))))

(defn- launch-lane! []
  (fbl.phys/set-pos! (state :crate-a) [-5.5 0.45 3])
  (fbl.phys/set-rot! (state :crate-a) [0 0 0 1])
  (fbl.phys/set-velocity! (state :crate-a) [3.4 0 0])
  (fbl.phys/set-pos! (state :crate-b) [-5.5 0.45 5])
  (fbl.phys/set-rot! (state :crate-b) [0 0 0 1])
  (fbl.phys/set-velocity! (state :crate-b) [3.4 0 0]))

(defn- spawn! []
  (fbl.phys/body-add! {:origin :hooks :shape {:kind :box :size [16 0.5 14]}
                       :pos [0 -0.5 0] :motion :static :friction 0.2 :restitution 0})
  (add-body! :pad {:shape {:kind :box :size pad-half} :pos pad-pos
                   :motion :static :sensor true :layer 3 :mask [0 3]})
  (add-body! :ball {:shape {:kind :sphere :size [0.35]} :pos [-12 0.35 4.6]
                    :mass 1 :friction 0 :restitution 0 :angular-damping 5})
  (add-body! :wall {:shape {:kind :box :size wall-half} :pos wall-pos
                    :motion :static :layer 2 :mask [0 2]})
  (add-body! :crate-a {:shape {:kind :box :size [0.45 0.45 0.45]} :pos [-5.5 0.45 3]
                       :mass 1 :friction 0 :restitution 0 :angular-damping 5})
  (add-body! :crate-b {:shape {:kind :box :size [0.45 0.45 0.45]} :pos [-5.5 0.45 5]
                       :mass 1 :friction 0 :restitution 0 :angular-damping 5
                       :layer 1 :mask [0 1]})
  (add-body! :hull {:shape {:kind :hull :points hull-points} :pos [6 2 7]
                    :mass 2 :restitution 0 :angular-damping 2})
  (add-body! :taper {:shape {:kind :tapered-capsule :size [0.5 0.35 0.15]} :pos [8.5 2 7]
                     :mass 2 :restitution 0 :angular-damping 2})
  (add-body! :bob {:shape {:kind :box :size [0.25 0.25 0.25]} :pos [1.4 1.6 -6]
                   :mass 2 :restitution 0 :angular-damping 1})
  (put state :hinge (fbl.phys/joint-add!
                      {:kind :hinge :a (state :bob) :point [0 3 -6]
                       :axis [0 0 1] :limits [-2.4 2.4]}))
  (add-body! :slider {:shape {:kind :box :size [0.35 0.35 0.35]} :pos [12 1.5 -6]
                      :mass 2 :restitution 0})
  (put state :slider-joint (fbl.phys/joint-add!
                             {:kind :slider :a (state :slider)
                              :axis [0 0 1] :limits [-2 2]}))
  (add-body! :spinner {:shape {:kind :box :size [2 0.2 0.25]} :pos [10 1.5 -4]
                       :motion :kinematic})
  (merge-into state
              {:pad-active false
               :enters 0
               :exits 0
               :ball-dir 1
               :lane-timer 0
               :time 0
               :spin 0
               :slider-dir 1
               :cast-hit nil
               :ray-all nil
               :ray-mask nil})
  (launch-lane!))

(defn- read-events! []
  (let [pad (state :pad)
        ball (state :ball)]
    (each ev (fbl.phys/contact-events)
      (when (get ev :sensor)
        (let [a (get ev :a)
              b (get ev :b)]
          (when (or (and (= a pad) (= b ball)) (and (= a ball) (= b pad)))
            (case (get ev :type)
              :added (do (put state :pad-active true)
                         (put state :enters (inc (state :enters))))
              :removed (do (put state :pad-active false)
                           (put state :exits (inc (state :exits)))))))))))

(defn- update-casts! []
  (let [time (state :time)
        sweep (+ 6.5 (* 3.0 (math/sin (* time 0.9))))]
    (put state :cast-hit
         (fbl.phys/shape-cast {:shape {:kind :sphere :size [0.3]}
                               :from [sweep 4.5 7]
                               :to [sweep 0.1 7]
                               :mask [0]}))
    (put state :ray-all (fbl.phys/raycast [-9.4 4 3.0] [-9.4 0 3.0]))
    (put state :ray-mask (fbl.phys/raycast [-8.6 4 3.6] [-8.6 0 3.6] {:mask [0]}))))

(defn- update-demo! [dt]
  (read-events!)
  (let [[x _ _] (fbl.phys/body-pos (state :ball))
        dir (state :ball-dir)]
    (when (or (and (= dir 1) (>= x -6)) (and (= dir -1) (<= x -12)))
      (put state :ball-dir (- dir)))
    (fbl.phys/set-velocity! (state :ball) [(* 2.5 (state :ball-dir)) 0 0]))
  (put state :lane-timer (+ (state :lane-timer) dt))
  (when (>= (state :lane-timer) 4.5)
    (put state :lane-timer 0)
    (launch-lane!))
  (let [p (fbl.phys/body-pos (state :slider))
        z (p 2)
        dir (state :slider-dir)]
    (when (or (and (= dir 1) (>= z -4.2)) (and (= dir -1) (<= z -7.8)))
      (put state :slider-dir (- dir)))
    (fbl.phys/set-velocity! (state :slider) [0 0 (* 2.2 (state :slider-dir))]))
  (let [angle (+ (state :spin) (* dt 1.4))]
    (put state :spin angle)
    (fbl.phys/set-rot! (state :spinner) (rot-y angle)))
  (update-casts!))

(defn- draw-lines-between [a b color]
  (fbl.draw/line! a b color))

(defn- draw-hull [id color]
  (let [pos (fbl.ent/get-pos id)
        rot (fbl.ent/get-rot id)
        points (map |(map + pos (quat-rotate rot $)) hull-points)]
    (each [i j] hull-edges
      (draw-lines-between (points i) (points j) color))
    (fbl.draw/cube-wires! pos [0.12 0.12 0.12] color)))

(defn- draw-scene! []
  (fbl.draw/grid! 28 1)
  (fbl.draw/plane! [0 0 0] [16 14] [28 44 58])
  (let [active (state :pad-active)
        pad-color (if active [120 240 170] [230 170 80])]
    (fbl.draw/cube-wires! pad-pos pad-half pad-color)
    (fbl.draw/cube-wires! [-9 0.26 4] [1.2 0.27 1.2] pad-color))
  (fbl.draw/sphere! (fbl.phys/body-pos (state :ball)) 0.35 [240 210 110])
  (fbl.draw/cube-wires! wall-pos wall-half [120 170 240])
  (each [key color] [[:crate-a [235 110 95]] [:crate-b [95 210 230]]]
    (let [id (state key)]
      (fbl.draw/cube! (fbl.phys/body-pos id) [0.45 0.45 0.45] color (fbl.phys/body-rot id))))
  (draw-hull (state :hull) [170 230 140])
  (fbl.draw/capsule! (fbl.phys/body-pos (state :taper)) 0.5 0.25 [210 160 240])
  (fbl.draw/sphere-wires! [0 3 -6] 0.16 [235 235 235])
  (let [bob-pos (fbl.phys/body-pos (state :bob))]
    (fbl.draw/line! [0 3 -6] bob-pos [200 200 200])
    (fbl.draw/cube! bob-pos [0.25 0.25 0.25] [240 150 200] (fbl.phys/body-rot (state :bob))))
  (fbl.draw/line! [12 1.5 -8] [12 1.5 -4] [90 130 160])
  (fbl.draw/cube! (fbl.phys/body-pos (state :slider)) [0.35 0.35 0.35] [150 220 180]
                  (fbl.phys/body-rot (state :slider)))
  (fbl.draw/cube! (fbl.phys/body-pos (state :spinner)) [2 0.2 0.25] [250 200 110]
                  (fbl.phys/body-rot (state :spinner)))
  (let [sweep (+ 6.5 (* 3.0 (math/sin (* (state :time) 0.9))))
        hit (state :cast-hit)
        from [sweep 4.5 7]
        to (if hit (get hit :pos) [sweep 0.1 7])]
    (fbl.draw/line! from to [255 230 150])
    (fbl.draw/sphere-wires! to 0.18 [255 230 150]))
  (when-let [hit (state :ray-all)]
    (fbl.draw/line! [-9.4 4 3.0] (get hit :pos) [240 120 100])
    (fbl.draw/sphere-wires! (get hit :pos) 0.12 [240 120 100]))
  (when-let [hit (state :ray-mask)]
    (fbl.draw/line! [-8.6 4 3.6] (get hit :pos) [120 230 160])
    (fbl.draw/sphere-wires! (get hit :pos) 0.12 [120 230 160])))

(defn- body-label [hit]
  (if hit (string "#" (get hit :body)) "none"))

(defn- draw-hud! []
  (fbl.draw/rectangle! [14 12 690 156] [8 14 20 205])
  (fbl.draw/rectangle-wires! [14 12 690 156] [70 100 120])
  (fbl.draw/text! "Fabula physics gameplay hooks" 26 20 22 [236 244 248])
  (fbl.draw/text! "Space kick   R reset" 26 48 15 [170 195 210])
  (fbl.draw/text!
    (string "sensor pad " (if (state :pad-active) "ACTIVE" "idle")
            "   enters " (state :enters) "   exits " (state :exits))
    26 74 16 [150 225 190])
  (fbl.draw/text!
    (string "layers: crate #" (state :crate-a) " blocked by ghost wall #" (state :wall)
            ", crate #" (state :crate-b) " passes through")
    26 98 15 [180 205 225])
  (fbl.draw/text!
    (string "raycast all -> " (body-label (state :ray-all))
            "   mask [0] -> " (body-label (state :ray-mask)))
    26 122 15 [240 200 140])
  (let [hit (state :cast-hit)]
    (fbl.draw/text!
      (string "shape cast -> " (body-label hit)
              "   fraction " (if hit (/ (math/round (* 1000 (get hit :fraction))) 1000) "n/a")
              "   hinge joint #" (state :hinge) "   slider joint #" (state :slider-joint))
      26 146 15 [200 180 235])))

(defn create! []
  (when (get state :pad) (fbl.ent/remove-by-origin! :hooks))
  (table/clear state)
  (fbl.camera/set-mode! :orbit {:center [0 1 0] :distance 26 :pitch 0.55 :yaw 0.7})
  (spawn!))

(defn destroy! []
  (fbl.ent/remove-by-origin! :hooks)
  (table/clear state))

(defn update! [frame]
  (let [dt (frame :delta)]
    (put state :time (+ (state :time) dt))
    (when (fbl.input/just-pressed? :reset)
      (destroy!)
      (create!))
    (when (fbl.input/just-pressed? :kick)
      (each key [:crate-a :crate-b :hull :taper]
        (fbl.phys/apply-impulse! (state key) [0 4 0])))
    (update-demo! dt)
    (draw-scene!)
    (draw-hud!)))

(fbl.scene/register! {:hooks {:create create! :update update! :destroy destroy!}}
                    {:start-only [:hooks]})
