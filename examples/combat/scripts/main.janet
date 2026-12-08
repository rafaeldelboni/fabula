# combat: the protocol proof target — combat + score.
#
# The combat paths the protocol leaves to scripts: sensor/trigger polls
# over fbl.phys/overlap-sphere (hazard zone, melee pulse, pickups,
# projectile proximity, enemy aggro), health hanging on phys entities
# through fbl.ent/data, impulse knockback with a stun window, and the
# score HUD in fbl.draw/text!. Body-driven mobs read
# fbl.phys/body-velocity to keep the falling component when a script
# refreshes its control velocity each frame, and scrub their id lists
# with fbl.ent/alive? (teardowns are immediate, so a list can hold a
# dead id mid-frame or after a netrepl removal). The player body is
# the robot.glb skinned mesh: a script-owned mesh entity mirrors the
# controller pose and an anim state machine drives its animations
# (idle/walk/jump/punch) — the pose surface is asset-scoped, so the
# player is that handle's only animated user.
#
# everything else rides the full surface: scene stack (:hud pushed over
# :arena, :pause with a zero delta factor, :gameover via switch!), the
# wave director in the fbl.game/set-update! hook, navmesh bake +
# find-path/random-point, gen-mesh! + bake! + robot.glb (gltf-nodes/
# anim-count/anim-frame!), pulsing point light + hazard spot light,
# camera follow/first-person, screen-ray picking, raycast turret
# line-of-sight and the beam attack.
#
# Controls: WASD move, Space jump, E melee pulse, click beam,
# C camera, P pause, R restart (game over), Q quit.

(import fbl/input :as fbl.input)
(import fbl/scene :as fbl.scene)
(import fbl/ent :as fbl.ent)
(import fbl/phys :as fbl.phys)
(import fbl/nav :as fbl.nav)
(import fbl/render :as fbl.render)
(import fbl/draw :as fbl.draw)
(import fbl/camera :as fbl.camera)
(import fbl/game :as fbl.game)

(fbl.input/configure
  {:key->action {87 :fwd 83 :back 65 :left 68 :right 32 :jump
                 69 :pulse 67 :cam 80 :pause 82 :restart 81 :quit}
   :button->action {0 :shoot}
   :axis-index->action {6 :pulse}})

# --- arena layout (x/z are the two horizontal coords of a spot) ---

(def floor-half-x 22)
(def floor-half-z 14)
(def walls [[0 0.7 -14.3 22.8 0.7 0.6]
            [0 0.7 14.3 22.8 0.7 0.6]
            [-22.3 0.7 0 0.6 0.7 14.8]
            [22.3 0.7 0 0.6 0.7 14.8]])
(def pillar-spots [[-6 5] [6 5] [-6 -5] [6 -5]])
(def pillar-half [0.5 1.5 0.5])
(def crate-spots [[-3 0.35 -6] [4 0.35 -8]])
(def crate-half 0.35)
(def turret-pos [18 0.75 11])
(def hazard-center [-12 0 9])
(def hazard-radius 2.4)

# --- gameplay constants ---
(def player-hp 100)
(def player-spawn [0 0.9 0])
(def walk-speed 5)
(def jump-speed 6.5)
(def follow-offset [0 8 12])
(def follow-lerp 5)
(def enemy-hp 120)
(def enemy-speed 2.6)
(def enemy-aggro 12)
(def enemy-repath 40)
(def enemy-stun 40)
(def pulse-radius 2.0)
(def pulse-dmg 60)
(def pulse-kick 14)
(def pulse-frames 16)
(def beam-range 40)
(def beam-dmg 40)
(def beam-frames 8)
(def contact-radius 1.3)
(def contact-dmg 7)
(def contact-cd 1.2)
(def hazard-interval 1.0)
(def hazard-dmg 8)
(def pickup-radius 1.4)
(def orb-heal 25)
(def projectile-life 240)
(def projectile-blast 0.8)
(def projectile-dmg 8)
(def turret-range 12)
(def turret-interval 1.6)
(def turret-shot 9)
(def wave-idle 3)

# Player body: robot.glb animates by file order — Dance 0, Death 1,
# Idle 2, Jump 3, No 4, Punch 5, Running 6, Sitting 7, Standing 8,
# ThumbsUp 9, Walking 10, WalkJump 11, Wave 12, Yes 13 (the load log
# prints the same list; count from there, not from a truncated one).
(def anim-idle 2)
(def anim-jump 3)
(def anim-punch 5)
(def anim-walk 10)
(def punch-pose-frames 50)  # hold the punch clip roughly a full swing
(def robot-scale 0.75)
# capsule center -> feet (half-height + radius); the mesh origin is
# the robot's feet, so the entity y is the drop regardless of scale.
(def robot-feet-drop 0.8)

