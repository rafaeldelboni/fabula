# combat/player.janet — the player: pointer aim, camera-relative
# movement, camera modes, and the skinned mesh entity that mirrors the
# controller pose with its animation state machine. The controller is
# a CharacterVirtual; the mesh entity is script-owned (anim poses are
# asset-scoped, one animated entity per handle).

(import fbl/camera :as fbl.camera)
(import fbl/ent :as fbl.ent)
(import fbl/input :as fbl.input)
(import fbl/phys :as fbl.phys)
(import fbl/render :as fbl.render)
(import combat/config :as cfg)
(import combat/state :as world)
(import combat/util :as util)

# Camera-relative movement basis from the published camera pose
# (same as the physics-shapes port).
(defn camera-basis []
  (def camera-position (fbl.camera/pos))
  (def camera-target (fbl.camera/target))
  (def to-target-x (- (camera-target 0) (camera-position 0)))
  (def to-target-z (- (camera-target 2) (camera-position 2)))
  (def planar-length
    (math/sqrt (+ (* to-target-x to-target-x)
                  (* to-target-z to-target-z))))
  (if (> planar-length 0.0001)
    (let [forward-x (/ to-target-x planar-length)
          forward-z (/ to-target-z planar-length)]
      [forward-x forward-z (- forward-z) forward-x])
    [0 -1 1 0]))

(defn update-pointer-aim!
  "Aim from the pointer: the screen ray down to the ground plane gives
  the aim marker and the facing that the body rotation and the punch
  cone follow."
  []
  (def world-table world/state)
  (put world-table :aim-on-ground false)
  (def pointer-ray (fbl.camera/screen-ray))
  (def ray-origin (pointer-ray :pos))
  (def ray-direction (pointer-ray :dir))
  (when (< (ray-direction 1) -0.001)
    (def ground-factor (/ (- 0 (ray-origin 1)) (ray-direction 1)))
    (def ground-x (+ (ray-origin 0) (* ground-factor (ray-direction 0))))
    (def ground-z (+ (ray-origin 2) (* ground-factor (ray-direction 2))))
    (when (and (< (math/abs ground-x) cfg/floor-half-width)
               (< (math/abs ground-z) cfg/floor-half-length))
      (put world-table :aim-marker [ground-x ground-z])
      (put world-table :aim-on-ground true)
      (when-let [player-id (world-table :player-id)]
        (def player-pos (fbl.ent/get-pos player-id))
        (put world-table :aim-yaw
             (math/atan2 (- ground-x (player-pos 0))
                         (- ground-z (player-pos 2))))))))

(defn spawn-player! []
  (def player-id
    (fbl.phys/character-new!
      {:origin :player :pos cfg/player-spawn
       :half-height 0.5 :radius 0.3
       :max-slope-deg 50 :mass 20 :max-strength 300}))
  (put (fbl.ent/data player-id) :hp cfg/player-max-hp)
  (put world/state :player-id player-id)
  # The controller body is invisible; the mesh entity mirrors its pose
  # (anim-frame! poses are asset-scoped: one animated entity per handle).
  (when-let [handle (world/state :robot-handle)]
    (def spawn-point cfg/player-spawn)
    (put world/state :player-mesh
         (fbl.ent/new! :player
                       {:mesh handle
                        :pos [(spawn-point 0) (- (spawn-point 1) cfg/robot-feet-drop) (spawn-point 2)]
                        :scale [cfg/robot-scale cfg/robot-scale cfg/robot-scale]}))))

(defn move-player!
  "WASD camera-relative walk, jump while grounded. The body rotation
  and the punch follow the pointer (aim-yaw), not the walk heading."
  []
  (def player-id (world/state :player-id))
  (def [forward-x forward-z right-x right-z] (camera-basis))
  (def forward-input
    (+ (if (fbl.input/pressed? :walk-forward) 1 0)
       (if (fbl.input/pressed? :walk-backward) -1 0)))
  (def strafe-input
    (+ (if (fbl.input/pressed? :strafe-right) 1 0)
       (if (fbl.input/pressed? :strafe-left) -1 0)))
  (def move-x (+ (* forward-x forward-input) (* right-x strafe-input)))
  (def move-z (+ (* forward-z forward-input) (* right-z strafe-input)))
  (def move-length (math/sqrt (+ (* move-x move-x) (* move-z move-z))))
  (put world/state :player-moving (> move-length 0.0001))
  (var move-direction [0 0])
  (when (world/state :player-moving)
    (set move-direction [(/ move-x move-length) (/ move-z move-length)])
    # first-person camera yaw follows the walk heading
    (put world/state :walk-yaw
         (math/atan2 (move-direction 0) (move-direction 1))))
  (def grounded (fbl.phys/character-on-ground? player-id))
  (put world/state :player-grounded grounded)
  (var vertical-velocity (get (fbl.phys/character-velocity player-id) 1))
  (if (and (fbl.input/just-pressed? :jump) grounded)
    (set vertical-velocity cfg/jump-speed)
    (when grounded (set vertical-velocity 0)))
  (fbl.phys/character-set-velocity!
    player-id
    [(* cfg/walk-speed (move-direction 0))
     vertical-velocity
     (* cfg/walk-speed (move-direction 1))]))

