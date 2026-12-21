(import entities/player :as player)
(import scenes/arena :as arena)
(import ui :as ui)
(import fbl/draw :as fbl.draw)
(import fbl/ent :as fbl.ent)
(import fbl/render :as fbl.render)

(def- hud-color [232 244 246])
(def- muted-color [170 190 205])
(def- score-color [255 210 140])
(def- panel-color [12 20 28 200])
(def- panel-border [72 102 121])
(def- win-color [147 241 183])
(def- lose-color [255 146 128])
(def- radar-size 150)

(var radar-rt nil)

(defn create!
  "Load the HUD's font and UI scale resources."
  []
  (ui/load!)
  (set radar-rt (fbl.render/create-render-texture! [radar-size radar-size])))

(defn destroy!
  "Release the HUD's font and reset the UI scale."
  []
  (when radar-rt (fbl.render/unload-render-texture! radar-rt))
  (set radar-rt nil)
  (ui/unload!))

(defn- world-to-radar [pos]
  (let [extent (* 2 arena/size)
        x (pos 0)
        z (pos 2)]
    [(* radar-size (+ 0.5 (/ x extent)))
     (* radar-size (+ 0.5 (/ z extent)))]))

(defn- draw-radar! [state]
  (when radar-rt
    (let [x 880
          y 12
          blocker-px (* (/ 1.25 (* 2 arena/size)) radar-size)]
      (fbl.draw/rectangle! [x y radar-size radar-size] panel-color)
      (fbl.draw/begin-target! radar-rt [10 16 24 220])
      (fbl.draw/rectangle-wires! [2 2 (- radar-size 4) (- radar-size 4)] panel-border)
      (each pos arena/blockers
        (let [[rx rz] (world-to-radar pos)]
          (fbl.draw/rectangle! [(- rx (* 0.5 blocker-px))
                                (- rz (* 0.5 blocker-px))
                                blocker-px blocker-px]
                               [68 90 106])))
      (each spawn arena/spawns
        (let [[sx sz] (world-to-radar spawn)]
          (fbl.draw/rectangle-wires! [(- sx 2) (- sz 2) 4 4] [60 80 96])))
      (each enemy (state :enemies)
        (let [[ex ez] (world-to-radar (fbl.ent/get-pos enemy))]
          (fbl.draw/circle! [ex ez] 3 lose-color)))
      (let [[px pz] (world-to-radar (fbl.ent/get-pos (state :player)))]
        (fbl.draw/circle! [px pz] 4 win-color))
      (fbl.draw/end-target!)
      (fbl.draw/texture! radar-rt [x y] {:size [radar-size radar-size]})
      (fbl.draw/rectangle-wires! [x y radar-size radar-size] panel-border))))

(defn draw!
  "Draw the round score, controls, result, and reticle."
  [state]
  (let [health ((fbl.ent/data (state :player)) :health)]
    (fbl.draw/rectangle! [16 12 860 116] panel-color)
    (fbl.draw/rectangle-wires! [16 12 860 116] panel-border)
    (ui/draw-text! (string "Health  " health "/" player/max-health) 30 20 24 hud-color)
    (ui/draw-text! (string "Score  " (state :score) "/" (length arena/spawns)) 30 52 24 score-color)
    (ui/draw-text! "WASD Move   Space Jump   Left click Punch   P Pause   R Restart   B Debug   G Graphics"
                   30 86 16 muted-color)
    (case (state :result)
      :won (do
             (fbl.draw/rectangle! [16 140 470 46] panel-color)
             (fbl.draw/rectangle-wires! [16 140 470 46] win-color)
             (ui/draw-text! "Arena cleared. Press R to play again." 30 152 22 win-color))
      :lost (do
              (fbl.draw/rectangle! [16 140 470 46] panel-color)
              (fbl.draw/rectangle-wires! [16 140 470 46] lose-color)
              (ui/draw-text! "Robot down. Press R to play again." 30 152 22 lose-color))
      nil)
    (when (state :paused)
      (fbl.draw/rectangle! [16 140 260 46] panel-color)
      (fbl.draw/rectangle-wires! [16 140 260 46] panel-border)
      (ui/draw-text! "Paused — P to resume" 30 152 22 hud-color))
    (when-let [pointer (ui/pointer-units)]
      (fbl.draw/circle-wires! pointer 7 [0 0 0])
      (fbl.draw/circle-wires! pointer 6 [245 245 245]))
    (draw-radar! state)))