# --- colors [r g b] ---
(def col-floor [38 120 62])
(def col-wall [70 70 78])
(def col-crate [230 126 34])
(def col-crate-wire [146 43 33])
(def col-turret [130 140 150])
(def col-barrel [90 90 100])
(def col-hazard [190 60 40])
(def col-hazard-wire [230 120 90])
(def col-orb [170 240 170])
(def col-shot [250 210 90])
(def col-beam [120 220 255])
(def col-pulse [240 240 120])
(def col-aim [200 200 200])
(def col-hud [35 45 55])
(def col-hurt [240 70 55])
(def col-good [46 204 113])

# --- state bags (module singletons) ---
(var player-id nil)
(var running false)
(var paused false)
(var kills 0)
(var wave 0)
(var wave-cd 0)
(var cam-first-person false)
(var player-yaw 0)
(var pcd 0)
(var hazard-timer 0)
(var hurt-timer 0)
(var pulse-ring 0)
(var punch-pose 0)
(var beam-t 0)
(def beam-from @[0 0 0])
(def beam-to @[0 0 0])
(var turret-cd 1)
(var light-t 0)
(var point-light nil)
(var spot-light nil)
(var robot-h nil)
(var player-mesh nil)
(var player-anim 0)
(var player-anim-frame 0)
(var player-moving false)
(var player-grounded false)
(def enemies @[])
(def enemy-set @{})
(def orbs @[])
(def orb-set @{})
(def projectiles @[])
(def crates @[])

# --- small math ---

(defn planar-dist
  "Ground-plane distance from point a [x y z] to (cx cz)."
  [a cx cz]
  (def dx (- (a 0) cx))
  (def dz (- (a 2) cz))
  (math/sqrt (+ (* dx dx) (* dz dz))))

(defn unit-xz
  "Ground-plane direction (dx dz) normalized over its own length."
  [dx dz l]
  (if (> l 0.0001) [(/ dx l) (/ dz l)] [0 0]))

(defn mix-color [b a t]
  [(+ (* (a 0) (- 1 t)) (* (b 0) t))
   (+ (* (a 1) (- 1 t)) (* (b 1) t))
   (+ (* (a 2) (- 1 t)) (* (b 2) t))])

(defn clear-table! [t]
  (each k (keys t) (put t k nil)))

# Camera-relative movement basis from the published camera pose
# (same as the physics-shapes port).
(defn camera-basis []
  (def cam-pos (fbl.camera/pos))
  (def cam-target (fbl.camera/target))
  (def to-target-x (- (cam-target 0) (cam-pos 0)))
  (def to-target-z (- (cam-target 2) (cam-pos 2)))
  (def planar-len
    (math/sqrt (+ (* to-target-x to-target-x)
                  (* to-target-z to-target-z))))
  (if (> planar-len 0.0001)
    (let [forward-x (/ to-target-x planar-len)
          forward-z (/ to-target-z planar-len)]
      [forward-x forward-z (- forward-z) forward-x])
    [0 -1 1 0]))

(defn ring-spawn
  "A navmesh point 5-10 units from (cx cz); fixed fallback otherwise."
  [cx cz]
  (var out nil)
  (var tries 24)
  (while (and (nil? out) (> tries 0))
    (-- tries)
    (when-let [c (fbl.nav/random-point)]
      (def d (planar-dist c cx cz))
      (when (and (>= d 5) (<= d 10)) (set out c))))
  (or out [(+ cx 7) 0 cz]))

(defn sense-contains?
  "Does the sphere at pos overlap the entity id? (sensor poll)"
  [pos radius id]
  (var found false)
  (each e (fbl.phys/overlap-sphere pos radius)
    (when (= e id) (set found true)))
  found)

# --- combat resolution ---

(defn damage-enemy!
  "One hit: hp in ent/data, impulse knockback + stun, death cleanup."
  [id dmg kx kz]
  (def d (fbl.ent/data id))
  (put d :hp (max 0 (- (or (d :hp) enemy-hp) dmg)))
  (def pos (fbl.ent/get-pos id))
  (if (<= (d :hp) 0)
    (do
      (put enemy-set id nil)
      (set kills (+ kills 1))
      # every other kill drops a health orb where the enemy fell
      (when (= 0 (mod kills 2))
        (def oid (fbl.phys/body-add!
                   {:origin :orbs :shape {:kind :sphere :size [0.25]}
                    :pos [(pos 0) 0.3 (pos 2)] :motion :static}))
        (array/push orbs oid)
        (put orb-set oid true))
      (fbl.phys/body-remove! id))
    (do
      # the impulse arc is physics's job (velocity writes would eat it),
      # so the mob sits out a stun window instead
      (fbl.phys/apply-impulse! id [kx (* pulse-kick 0.5) kz])
      (put d :stun enemy-stun))))

