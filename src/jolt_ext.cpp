// Engine-local Jolt bindings layered onto the vendored joltc library:
// filtered ray/shape queries and constraint (joint) creation. Kept in
// src/ so vendor/zjolt stays a clean pinned copy (zjolt's build.zig
// user_extensions option adds this file to the joltc archive).

#include <stdint.h>

#include <Jolt/Jolt.h>
#include <Jolt/Physics/PhysicsSystem.h>
#include <Jolt/Physics/Body/Body.h>
#include <Jolt/Physics/Body/BodyFilter.h>
#include <Jolt/Physics/Collision/CastResult.h>
#include <Jolt/Physics/Collision/CollisionCollectorImpl.h>
#include <Jolt/Physics/Collision/NarrowPhaseQuery.h>
#include <Jolt/Physics/Collision/ObjectLayer.h>
#include <Jolt/Physics/Collision/RayCast.h>
#include <Jolt/Physics/Collision/ShapeCast.h>
#include <Jolt/Physics/Collision/ShapeFilter.h>
#include <Jolt/Physics/Constraints/ConeConstraint.h>
#include <Jolt/Physics/Constraints/DistanceConstraint.h>
#include <Jolt/Physics/Constraints/FixedConstraint.h>
#include <Jolt/Physics/Constraints/HingeConstraint.h>
#include <Jolt/Physics/Constraints/PointConstraint.h>
#include <Jolt/Physics/Constraints/SliderConstraint.h>

JPH_SUPPRESS_WARNINGS

using namespace JPH;

namespace {

// Mirrors src/physics.zig: an object layer packs the 8-bit collision
// layer mask in the high byte, the 3-bit layer id in bits 1..3, and the
// moving flag in bit 0.
inline int FabulaLayer(ObjectLayer in_layer)
{
    return (in_layer >> 1) & 0x7;
}

class FabulaObjectLayerFilter final : public ObjectLayerFilter
{
public:
    explicit FabulaObjectLayerFilter(uint16_t in_mask) : mMask(in_mask) { }

    bool ShouldCollide(ObjectLayer in_layer) const override
    {
        return (mMask & (1u << FabulaLayer(in_layer))) != 0;
    }

private:
    uint16_t mMask;
};

class FabulaBodyFilter final : public BodyFilter
{
public:
    FabulaBodyFilter(uint32_t in_ignore, bool in_skip_sensors) :
        mIgnore(in_ignore), mSkipSensors(in_skip_sensors) { }

    bool ShouldCollide(const BodyID &in_body_id) const override
    {
        return mIgnore == 0xFFFFFFFFu || in_body_id.GetIndexAndSequenceNumber() != mIgnore;
    }

    bool ShouldCollideLocked(const Body &in_body) const override
    {
        if (mIgnore != 0xFFFFFFFFu && in_body.GetID().GetIndexAndSequenceNumber() == mIgnore)
            return false;
        if (mSkipSensors && in_body.IsSensor())
            return false;
        return true;
    }

private:
    uint32_t mIgnore;
    bool mSkipSensors;
};

inline Vec3 FabulaVec(const float in_v[3])
{
    return Vec3(in_v[0], in_v[1], in_v[2]);
}

inline RVec3 FabulaRVec(const float in_v[3])
{
    return RVec3(in_v[0], in_v[1], in_v[2]);
}

inline EConstraintSpace FabulaSpace(int in_space)
{
    return in_space ? EConstraintSpace::LocalToBodyCOM : EConstraintSpace::WorldSpace;
}

inline void *FabulaConstraint(TwoBodyConstraint *in_constraint)
{
    if (in_constraint == nullptr)
        return nullptr;
    in_constraint->AddRef();
    return reinterpret_cast<void *>(in_constraint);
}

} // namespace

struct FabulaRayHit
{
    int32_t hit;
    uint32_t body_index;
    uint32_t sub_shape_id;
    float fraction;
    float pos[3];
};

struct FabulaShapeCastHit
{
    int32_t hit;
    uint32_t body_index;
    float fraction;
    float pos[3];
    float normal[3];
};

