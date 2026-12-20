(import entities/enemy :as enemy)
(import fx :as fx)
(import scenes/arena :as arena)
(import scenes/debug :as debug)
(import scenes/hud :as hud)
(import scenes/round :as round)
(import scenes/settings :as settings)
(import fbl/game :as fbl.game)
(import fbl/input :as fbl.input)
(import fbl/keys :as fbl.keys)
(import fbl/scene :as fbl.scene)

(def round-state @{})
(def tuning @{:walk-speed 4.2 :agent-speed 2.6 :punch-reach 2.15 :knockback 26})
(var arena-rig nil)
(var debug-active false)
(var settings-active false)

(fbl.input/configure!
  {:key->action {fbl.keys/w :forward fbl.keys/a :left fbl.keys/s :back fbl.keys/d :right
                 fbl.keys/space :jump fbl.keys/r :restart fbl.keys/b :debug fbl.keys/g :settings
                 fbl.keys/p :pause fbl.keys/f :fog fbl.keys/l :lens
                 fbl.keys/up :fog-up fbl.keys/down :fog-down
                 fbl.keys/one :res-25 fbl.keys/two :res-50 fbl.keys/three :res-100 fbl.keys/four :res-200
                 fbl.keys/minus :fps-down fbl.keys/equal :fps-up
                 fbl.keys/left-bracket :ui-scale-down fbl.keys/right-bracket :ui-scale-up}
   :button->action {fbl.keys/mouse-left :punch}})
(fbl.scene/register!
  {:arena {:create (fn []
                     (set arena-rig (arena/create! enemy/radius))
                     (fx/create!))
           :destroy (fn []
                      (fx/destroy!)
                      (arena/destroy! arena-rig))}
   :round {:depends [:arena]
           :create (fn [] (round/create! round-state))
           :update (fn [frame] (round/update! round-state (frame :delta) tuning))
           :destroy (fn [] (round/destroy! round-state))}
   :hud {:depends [:round]
         :create (fn [] (hud/create!))
         :update (fn [_]
                   (hud/draw! round-state)
                   (when (fbl.input/just-pressed? :pause)
                     (let [paused (not (round-state :paused))]
                       (put round-state :paused paused)
                       (fbl.game/set-time-scale! (if paused 0 1))))
                   (when (fbl.input/just-pressed? :debug)
                     (if debug-active (fbl.scene/pop!) (fbl.scene/push! :debug)))
                   (when (fbl.input/just-pressed? :settings)
                     (if settings-active (fbl.scene/pop!) (fbl.scene/push! :settings))))
         :destroy (fn [] (hud/destroy!))}
   :settings {:depends [:round]
              :create (fn [] (set settings-active true))
              :update (fn [_] (settings/draw!) (settings/input!))
              :destroy (fn [] (set settings-active false))}
   :debug {:depends [:round]
           :create (fn [] (set debug-active true))
           :update (fn [_] (debug/draw! round-state tuning))
           :destroy (fn [] (set debug-active false))}}
  {:start-only [:arena :round :hud]})