(defn hurt-player! [dmg]
  (when (and player-id running)
    (def d (fbl.ent/data player-id))
    (def hp (max 0 (- (or (d :hp) player-hp) dmg)))
    (put d :hp hp)
    (set hurt-timer 0.7)
    (when (= hp 0)
      (set running false)
      (print "combat: player down — kills " kills)
      (fbl.scene/switch! :gameover))))

# --- spawning ---

(defn spawn-enemy! [cx cz]
  (def sp (ring-spawn cx cz))
  (def id (fbl.phys/body-add!
            {:origin :enemies :shape {:kind :sphere :size [0.55]}
             :pos [(sp 0) 0.6 (sp 2)]
             :mass 6 :restitution 0.1 :friction 0.5 :angular-damping 0.8}))
  (put (fbl.ent/data id) :hp enemy-hp)
  (array/push enemies @{:id id :path @[] :wp 0 :repath 0})
  (put enemy-set id true))

(defn spawn-wave! []
  (def p (if player-id (fbl.ent/get-pos player-id) [0 0 0]))
  (var k (+ 2 (max 1 (min wave 4))))
  (var i 0)
  (while (< i k)
    (spawn-enemy! (p 0) (p 2))
    (++ i))
  (print "combat: wave " wave " spawned"))

(defn soup-box [soup px py pz hx hy hz]
  (def b (div (length (soup :verts)) 3))
  (each c [[(- px hx) (- py hy) (- pz hz)]
           [(+ px hx) (- py hy) (- pz hz)]
           [(+ px hx) (- py hy) (+ pz hz)]
           [(- px hx) (- py hy) (+ pz hz)]
           [(- px hx) (+ py hy) (- pz hz)]
           [(+ px hx) (+ py hy) (- pz hz)]
           [(+ px hx) (+ py hy) (+ pz hz)]
           [(- px hx) (+ py hy) (+ pz hz)]]
    (each v c (array/push (soup :verts) v)))
  (each t [4 5 6  4 6 7  0 1 5  0 5 4  2 3 7  2 7 6
           3 0 4  3 4 7  1 2 6  1 6 5]
    (array/push (soup :tris) (+ b t))))

(defn load-robot []
  (var found nil)
  (each p ["assets/examples/robot.glb" "robot.glb"]
    (when (nil? found)
      (def f (fiber/new (fn [] (fbl.render/load-gltf p)) :ti))
      (def res (resume f))
      (when (= (fiber/status f) :dead) (set found res))))
  found)