extern "C" void Fabula_CastRay(const void *in_query,
                               const float in_from[3],
                               const float in_to[3],
                               uint16_t in_layer_mask,
                               uint32_t in_ignore_body,
                               int in_skip_sensors,
                               FabulaRayHit *out_hit)
{
    out_hit->hit = 0;
    const RVec3 from = FabulaRVec(in_from);
    const Vec3 direction = FabulaVec(in_to) - FabulaVec(in_from);
    const RRayCast ray(from, direction);
    RayCastResult result;
    FabulaObjectLayerFilter layer_filter(in_layer_mask);
    FabulaBodyFilter body_filter(in_ignore_body, in_skip_sensors != 0);
    const auto *query = reinterpret_cast<const NarrowPhaseQuery *>(in_query);
    if (!query->CastRay(ray, result, BroadPhaseLayerFilter(), layer_filter, body_filter))
        return;
    const RVec3 point = ray.GetPointOnRay(result.mFraction);
    out_hit->hit = 1;
    out_hit->body_index = result.mBodyID.GetIndexAndSequenceNumber();
    out_hit->sub_shape_id = result.mSubShapeID2.GetValue();
    out_hit->fraction = result.mFraction;
    out_hit->pos[0] = (float)point.GetX();
    out_hit->pos[1] = (float)point.GetY();
    out_hit->pos[2] = (float)point.GetZ();
}

extern "C" void Fabula_CastShape(const void *in_query,
                                 const void *in_shape,
                                 const float in_from[3],
                                 const float in_rot[4],
                                 const float in_to[3],
                                 uint16_t in_layer_mask,
                                 uint32_t in_ignore_body,
                                 int in_skip_sensors,
                                 FabulaShapeCastHit *out_hit)
{
    out_hit->hit = 0;
    const Shape *shape = reinterpret_cast<const Shape *>(in_shape);
    const RVec3 from = FabulaRVec(in_from);
    const RVec3 to = FabulaRVec(in_to);
    const Quat rotation(in_rot[0], in_rot[1], in_rot[2], in_rot[3]);
    const Vec3 direction = Vec3(to - from);
    const RMat44 start = RMat44::sRotationTranslation(rotation, from);
    const RShapeCast shape_cast = RShapeCast::sFromWorldTransform(shape, Vec3::sOne(), start, direction);
    ShapeCastSettings settings;
    ClosestHitCollisionCollector<CastShapeCollector> collector;
    FabulaObjectLayerFilter layer_filter(in_layer_mask);
    FabulaBodyFilter body_filter(in_ignore_body, in_skip_sensors != 0);
    const auto *query = reinterpret_cast<const NarrowPhaseQuery *>(in_query);
    query->CastShape(
        shape_cast,
        settings,
        RVec3::sZero(),
        collector,
        BroadPhaseLayerFilter(),
        layer_filter,
        body_filter,
        ShapeFilter());
    if (!collector.HadHit())
        return;
    const ShapeCastResult &hit = collector.mHit;
    const Vec3 normal = -hit.mPenetrationAxis.Normalized();
    out_hit->hit = 1;
    out_hit->body_index = hit.mBodyID2.GetIndexAndSequenceNumber();
    out_hit->fraction = hit.mFraction;
    out_hit->pos[0] = hit.mContactPointOn2.GetX();
    out_hit->pos[1] = hit.mContactPointOn2.GetY();
    out_hit->pos[2] = hit.mContactPointOn2.GetZ();
    out_hit->normal[0] = normal.GetX();
    out_hit->normal[1] = normal.GetY();
    out_hit->normal[2] = normal.GetZ();
}

extern "C" void *Fabula_CreateFixedJoint(void *in_body1,
                                         void *in_body2,
                                         int in_space,
                                         int in_auto_detect,
                                         const float in_point1[3],
                                         const float in_point2[3])
{
    FixedConstraintSettings settings;
    settings.mSpace = FabulaSpace(in_space);
    settings.mAutoDetectPoint = in_auto_detect != 0;
    settings.mPoint1 = FabulaRVec(in_point1);
    settings.mPoint2 = FabulaRVec(in_point2);
    return FabulaConstraint(settings.Create(*reinterpret_cast<Body *>(in_body1), *reinterpret_cast<Body *>(in_body2)));
}

