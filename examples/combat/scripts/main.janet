# combat: the protocol proof target — combat + score, now split into
# game modules to show the import story (docs/scripting.md "Modules"):
# one scripts root, combat/config (pure data), combat/state (the
# shared component map), combat/util, combat/level, combat/player,
# combat/fight, combat/enemies and combat/draw one-way on top of them
# — main binds it together as thin scene defs. Hot reload covers the
# whole set: every module here lives under the scripts root, so a
# reload drops and re-evaluates them and the fresh register! rebinds.
#
# The paths the protocol leaves to scripts: sensor/trigger polls over
# fbl.phys/overlap-sphere (hazard zone, frontal punch cone, pickups,
# projectile proximity, enemy aggro, mob separation), health in
# fbl.ent/data on both sides, impulse knockback with a stun window,
# the score HUD in fbl.draw/text!, and fbl.ent/alive? scrubbing stale
# ids from script lists. The player body is the robot.glb skinned
# mesh: a script-owned mesh entity mirrors the controller pose and an
# idle/walk/jump/punch animation state machine drives it; the body and
# the punch follow the pointer (twin-stick style), the walk cycle
# plays while moving.
#
# Controls: WASD move, Space jump, E punch, click beam, C camera,
# P pause, R restart (game over), Q quit.

(import fbl/draw :as fbl.draw)
(import fbl/ent :as fbl.ent)
(import fbl/game :as fbl.game)
(import fbl/input :as fbl.input)
(import fbl/phys :as fbl.phys)
(import fbl/render :as fbl.render)
(import fbl/scene :as fbl.scene)
(import combat/config :as cfg)
(import combat/draw :as vis)
(import combat/enemies :as mobs)
(import combat/fight :as fight)
(import combat/level :as lvl)
(import combat/player :as player)
(import combat/state :as world)
(import combat/util :as util)

(fbl.input/configure
  {:key->action {87 :walk-forward 83 :walk-backward 65 :strafe-left 68 :strafe-right
                 32 :jump 69 :punch 67 :toggle-camera 80 :pause 82 :restart 81 :quit}
   :button->action {0 :shoot}
   :axis-index->action {6 :punch}})

# --- per-frame decay: combat timers + the pulsing arena light ---

(defn decay-frame! [dt]
  (def world-table world/state)
  (when (> (world-table :hurt-flash) 0)
    (put world-table :hurt-flash (max 0 (- (world-table :hurt-flash) dt))))
  (when (> (world-table :pulse-ring-frames) 0)
    (put world-table :pulse-ring-frames
         (- (world-table :pulse-ring-frames) 1)))
  (when (> (world-table :punch-pose-frames) 0)
    (put world-table :punch-pose-frames
         (- (world-table :punch-pose-frames) 1)))
  (when (> (world-table :beam-flash-frames) 0)
    (put world-table :beam-flash-frames
         (- (world-table :beam-flash-frames) 1)))
  (put world-table :light-phase (+ (world-table :light-phase) dt))
  (when-let [point-light-id (world-table :point-light-id)]
    (fbl.render/light-set!
      point-light-id
      {:intensity (+ 0.5 (* 0.25
                            (math/sin (* 2 (world-table :light-phase)))))})))

# --- HUD ---

(defn hp-bar [hp]
  (def full-cells (math/floor (/ hp 10)))
  (string (string/repeat "|" full-cells)
          (string/repeat "-" (- 10 full-cells))))

(defn draw-hud []
  (def world-table world/state)
  (def player-data (fbl.ent/data (world-table :player-id)))
  (def hp (or (player-data :hp) cfg/player-max-hp))
  (def hud-color
    (if (> (world-table :hurt-flash) 0) cfg/color-hurt cfg/color-hud))
  (fbl.draw/text!
    "combat: wasd move, space jump, E punch, click beam, C camera, P pause, Q quit"
    12 10 15 cfg/color-hud)
  (fbl.draw/text! (string "kills: " (world-table :kill-count)) 12 30 18 hud-color)
  (fbl.draw/text!
    (string "wave " (world-table :wave-number)
            "  enemies " (length (world-table :enemy-list)))
    12 54 16 cfg/color-hud)
  (fbl.draw/text! (string "HP " (hp-bar hp)) 12 78 18 hud-color)
  (def stats (fbl.render/stats))
  (fbl.draw/text!
    (string "FPS " (stats :fps) " frame " (fbl.game/frame))
    12 102 14 cfg/color-hud))