(defn spawn-level! []
  # Static bodies: floor slab, walls, pillars.
  (fbl.phys/body-add!
    {:origin :level :shape {:kind :box :size [floor-half-x 0.5 floor-half-z]}
     :pos [0 -0.5 0] :motion :static :friction 0.6 :restitution 0})
  (each w walls
    (fbl.phys/body-add!
      {:origin :level :shape {:kind :box :size [(w 3) (w 4) (w 5)]}
       :pos [(w 0) (w 1) (w 2)] :motion :static}))
  (each s pillar-spots
    (fbl.phys/body-add!
      {:origin :level :shape {:kind :box :size pillar-half}
       :pos [(s 0) 1.5 (s 1)] :motion :static}))
  # Pushable crates: dynamic bodies that collide, never baked.
  (each c crate-spots
    (array/push crates
                (fbl.phys/body-add!
                  {:origin :crates
                   :shape {:kind :box :size [crate-half crate-half crate-half]}
                   :pos [(c 0) (c 1) (c 2)] :mass 5 :restitution 0.05 :friction 0.6
                   :angular-damping 0.8})))
  # Turret: static cylinder; its line-of-sight ray lives in step-turret!.
  (fbl.phys/body-add!
    {:origin :level :shape {:kind :cylinder :size [0.75 0.7]}
     :pos turret-pos :motion :static})

  # One soup feeds the navmesh bake (floor + walls + pillars only).
  (def soup @{:verts @[] :tris @[]})
  (def b0 (div (length (soup :verts)) 3))
  (each v [(- floor-half-x) 0 (- floor-half-z)
           (- floor-half-x) 0 floor-half-z
           floor-half-x 0 floor-half-z
           floor-half-x 0 (- floor-half-z)]
    (array/push (soup :verts) v))
  (each t [b0 (+ b0 1) (+ b0 2)  b0 (+ b0 2) (+ b0 3)]
    (array/push (soup :tris) t))
  (each w walls (soup-box soup (w 0) (w 1) (w 2) (w 3) (w 4) (w 5)))
  (each s pillar-spots
    (soup-box soup (s 0) 1.5 (s 1) (pillar-half 0) (pillar-half 1) (pillar-half 2)))
  (fbl.nav/bake! [soup] {:radius 0.5})

  # Lit floor mesh + baked pillar batch (one draw call per material).
  (def floor-mesh
    (fbl.render/gen-mesh!
      {:kind :plane :size [(* 2 floor-half-x) (* 2 floor-half-z) 1 1]}
      [(/ (col-floor 0) 255) (/ (col-floor 1) 255) (/ (col-floor 2) 255)]))
  (fbl.ent/new! :level {:mesh floor-mesh :pos [0 0 0]})
  (def c1 (fbl.render/gen-mesh! {:kind :cube :size [1 3 1]} [0.55 0.6 0.67]))
  (def c2 (fbl.render/gen-mesh! {:kind :cube :size [1 3 1]} [0.72 0.6 0.45]))
  (def baked
    (fbl.render/bake!
      [{:mesh c1 :pos [-6 1.5 5]}
       {:mesh c2 :pos [6 1.5 5]}
       {:mesh c1 :pos [-6 1.5 -5]}
       {:mesh c2 :pos [6 1.5 -5]}]))
  (def bmesh (fbl.render/mesh-bounds baked))
  (if bmesh
    (print "combat: pillar bake y-bounds "
           (string/format "%.1f %.1f" ((bmesh :min) 1) ((bmesh :max) 1)))
    (print "combat: pillar bake bounds unavailable"))
  (fbl.ent/new! :level {:mesh baked :pos [0 0 0]})

  # Warm pulsing point over the arena; destroy-arena! removes both
  # lights and the restart re-adds them.
  (set spot-light
       (fbl.render/light-add!
         {:kind :spot :pos [-12 6 9] :dir [0 -1 0] :color [1 0.35 0.25]
          :intensity 1.2 :range 12 :inner-deg 18 :outer-deg 30}))
  (set point-light
       (fbl.render/light-add!
         {:kind :point :pos [0 7 0] :color [1 0.85 0.6] :intensity 0.6 :range 34}))
  # The player body asset: glTF node data + animation set, the pose
  # surface drives a state machine on spawn-player!'s mesh entity.
  (set robot-h (load-robot))
  (when robot-h
    (print "combat: robot nodes " (length (fbl.render/gltf-nodes robot-h))
           " anims " (fbl.render/anim-count robot-h))))

(defn spawn-player! []
  (set player-id
       (fbl.phys/character-new!
         {:origin :player :pos player-spawn :half-height 0.5 :radius 0.3
          :max-slope-deg 50 :mass 20 :max-strength 300}))
  (put (fbl.ent/data player-id) :hp player-hp)
  # The controller body is invisible; a script-owned mesh entity mirrors
  # the pose (anim-frame! poses are asset-scoped: one animated entity
  # per handle, so the player is the robot's only user).
  (when robot-h
    (set player-mesh
         (fbl.ent/new! :player {:mesh robot-h
                                :pos [(player-spawn 0) (- (player-spawn 1) robot-feet-drop) (player-spawn 2)]
                                :scale [robot-scale robot-scale robot-scale]}))))

(defn yaw-quat [yaw]
  [0 (math/sin (/ yaw 2)) 0 (math/cos (/ yaw 2))])

(defn update-player-mesh! []
  (when player-mesh
    (if cam-first-person
      # park the body out of view (no per-entity hide knob yet)
      (fbl.ent/set-pos! player-mesh [0 -100 0])
      (do
        (def p (fbl.ent/get-pos player-id))
        (fbl.ent/set-pos! player-mesh [(p 0) (- (p 1) robot-feet-drop) (p 2)])
        (fbl.ent/set-rot! player-mesh (yaw-quat player-yaw))
        # anim FSM: punch > jump > walk > idle
        (var want anim-idle)
        (if (> punch-pose 0)
          (set want anim-punch)
          (if (not player-grounded)
            (set want anim-jump)
            (when player-moving (set want anim-walk))))
        (when (not= want player-anim)
          (set player-anim want)
          # restart the clip (one counter wraps at the active anim's
          # length; a carried-over counter would land mid-clip)
          (set player-anim-frame 0))
        (set player-anim-frame (+ player-anim-frame 1))
        (fbl.render/anim-frame! robot-h player-anim player-anim-frame)))))

# --- player frame ---

