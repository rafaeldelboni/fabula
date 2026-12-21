(import fbl/assets :as fbl.assets)
(import fbl/camera :as fbl.camera)
(import fbl/draw :as fbl.draw)
(import fbl/ent :as fbl.ent)
(import fbl/input :as fbl.input)
(import fbl/keys :as fbl.keys)
(import fbl/render :as fbl.render)
(import fbl/scene :as fbl.scene)

(def grid-size 12)
(def grid-half 3.0)
(def image-size 16)
(def rt-size [180 120])

(var font nil)
(var sprites-image nil)
(var sprites-texture nil)
(var robot-entity nil)
(var wave-entity nil)
(var wave-mesh nil)
(var proc-image nil)
(var proc-texture nil)
(var cube-entity nil)
(var render-target nil)
(var wave-verts nil)
(var wave-tris nil)
(var wave-uvs nil)
(var time 0)
(var lazy-requested false)
(var lazy-font nil)
(var floor-applied false)

(fbl.input/configure!
  {:key->action {fbl.keys/l :lazy}})

(defn- make-wave-grid []
  (let [step (/ (* 2 grid-half) grid-size)
        n (+ grid-size 1)
        verts @[]
        uvs @[]
        tris @[]]
    (for iz 0 (inc grid-size)
      (for ix 0 (inc grid-size)
        (let [x (- (* ix step) grid-half)
              z (- (* iz step) grid-half)]
          (array/push verts x 0 z)
          (array/push uvs (* 2 (/ ix grid-size)) (* 2 (/ iz grid-size))))))
    (for iz 0 grid-size
      (for ix 0 grid-size
        (let [a (+ (* iz n) ix)
              b (inc a)
              c (+ a n)
              d (inc c)]
          (array/push tris a c b b c d))))
    [verts tris uvs]))

(defn- update-wave! [t]
  (let [verts @[]]
    (var index 0)
    (for iz 0 (inc grid-size)
      (for ix 0 (inc grid-size)
        (let [x (- (* ix (/ (* 2 grid-half) grid-size)) grid-half)
              z (- (* iz (/ (* 2 grid-half) grid-size)) grid-half)
              y (* 0.22 (math/sin (+ (* x 1.3) (* z 0.9) t)))]
          (array/push verts x y z))))
    (fbl.render/mesh-update! wave-mesh {:verts verts :tris wave-tris})))

(defn- paint-procedural! [image t]
  (let [phase (math/floor (* t 90))]
    (for y 0 image-size
      (for x 0 image-size
        (let [r (band (+ (* x 17) (* y 5) phase) 255)
              g (band (+ (* y 19) (- (* x 3)) (* 2 phase)) 255)
              b (band (+ (* x 7) (* y 11) (- phase)) 255)]
          (fbl.render/set-image-pixel! image [x y] [r g b 255]))))))

(defn- draw-target! []
  (let [[w h] rt-size
        cx (* 0.5 w)
        cy (* 0.5 h)
        pulse (+ 0.5 (* 0.5 (math/sin (* time 3))))]
    (fbl.draw/begin-target! render-target [8 14 22 255])
    (fbl.draw/rectangle-wires! [6 6 (- w 12) (- h 12)] [54 78 96])
    (fbl.draw/circle-wires! [cx cy] 42 [70 120 150])
    (fbl.draw/circle-wires! [cx cy] 26 [54 86 110])
    (fbl.draw/circle! [cx cy] (+ 4 (* 6 pulse)) [255 196 120])
    (let [angle (* time 1.4)
          px (+ cx (* 42 (math/sin angle)))
          py (- cy (* 42 (math/cos angle)))]
      (fbl.draw/circle! [px py] 5 [130 220 255])
      (fbl.draw/line-2d! [cx cy] [px py] [130 220 255] 1))
    (fbl.draw/end-target!)))

(defn- draw-text [text x y size color]
  (if font
    (fbl.draw/text! text x y size color {:font font :spacing 1})
    (fbl.draw/text! text (math/round x) (math/round y) (math/round size) color)))

(defn- sync-manifest! []
  (when (nil? font)
    (when (fbl.assets/ready? :font)
      (set font (fbl.assets/get :font))))
  (when (nil? sprites-image)
    (when (fbl.assets/ready? :sprites)
      (set sprites-image (fbl.assets/get :sprites))
      (set sprites-texture (fbl.render/image->texture! sprites-image {:filter :point}))))
  (when (nil? robot-entity)
    (when (fbl.assets/ready? :robot)
      (set robot-entity
           (fbl.ent/new! :asset-demo
                         {:mesh (fbl.assets/get :robot)
                          :pos [2.2 0.55 0]
                          :scale [0.38 0.38 0.38]}))))
  (when (and (not floor-applied) wave-entity (fbl.assets/ready? :floor))
    (fbl.ent/set-material! wave-entity {:albedo-map (fbl.assets/get :floor) :tint [0.30 0.45 0.50]})
    (set floor-applied true))
  (when (and lazy-requested (nil? lazy-font) (fbl.assets/ready? :lazy-font))
    (set lazy-font (fbl.assets/get :lazy-font))))

