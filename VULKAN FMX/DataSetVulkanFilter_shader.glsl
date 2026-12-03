#version 450

// uDataSetVulkanFilter compute shader (GLSL 450, Vulkan 1.1+)
// Mirrors the OpenGL 4.3 version: one thread filters one 32-byte TGPUDataRow.
// Push constants (32 bytes, std430) replace the five GLSL uniforms:
//   int uRowCount; int uTargetCategory; float uMinAmount;
//   int uSearchLen; uvec4 uSearchPack;   <-- padded to 32 bytes total

layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

struct DataRow {
    int  recNo;     // 0
    int  category;  // 4
    float amount;   // 8
    int  reserved;  // 12
    uvec4 textPack; // 16 (16-byte alignment in std430)
};

layout(std430, set = 0, binding = 0) readonly buffer InputBuffer {
    DataRow rows[];
};
layout(std430, set = 0, binding = 1) writeonly buffer OutputBuffer {
    int hitRecNos[];
};
layout(std430, set = 0, binding = 2) coherent buffer CounterBuffer {
    uint matchCount;
    uint maxOut;
};

layout(push_constant) uniform PushConstants {
    int  uRowCount;
    int  uTargetCategory;
    float uMinAmount;
    int  uSearchLen;
    uvec4 uSearchPack;
} pc;

uint getChar(uvec4 pack, int idx) {
    uint word = pack[idx >> 2];
    uint shift = uint((idx & 3) * 8);
    return (word >> shift) & 0xFFu;
}

bool matchText(uvec4 rowPack) {
    if (pc.uSearchLen <= 0) return true;
    if (pc.uSearchLen > 16) return false;
    int maxStart = 16 - pc.uSearchLen;
    for (int start = 0; start <= maxStart; ++start) {
        bool ok = true;
        for (int j = 0; j < pc.uSearchLen; ++j) {
            uint rc = getChar(rowPack, start + j);
            if (rc == 0u || rc != getChar(pc.uSearchPack, j)) {
                ok = false;
                break;
            }
        }
        if (ok) return true;
    }
    return false;
}

void main() {
    uint idx = gl_GlobalInvocationID.x;
    if (idx >= uint(pc.uRowCount)) return;

    DataRow r = rows[idx];
    if (pc.uTargetCategory > 0 && r.category != pc.uTargetCategory) return;
    if (r.amount < pc.uMinAmount) return;
    if (!matchText(r.textPack)) return;

    uint slot = atomicAdd(matchCount, 1u);
    if (slot < maxOut) {
        hitRecNos[slot] = r.recNo;
    }
}