(defn move-player! []
  (def [forward-x forward-z right-x right-z] (camera-basis))
  (def fwd (+ (if (fbl.input/pressed? :fwd) 1 0) (if (fbl.input/pressed? :back) -1 0)))
  (def strafe (+ (if (fbl.input/pressed? :right) 1 0) (if (fbl.input/pressed? :left) -1 0)))
  (def dx (+ (* forward-x fwd) (* right-x strafe)))
  (def dz (+ (* forward-z fwd) (* right-z strafe)))
  (def l (math/sqrt (+ (* dx dx) (* dz dz))))
  (set player-moving (> l 0.0001))
  (var mv [0 0])
  (when player-moving
    (set mv [(/ dx l) (/ dz l)])
    # camera yaw convention: 0 faces +z
    (set player-yaw (math/atan2 (mv 0) (mv 1))))
  (def grounded (fbl.phys/character-on-ground? player-id))
  (set player-grounded grounded)
  (var vy (get (fbl.phys/character-velocity player-id) 1))
  (if (and (fbl.input/just-pressed? :jump) grounded)
    (set vy jump-speed)
    (when grounded (set vy 0)))
  (fbl.phys/character-set-velocity! player-id
                                    [(* walk-speed (mv 0)) vy (* walk-speed (mv 1))]))

(defn camera-toggle! []
  (when (fbl.input/just-pressed? :cam)
    (if cam-first-person
      (do
        (set cam-first-person false)
        (fbl.camera/set-mode! :follow {:target player-id :offset follow-offset :lerp follow-lerp}))
      (do
        (set cam-first-person true)
        (fbl.camera/set-mode! :first-person {:pos (fbl.ent/get-pos player-id)
                                             :yaw player-yaw :pitch -0.12}))))
  (when cam-first-person
    (def p (fbl.ent/get-pos player-id))
    (fbl.camera/update! {:pos [(p 0) (+ (p 1) 0.8) (p 2)] :yaw player-yaw :pitch -0.12})))

(defn melee-pulse! []
  (when (fbl.input/just-pressed? :pulse)
    (def p (fbl.ent/get-pos player-id))
    (def chest [(p 0) (+ (p 1) 0.3) (p 2)])
    (each e (fbl.phys/overlap-sphere chest pulse-radius)
      (when (get enemy-set e)
        (def ep (fbl.ent/get-pos e))
        (def [nx nz] (unit-xz (- (ep 0) (p 0)) (- (ep 2) (p 2))
                              (planar-dist ep (p 0) (p 2))))
        (damage-enemy! e pulse-dmg (* pulse-kick nx) (* pulse-kick nz))))
    (set pulse-ring pulse-frames)
    (set punch-pose punch-pose-frames)))

(defn beam-fire! []
  (when (fbl.input/just-pressed? :shoot)
    (def ray (fbl.camera/screen-ray))
    (def from (ray :pos))
    (def dir (ray :dir))
    (def to [(+ (from 0) (* (dir 0) beam-range))
             (+ (from 1) (* (dir 1) beam-range))
             (+ (from 2) (* (dir 2) beam-range))])
    (var end to)
    (if-let [hit (fbl.phys/raycast from to)]
      (do
        (set end (hit :pos))
        (def e (hit :body))
        (when (and e (get enemy-set e))
          (def ep (fbl.ent/get-pos e))
          (def [nx nz] (unit-xz (- (ep 0) (from 0)) (- (ep 2) (from 2))
                                (planar-dist ep (from 0) (from 2))))
          (damage-enemy! e beam-dmg (* pulse-kick nx) (* pulse-kick nz))))
      nil)
    (array/clear beam-from)
    (array/concat beam-from from)
    (array/clear beam-to)
    (array/concat beam-to end)
    (set beam-t beam-frames)))

(defn pickups! []
  (def p (fbl.ent/get-pos player-id))
  (each e (fbl.phys/overlap-sphere p pickup-radius)
    (when (get orb-set e)
      (def d (fbl.ent/data player-id))
      (put d :hp (min player-hp (+ (or (d :hp) 0) orb-heal)))
      (put orb-set e nil)
      (fbl.phys/body-remove! e))))

(defn contacts! [dt]
  (when (> pcd 0)
    (set pcd (max 0 (- pcd dt))))
  (when (<= pcd 0)
    (def p (fbl.ent/get-pos player-id))
    (var closest nil)
    (var cd 999)
    (each e (fbl.phys/overlap-sphere p contact-radius)
      (when (get enemy-set e)
        (def ep (fbl.ent/get-pos e))
        (def d (planar-dist ep (p 0) (p 2)))
        (when (< d cd)
          (set cd d)
          (set closest e))))
    (when closest
      (set pcd contact-cd)
      (hurt-player! contact-dmg)
      # shove the player away from the attacker
      (def ep (fbl.ent/get-pos closest))
      (def [nx nz] (unit-xz (- (p 0) (ep 0)) (- (p 2) (ep 2)) cd))
      (def v (fbl.phys/character-velocity player-id))
      (fbl.phys/character-set-velocity! player-id
                                        [(* 5 nx) (max (v 1) 1.5) (* 5 nz)]))))