(defn- draw-hud! []
  (let [progress (fbl.assets/progress)
        ready (progress :ready)
        total (progress :total)
        pending (progress :pending)
        failed (progress :failed)
        [spr-w spr-h] (if sprites-image (fbl.render/image-size sprites-image) [0 0])
        pixel (if sprites-image (fbl.render/image-pixel sprites-image [0 0]) nil)
        rt-w (rt-size 0)
        rt-h (rt-size 1)]
    (fbl.draw/rectangle! [16 14 700 190] [12 20 28 220])
    (fbl.draw/rectangle-wires! [16 14 700 190] [72 102 121])
    (draw-text "Fabula Asset Demo" 34 26 26 [235 241 245])
    (draw-text
      (string "manifest " ready "/" total
              "  pending " pending
              "  failed " failed
              "  press L for a lazy font")
      34 66 17 [170 190 205])
    (draw-text
      (string "image " spr-w "x" spr-h
              (if pixel
                (string "  pixel " (pixel 0) "," (pixel 1) "," (pixel 2))
                "  loading image..."))
      34 98 16 [170 190 205])
    (draw-text
      (string "procedural texture " image-size "x" image-size
              "   runtime mesh grid " grid-size "x" grid-size
              "   render target " rt-w "x" rt-h)
      34 128 16 [170 190 205])
    (when lazy-font
      (fbl.draw/text! "lazy font ready" 34 162 18 [147 241 183] {:font lazy-font :spacing 1}))
    (when sprites-texture
      (fbl.draw/texture! sprites-texture [740 28] {:size [128 64] :color [255 255 255 235]}))
    (fbl.draw/texture! render-target [740 112] {:size [180 120]})
    (fbl.draw/rectangle-wires! [740 112 180 120] [86 120 150])))

(defn create! []
  (fbl.camera/set-mode! :orbit {:center [0 0.4 0] :distance 12 :yaw 0.55 :pitch 0.38})

  (let [[verts tris uvs] (make-wave-grid)]
    (set wave-verts verts)
    (set wave-tris tris)
    (set wave-uvs uvs)
    (set wave-mesh
         (fbl.render/mesh-new! {:verts verts :tris tris :uvs uvs :color [0.42 0.55 0.62]}))
    (set wave-entity (fbl.ent/new! :asset-demo {:mesh wave-mesh})))

  (set proc-image (fbl.render/gen-image! {:kind :color :size [image-size image-size] :color [20 30 40 255]}))
  (set proc-texture (fbl.render/image->texture! proc-image {:filter :point :wrap :repeat}))
  (set cube-entity
       (fbl.ent/new! :asset-demo
                     {:pos [-2.0 1.0 0]
                      :mesh (fbl.render/gen-mesh! {:kind :cube :size [1.4 1.4 1.4]})}))
  (fbl.ent/set-material! cube-entity {:albedo-map proc-texture :roughness 0.6})

  (set render-target (fbl.render/create-render-texture! rt-size))

  (fbl.assets/preload!
    {:robot {:kind :gltf :path "assets/examples/robot.glb"}
     :font {:kind :font :path "assets/ui/font.ttf" :size 26}
     :sprites {:kind :image :path "examples/ui-demo/assets/sprites.png"}
     :floor {:kind :texture :path "examples/robot-arena/assets/floor.png"}}))

(defn update! [frame]
  (let [dt (frame :delta)]
    (set time (+ time dt))
    (when (and (not lazy-requested) (fbl.input/just-pressed? :lazy))
      (set lazy-requested true)
      (fbl.assets/request! :lazy-font {:kind :font :path "assets/ui/font.ttf" :size 18}))
    (sync-manifest!)
    (update-wave! time)
    (paint-procedural! proc-image time)
    (fbl.render/update-texture! proc-texture proc-image)
    (draw-target!)
    (draw-hud!)))

(defn destroy! []
  (fbl.ent/remove-by-origin! :asset-demo)
  (fbl.assets/clear!)
  (when lazy-font (set lazy-font nil))
  (when sprites-texture (fbl.render/unload-texture! sprites-texture))
  (when proc-texture (fbl.render/unload-texture! proc-texture))
  (when proc-image (fbl.render/unload-image! proc-image))
  (when render-target (fbl.render/unload-render-texture! render-target))
  (set font nil)
  (set sprites-image nil)
  (set sprites-texture nil)
  (set robot-entity nil)
  (set wave-entity nil)
  (set wave-mesh nil)
  (set proc-image nil)
  (set proc-texture nil)
  (set cube-entity nil)
  (set render-target nil)
  (set time 0)
  (set lazy-requested false)
  (set lazy-font nil)
  (set floor-applied false))

(fbl.scene/register! {:demo {:create create! :update update! :destroy destroy!}}
                    {:start-only [:demo]})