(defn toggle-camera-mode! []
  (def player-id (world/state :player-id))
  (when (fbl.input/just-pressed? :toggle-camera)
    (if (world/state :camera-first-person)
      (do
        (put world/state :camera-first-person false)
        (fbl.camera/set-mode!
          :follow {:target player-id
                   :offset cfg/camera-follow-offset
                   :lerp cfg/camera-follow-lerp}))
      (do
        (put world/state :camera-first-person true)
        (fbl.camera/set-mode!
          :first-person {:pos (fbl.ent/get-pos player-id)
                         :yaw (world/state :walk-yaw) :pitch -0.12}))))
  (when (world/state :camera-first-person)
    (def player-pos (fbl.ent/get-pos player-id))
    (fbl.camera/update!
      {:pos [(player-pos 0) (+ (player-pos 1) 0.8) (player-pos 2)]
       :yaw (world/state :walk-yaw) :pitch -0.12})))

(defn mirror-player-mesh!
  "Slide the mesh entity under the controller each frame and drive the
  animation state machine: punch > jump (one clip loop) > walk > idle.
  The body faces the pointer, twin-stick style."
  []
  (def player-mesh (world/state :player-mesh))
  (def world-table world/state)
  (when player-mesh
    (if (world-table :camera-first-person)
      # park the body out of view (no per-entity hide knob yet)
      (fbl.ent/set-pos! player-mesh [0 -100 0])
      (do
        (def player-pos (fbl.ent/get-pos (world-table :player-id)))
        (fbl.ent/set-pos!
          player-mesh
          [(player-pos 0) (- (player-pos 1) cfg/robot-feet-drop) (player-pos 2)])
        (fbl.ent/set-rot! player-mesh (util/yaw-to-quaternion (world-table :aim-yaw)))
        # animation state: punch > jump > walk > idle
        (var wanted-anim cfg/anim-idle)
        (cond
          (> (world-table :punch-pose-frames) 0)
          (set wanted-anim cfg/anim-punch)
          (not (world-table :player-grounded))
          (set wanted-anim cfg/anim-jump)
          (world-table :player-moving)
          (set wanted-anim cfg/anim-walk))
        (when (not= wanted-anim (world-table :player-anim-index))
          (put world-table :player-anim-index wanted-anim)
          # restart the clip (one counter wraps at the active anim's
          # length; a carried-over counter would land mid-clip)
          (put world-table :player-pose-accumulator 0)
          (put world-table :player-anim-frame 0))
        # pose advance in half-frame units: walk/idle one clip frame per
        # rendered frame, punch double speed, jump half speed so its
        # single loop spans the airtime
        (var pose-advance cfg/pose-advance-walk)
        (when (= wanted-anim cfg/anim-punch)
          (set pose-advance cfg/pose-advance-punch))
        (when (= wanted-anim cfg/anim-jump)
          (set pose-advance cfg/pose-advance-jump))
        (put world-table :player-pose-accumulator
             (+ pose-advance (world-table :player-pose-accumulator)))
        (var pose-frame (div (world-table :player-pose-accumulator) 2))
        # one-shot clips hold their last pose instead of looping
        (when (= wanted-anim cfg/anim-jump)
          (set pose-frame (min pose-frame cfg/anim-jump-frame-length)))
        (when (= wanted-anim cfg/anim-punch)
          (set pose-frame (min pose-frame cfg/punch-pose-frame-limit)))
        (put world-table :player-anim-frame pose-frame)
        (fbl.render/anim-frame!
          (world-table :robot-handle)
          (world-table :player-anim-index)
          (world-table :player-anim-frame))))))