(defn hazard-poll! [dt]
  (def haz hazard-center)
  (when (sense-contains? [(haz 0) 1.0 (haz 2)]
                         hazard-radius player-id)
    (set hazard-timer (+ hazard-timer dt))
    (when (>= hazard-timer hazard-interval)
      (set hazard-timer 0)
      (hurt-player! hazard-dmg))))

# --- enemies, projectiles, turret ---

(defn move-along! [e]
  (def id (e :id))
  (def pos (fbl.ent/get-pos id))
  (def path (e :path))
  (def n (length path))
  (var wp (e :wp))
  (var vx 0)
  (var vz 0)
  (when (< wp n)
    (def target (path wp))
    (def dx (- (target 0) (pos 0)))
    (def dz (- (target 2) (pos 2)))
    (def l (math/sqrt (+ (* dx dx) (* dz dz))))
    (if (< l 0.5)
      (put e :wp (+ wp 1))
      (do
        (set vx (* enemy-speed (/ dx l)))
        (set vz (* enemy-speed (/ dz l))))))
  # keep the falling component (set-velocity! writes all three axes)
  (def vy (get (fbl.phys/body-velocity id) 1))
  (fbl.phys/set-velocity! id [vx vy vz]))

(defn step-enemy! [e]
  (def id (e :id))
  (def d (fbl.ent/data id))
  (def stun (or (d :stun) 0))
  (if (> stun 0)
    (put d :stun (- stun 1))
    (if (sense-contains? (fbl.ent/get-pos id) enemy-aggro player-id)
      (do
        (put e :repath (- (or (e :repath) 0) 1))
        (when (<= (e :repath) 0)
          (put e :path (or (fbl.nav/find-path (fbl.ent/get-pos id)
                                              (fbl.ent/get-pos player-id))
                           @[]))
          (put e :wp 1)
          (put e :repath enemy-repath))
        (move-along! e))
      (do
        # idle: damp horizontal drift, keep the fall
        (def v (fbl.phys/body-velocity id))
        (fbl.phys/set-velocity! id [0 (v 1) 0])))))

(defn filter-dead!
  "Drop ids gone from the membership set or already torn down."
  [list set-into]
  (var i (length list))
  (while (> i 0)
    (-- i)
    (def id (get list i))
    (when (or (nil? (get set-into id)) (not (fbl.ent/alive? id)))
      (array/remove list i))))

(defn scrub-set!
  "Drop keys whose entity no longer exists. Incremental GC for the
  membership sets: teardowns the script did not cause (origin cleanup,
  netrepl removal) leak keys into them, and the filters only shrink
  the lists."
  [t]
  (each k (keys t)
    (unless (fbl.ent/alive? k)
      (put t k nil))))

(defn filter-dead-enemies! []
  (var i (length enemies))
  (while (> i 0)
    (-- i)
    (def e (get enemies i))
    (def id (e :id))
    (when (or (nil? (get enemy-set id)) (not (fbl.ent/alive? id)))
      (array/remove enemies i))))

(defn step-projectiles! []
  (var i (length projectiles))
  (while (> i 0)
    (-- i)
    (def id (get projectiles i))
    (def d (fbl.ent/data id))
    (def t (- (or (d :t) projectile-life) 1))
    (var dead (< t 0))
    (put d :t t)
    (when (not dead)
      # the projectile itself is the sensor: proximity poll vs player
      (when (sense-contains? (fbl.ent/get-pos id) projectile-blast player-id)
        (hurt-player! projectile-dmg)
        (set dead true)))
    (if dead
      (do (array/remove projectiles i)
          (fbl.phys/body-remove! id))
      (fbl.draw/sphere! (fbl.ent/get-pos id) 0.2 col-shot))))

(defn step-turret! [dt]
  (def tp turret-pos)
  (fbl.draw/line! [(tp 0) 1.4 (tp 2)] [(tp 0) 2.1 (tp 2)] col-barrel)
  (when (> turret-cd 0)
    (set turret-cd (max 0 (- turret-cd dt))))
  (when (<= turret-cd 0)
    (set turret-cd turret-interval)
    (def p (fbl.ent/get-pos player-id))
    (def eye [(p 0) (+ (p 1) 0.5) (p 2)])
    (def muzzle [(tp 0) 1.9 (tp 2)])
    (def dx (- (eye 0) (muzzle 0)))
    (def dy (- (eye 1) (muzzle 1)))
    (def dz (- (eye 2) (muzzle 2)))
    (def d (math/sqrt (+ (* dx dx) (* dy dy) (* dz dz))))
    (when (< d turret-range)
      # blocked when something stands between turret and player
      (def blocked
        (if-let [hit (fbl.phys/raycast muzzle eye)]
          (< (hit :dist) (- d 0.4))
          false))
      (when (not blocked)
        (def id (fbl.phys/body-add!
                  {:origin :projectiles :shape {:kind :sphere :size [0.2]}
                   :pos muzzle :mass 1 :restitution 0.3}))
        (fbl.phys/set-velocity!
          id [(* turret-shot (/ dx d))
              (+ (* turret-shot (/ dy d)) 1.2)
              (* turret-shot (/ dz d))])
        (array/push projectiles id)))))