(defn hud-update [tick]
  (def world-table world/state)
  (when (and (world-table :player-id) (world-table :scene-active))
    (draw-hud)
    # the pause scene scales :arena to a stop; popping restores it
    (when (fbl.input/just-pressed? :pause)
      (if (world-table :hud-paused)
        (do (fbl.scene/pop!) (put world-table :hud-paused false))
        (do (fbl.scene/push! :pause) (put world-table :hud-paused true))))
    (when (fbl.input/just-pressed? :quit)
      (fbl.game/quit))))

# --- arena lifecycle ---

(defn arena-create! []
  (def world-table world/state)
  (put world-table :scene-active true)
  (put world-table :hud-paused false)
  (lvl/spawn-level!)
  (player/spawn-player!)
  (put world-table :wave-number 1)
  (put world-table :wave-cooldown cfg/wave-idle-seconds)
  (mobs/spawn-wave!)
  (fbl.game/set-update! mobs/run-wave-director!)
  (fbl.camera/set-mode!
    :follow {:target (world-table :player-id)
             :offset cfg/camera-follow-offset
             :lerp cfg/camera-follow-lerp})
  (fbl.scene/push! :hud))

(defn arena-destroy! []
  (def world-table world/state)
  (put world-table :scene-active false)
  (put world-table :hud-paused false)
  (fbl.camera/set-mode! :orbit {:center [0 2 0] :distance 45})
  (when-let [point-light-id (world-table :point-light-id)]
    (fbl.render/light-remove! point-light-id))
  (when-let [spot-light-id (world-table :spot-light-id)]
    (fbl.render/light-remove! spot-light-id))
  (put world-table :point-light-id nil)
  (put world-table :spot-light-id nil)
  (put world-table :robot-handle nil)
  (put world-table :player-mesh nil)
  (each origin [:level :player :enemies :crates :projectiles :orbs]
    (fbl.ent/remove-by-origin! origin))
  (array/clear (world-table :enemy-list))
  (array/clear (world-table :orb-list))
  (array/clear (world-table :projectile-list))
  (array/clear (world-table :crate-list))
  (util/clear-table! (world-table :enemy-id-set))
  (util/clear-table! (world-table :orb-id-set))
  (put world-table :player-id nil)
  (fbl.scene/set-delta-factor! :arena 1))

(defn arena-step [tick]
  (def dt (tick :delta))
  (def frame (tick :frame))
  (player/update-pointer-aim!)
  (player/move-player!)
  (player/toggle-camera-mode!)
  (player/mirror-player-mesh!)
  (fight/melee-punch!)
  (fight/fire-beam!)
  # attacks remove enemies mid-frame; GC before the step loop reads
  # them (pickups remove orbs right after, so their GC pass runs there)
  (mobs/enemies-gc!)
  (fight/collect-pickups!)
  (fight/orbs-gc!)
  (fight/poll-hazard! dt)
  (fight/apply-contact-damage! dt)
  (mobs/pursue-all!)
  (mobs/step-projectiles! dt)
  (mobs/step-turret! dt)
  (decay-frame! dt)
  (vis/draw-scene!))

(defn arena-update [tick]
  (def world-table world/state)
  (when (and (world-table :player-id) (world-table :scene-active))
    (arena-step tick)))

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
           :update (fn [tick]
                     (fbl.draw/text! "PAUSED" 560 20 24 cfg/color-hurt))
           :destroy (fn [] (fbl.scene/set-delta-factor! :arena 1))}
   :gameover {:create (fn [] nil)
              :update (fn [tick]
                        (fbl.draw/text! "YOU DIED" 520 160 42 cfg/color-hurt)
                        (fbl.draw/text!
                          (string "final kills: " (world/state :kill-count))
                          520 220 22 cfg/color-hud)
                        (fbl.draw/text! "R restarts" 520 250 18 cfg/color-hud)
                        (when (fbl.input/just-pressed? :restart)
                          (fbl.scene/switch! :arena)))
              :destroy (fn [] nil)}})

(fbl.scene/switch! :arena)

(print "combat scripts ok: janet " janet/version)
