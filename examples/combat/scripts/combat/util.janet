# combat/util.janet — small pure helpers shared by the game modules:
# ground-plane math, color blending, entity-set GC. Imports the fbl
# namespaces only for the editor (the engine binds them at boot).

(import fbl/ent :as fbl.ent)
(import fbl/phys :as fbl.phys)

(defn planar-distance
  "Ground-plane distance from point [x y z] to the spot (cx cz)."
  [point cx cz]
  (def dx (- (point 0) cx))
  (def dz (- (point 2) cz))
  (math/sqrt (+ (* dx dx) (* dz dz))))

(defn unit-xz-direction
  "Ground-plane direction (dx dz) normalized over its own length."
  [dx dz length]
  (if (> length 0.0001) [(/ dx length) (/ dz length)] [0 0]))

(defn mix-colors
  "Blend start-color into end-color by blend (0 keeps start)."
  [start-color end-color blend]
  [(+ (* (end-color 0) blend) (* (start-color 0) (- 1 blend)))
   (+ (* (end-color 1) blend) (* (start-color 1) (- 1 blend)))
   (+ (* (end-color 2) blend) (* (start-color 2) (- 1 blend)))])

(defn yaw-to-quaternion
  "Rotation quaternion around +Y for a yaw angle (0 faces +z)."
  [yaw]
  [0 (math/sin (/ yaw 2)) 0 (math/cos (/ yaw 2))])

(defn entity-sensed?
  "Does the sphere at pos overlap this entity id? (sensor poll)"
  [pos radius entity-id]
  (var found false)
  (each hit (fbl.phys/overlap-sphere pos radius)
    (when (= hit entity-id) (set found true)))
  found)

(defn clear-table!
  "Drop every key of a table (arena teardown)."
  [table]
  (each key (keys table) (put table key nil)))

(defn filter-dead-ids!
  "Drop list ids absent from the id-set or already torn down. The list
  GC gives same-frame safety; the set scrub below catches teardowns
  the script did not cause."
  [id-list id-set]
  (var index (length id-list))
  (while (> index 0)
    (-- index)
    (def id (get id-list index))
    (when (or (nil? (get id-set id)) (not (fbl.ent/alive? id)))
      (array/remove id-list index))))

(defn scrub-dead-keys!
  "Delete set keys whose entity no longer exists — the incremental GC
  for membership sets: teardowns the script did not cause (origin
  cleanup, netrepl removal) leak keys into them. O(live set) per pass."
  [id-set]
  (each key (keys id-set)
    (unless (fbl.ent/alive? key)
      (put id-set key nil))))