# --- director: the game hook owns the wave tick ---

(defn wave-director [arg]
  (when (and running (> wave-cd 0))
    (set wave-cd (- wave-cd (arg :delta))))
  # next wave when the field is clear
  (when (and running (<= wave-cd 0) (empty? enemies))
    (set wave (+ wave 1))
    (set wave-cd wave-idle)
    (spawn-wave!)))

# --- per-frame decay + lights + robot animation ---

(defn decay-frame! [dt]
  (when (> hurt-timer 0) (set hurt-timer (max 0 (- hurt-timer dt))))
  (when (> pulse-ring 0) (set pulse-ring (- pulse-ring 1)))
  (when (> punch-pose 0) (set punch-pose (- punch-pose 1)))
  (when (> beam-t 0) (set beam-t (- beam-t 1)))
  (set light-t (+ light-t dt))
  (when point-light
    (fbl.render/light-set! point-light
                           {:intensity (+ 0.5 (* 0.25 (math/sin (* 2 light-t))))})))

# --- drawing ---

(defn enemy-color [id]
  (def hp (or (get (fbl.ent/data id) :hp) enemy-hp))
  (mix-color col-good col-hurt (/ hp enemy-hp)))

(defn draw-aim! []
  # pointer picking: screen ray down to the floor plane
  (def ray (fbl.camera/screen-ray))
  (def d (ray :dir))
  (def p (ray :pos))
  (when (< (d 1) -0.001)
    (def t (/ (- 0 (p 1)) (d 1)))
    (def x (+ (p 0) (* t (d 0))))
    (def z (+ (p 2) (* t (d 2))))
    (when (and (< (math/abs x) floor-half-x) (< (math/abs z) floor-half-z))
      (fbl.draw/sphere-wires! [x 0.05 z] 0.35 col-aim))))

(defn draw-scene [frame]
  (fbl.draw/grid! 24 2)
  # hazard pad: red disc + ring
  (def haz hazard-center)
  (fbl.draw/plane! [(haz 0) 0.03 (haz 2)]
                   [hazard-radius hazard-radius] col-hazard)
  (fbl.draw/sphere-wires! [(haz 0) 0.05 (haz 2)]
                          hazard-radius col-hazard-wire)
  (each w walls
    (fbl.draw/cube-wires! [(w 0) (w 1) (w 2)] [(w 3) (w 4) (w 5)] col-wall))
  # crates tumble with their body rotation
  (each id crates
    (def p (fbl.phys/body-pos id))
    (def r (fbl.phys/body-rot id))
    (fbl.draw/cube! p [crate-half crate-half crate-half] col-crate r)
    (fbl.draw/cube-wires! p [crate-half crate-half crate-half] col-crate-wire r))
  (fbl.draw/cylinder! turret-pos 0.75 0.7 col-turret)
  # enemies: sphere tinted by hp, remaining path polyline behind it
  (each e enemies
    (def id (e :id))
    (def p (fbl.ent/get-pos id))
    (fbl.draw/sphere! p 0.55 (enemy-color id))
    (def path (e :path))
    (var i (e :wp))
    (while (< (+ i 1) (length path))
      (fbl.draw/line! (path i) (path (+ i 1)) (enemy-color id))
      (++ i)))
  # orbs pulse with the frame counter
  (each id orbs
    (def p (fbl.phys/body-pos id))
    (fbl.draw/sphere! p (+ 0.25 (* 0.06 (math/sin (/ frame 8)))) col-orb))
  # the mesh entity IS the player body; a red ring flashes on hits
  (when (and player-id (> hurt-timer 0))
    (def p (fbl.ent/get-pos player-id))
    (fbl.draw/sphere-wires! p 0.9 col-hurt))
  # pulse ring + beam flash
  (when (and player-id (> pulse-ring 0))
    (def p (fbl.ent/get-pos player-id))
    (def t (/ pulse-ring pulse-frames))
    (fbl.draw/sphere-wires! p (+ 0.4 (* pulse-radius (- 1 t))) col-pulse))
  (when (> beam-t 0)
    (fbl.draw/line! beam-from beam-to col-beam)
    (fbl.draw/sphere! beam-to 0.25 col-beam))
  (draw-aim!))

