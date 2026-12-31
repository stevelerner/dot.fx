#include <metal_stdlib>
using namespace metal;
struct MatteP { int w; int h; float level; };
kernel void look_matte(device const float4 *src [[buffer(0)]],
                       device float4 *dst [[buffer(1)]],
                       device const float *mask [[buffer(2)]],
                       constant MatteP &p [[buffer(3)]],
                       uint tid [[thread_position_in_grid]]) {
    if (tid >= (uint)(p.w * p.h)) return;
    if (p.level <= 0.0f) { dst[tid] = src[tid]; return; }
    float m = clamp(mask[tid], 0.0f, 1.0f);
    float s = mix(p.level, 1.0f, m);
    float4 c = src[tid];
    dst[tid] = float4(c.x * s, c.y * s, c.z * s, c.w);
}