extern "C" void *Fabula_CreatePointJoint(void *in_body1,
                                         void *in_body2,
                                         int in_space,
                                         const float in_point1[3],
                                         const float in_point2[3])
{
    PointConstraintSettings settings;
    settings.mSpace = FabulaSpace(in_space);
    settings.mPoint1 = FabulaRVec(in_point1);
    settings.mPoint2 = FabulaRVec(in_point2);
    return FabulaConstraint(settings.Create(*reinterpret_cast<Body *>(in_body1), *reinterpret_cast<Body *>(in_body2)));
}

extern "C" void *Fabula_CreateHingeJoint(void *in_body1,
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
                                         float in_max_friction_torque)
{
    HingeConstraintSettings settings;
    settings.mSpace = FabulaSpace(in_space);
    settings.mPoint1 = FabulaRVec(in_point1);
    settings.mPoint2 = FabulaRVec(in_point2);
    settings.mHingeAxis1 = FabulaVec(in_axis1);
    settings.mHingeAxis2 = FabulaVec(in_axis2);
    settings.mNormalAxis1 = FabulaVec(in_normal1);
    settings.mNormalAxis2 = FabulaVec(in_normal2);
    settings.mLimitsMin = in_limit_min;
    settings.mLimitsMax = in_limit_max;
    settings.mMaxFrictionTorque = in_max_friction_torque;
    return FabulaConstraint(settings.Create(*reinterpret_cast<Body *>(in_body1), *reinterpret_cast<Body *>(in_body2)));
}

extern "C" void *Fabula_CreateSliderJoint(void *in_body1,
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
                                          float in_max_friction_force)
{
    SliderConstraintSettings settings;
    settings.mSpace = FabulaSpace(in_space);
    settings.mAutoDetectPoint = in_auto_detect != 0;
    settings.mPoint1 = FabulaRVec(in_point1);
    settings.mPoint2 = FabulaRVec(in_point2);
    settings.mSliderAxis1 = FabulaVec(in_axis1);
    settings.mSliderAxis2 = FabulaVec(in_axis2);
    settings.mNormalAxis1 = FabulaVec(in_normal1);
    settings.mNormalAxis2 = FabulaVec(in_normal2);
    if (in_has_limits != 0)
    {
        settings.mLimitsMin = in_limit_min;
        settings.mLimitsMax = in_limit_max;
    }
    settings.mMaxFrictionForce = in_max_friction_force;
    return FabulaConstraint(settings.Create(*reinterpret_cast<Body *>(in_body1), *reinterpret_cast<Body *>(in_body2)));
}

extern "C" void *Fabula_CreateDistanceJoint(void *in_body1,
                                            void *in_body2,
                                            int in_space,
                                            const float in_point1[3],
                                            const float in_point2[3],
                                            float in_min_distance,
                                            float in_max_distance)
{
    DistanceConstraintSettings settings;
    settings.mSpace = FabulaSpace(in_space);
    settings.mPoint1 = FabulaRVec(in_point1);
    settings.mPoint2 = FabulaRVec(in_point2);
    settings.mMinDistance = in_min_distance;
    settings.mMaxDistance = in_max_distance;
    return FabulaConstraint(settings.Create(*reinterpret_cast<Body *>(in_body1), *reinterpret_cast<Body *>(in_body2)));
}

extern "C" void *Fabula_CreateConeJoint(void *in_body1,
                                        void *in_body2,
                                        int in_space,
                                        const float in_point1[3],
                                        const float in_point2[3],
                                        const float in_twist_axis1[3],
                                        const float in_twist_axis2[3],
                                        float in_half_cone_angle)
{
    ConeConstraintSettings settings;
    settings.mSpace = FabulaSpace(in_space);
    settings.mPoint1 = FabulaRVec(in_point1);
    settings.mPoint2 = FabulaRVec(in_point2);
    settings.mTwistAxis1 = FabulaVec(in_twist_axis1);
    settings.mTwistAxis2 = FabulaVec(in_twist_axis2);
    settings.mHalfConeAngle = in_half_cone_angle;
    return FabulaConstraint(settings.Create(*reinterpret_cast<Body *>(in_body1), *reinterpret_cast<Body *>(in_body2)));
}