# --- HUD ---

(defn hp-bar [hp]
  (def full (math/floor (/ hp 10)))
  (string (string/repeat "|" full) (string/repeat "-" (- 10 full))))

(defn draw-hud []
  (def d (fbl.ent/data player-id))
  (def hp (or (d :hp) player-hp))
  (def hud-color (if (> hurt-timer 0) col-hurt col-hud))
  (fbl.draw/text!
    "combat: wasd move, space jump, E pulse, click beam, C camera, P pause, Q quit"
    12 10 15 col-hud)
  (fbl.draw/text! (string "kills: " kills) 12 30 18 hud-color)
  (fbl.draw/text! (string "wave " wave "  enemies " (length enemies)) 12 54 16 col-hud)
  (fbl.draw/text! (string "HP " (hp-bar hp)) 12 78 18 hud-color)
  (def s (fbl.render/stats))
  (fbl.draw/text! (string "FPS " (s :fps) " frame " (fbl.game/frame)) 12 102 14 col-hud))

(defn hud-update [arg]
  (when (and player-id running)
    (draw-hud)
    # the pause scene scales :arena to a stop; popping restores it
    (when (fbl.input/just-pressed? :pause)
      (if paused
        (do (fbl.scene/pop!) (set paused false))
        (do (fbl.scene/push! :pause) (set paused true))))
    (when (fbl.input/just-pressed? :quit)
      (fbl.game/quit))))

# --- scene lifecycle ---

(defn arena-destroy! []
  (set running false)
  (set paused false)
  (fbl.camera/set-mode! :orbit {:center [0 2 0] :distance 45})
  (when point-light (fbl.render/light-remove! point-light))
  (when spot-light (fbl.render/light-remove! spot-light))
  (set point-light nil)
  (set spot-light nil)
  (set robot-h nil)
  (set player-mesh nil)
  (each origin [:level :player :enemies :crates :projectiles :orbs]
    (fbl.ent/remove-by-origin! origin))
  (array/clear enemies)
  (array/clear orbs)
  (array/clear projectiles)
  (array/clear crates)
  (clear-table! enemy-set)
  (clear-table! orb-set)
  (set player-id nil)
  (fbl.scene/set-delta-factor! :arena 1))

(defn arena-create! []
  (set running true)
  (spawn-level!)
  (spawn-player!)
  (set wave 1)
  (set wave-cd wave-idle)
  (spawn-wave!)
  (fbl.game/set-update! wave-director)
  (fbl.camera/set-mode! :follow {:target player-id :offset follow-offset :lerp follow-lerp})
  (fbl.scene/push! :hud))

(defn arena-step [arg]
  (def dt (arg :delta))
  (def frame (arg :frame))
  (move-player!)
  (camera-toggle!)
  (update-player-mesh!)
  (melee-pulse!)
  (beam-fire!)
  # deaths from this frame's attacks leave the step lists first
  (filter-dead-enemies!)
  (filter-dead! orbs orb-set)
  (scrub-set! enemy-set)
  (scrub-set! orb-set)
  (pickups!)
  (hazard-poll! dt)
  (contacts! dt)
  (each e enemies (step-enemy! e))
  (step-projectiles!)
  (step-turret! dt)
  (decay-frame! dt)
  (draw-scene frame))

(defn arena-update [arg]
  (when (and player-id running)
    (arena-step arg)))

(fbl.scene/register!
  {:arena {:create arena-create!
           :update arena-update
           :destroy arena-destroy!}
   :hud {:depends [:arena]
         :create (fn [] nil)
         :update hud-update
         :destroy (fn [] nil)}
   :pause {:create (fn []
                     (fbl.scene/set-delta-factor! :arena 0)
                     (print "combat: paused"))
           :update (fn [arg] (fbl.draw/text! "PAUSED" 560 20 24 col-hurt))
           :destroy (fn [] (fbl.scene/set-delta-factor! :arena 1))}
   :gameover {:create (fn [] nil)
              :update (fn [arg]
                        (fbl.draw/text! "YOU DIED" 520 160 42 col-hurt)
                        (fbl.draw/text! (string "final kills: " kills) 520 220 22 col-hud)
                        (fbl.draw/text! "R restarts" 520 250 18 col-hud)
                        (when (fbl.input/just-pressed? :restart)
                          (fbl.scene/switch! :arena)))
              :destroy (fn [] nil)}})

(fbl.scene/switch! :arena)

(print "combat scripts ok: janet " janet/version)
