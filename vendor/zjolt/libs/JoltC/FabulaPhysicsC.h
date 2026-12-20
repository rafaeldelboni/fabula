// Fabula local extension to the vendored JoltC wrapper (see vendor/UPSTREAM).
// Filtered ray/shape queries and constraint creation not exposed by upstream.
#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FabulaRayHit
{
    int32_t  hit;
    uint32_t body_index;
    uint32_t sub_shape_id;
    float    fraction;
    float    pos[3];
} FabulaRayHit;

typedef struct FabulaShapeCastHit
{
    int32_t  hit;
    uint32_t body_index;
    float    fraction;
    float    pos[3];
    float    normal[3];
} FabulaShapeCastHit;

void Fabula_CastRay(const void *in_query,
                    const float in_from[3],
                    const float in_to[3],
                    uint16_t in_layer_mask,
                    uint32_t in_ignore_body,
                    int in_skip_sensors,
                    FabulaRayHit *out_hit);

void Fabula_CastShape(const void *in_query,
                      const void *in_shape,
                      const float in_from[3],
                      const float in_rot[4],
                      const float in_to[3],
                      uint16_t in_layer_mask,
                      uint32_t in_ignore_body,
                      int in_skip_sensors,
                      FabulaShapeCastHit *out_hit);

void *Fabula_CreateFixedJoint(void *in_body1,
                              void *in_body2,
                              int in_space,
                              int in_auto_detect,
                              const float in_point1[3],
                              const float in_point2[3]);

void *Fabula_CreatePointJoint(void *in_body1,
                              void *in_body2,
                              int in_space,
                              const float in_point1[3],
                              const float in_point2[3]);

void *Fabula_CreateHingeJoint(void *in_body1,
                              void *in_body2,
                              int in_space,
                              const float in_point1[3],
                              const float in_point2[3],
                              const float in_axis1[3],
                              const float in_axis2[3],
                              const float in_normal1[3],
                              const float in_normal2[3],
                              float in_limit_min,
                              float in_limit_max,
                              float in_max_friction_torque);

void *Fabula_CreateSliderJoint(void *in_body1,
                               void *in_body2,
                               int in_space,
                               int in_auto_detect,
                               const float in_point1[3],
                               const float in_point2[3],
                               const float in_axis1[3],
                               const float in_axis2[3],
                               const float in_normal1[3],
                               const float in_normal2[3],
                               int in_has_limits,
                               float in_limit_min,
                               float in_limit_max,
                               float in_max_friction_force);

void *Fabula_CreateDistanceJoint(void *in_body1,
                                 void *in_body2,
                                 int in_space,
                                 const float in_point1[3],
                                 const float in_point2[3],
                                 float in_min_distance,
                                 float in_max_distance);

void *Fabula_CreateConeJoint(void *in_body1,
                             void *in_body2,
                             int in_space,
                             const float in_point1[3],
                             const float in_point2[3],
                             const float in_twist_axis1[3],
                             const float in_twist_axis2[3],
                             float in_half_cone_angle);

#ifdef __cplusplus
}
#endif
