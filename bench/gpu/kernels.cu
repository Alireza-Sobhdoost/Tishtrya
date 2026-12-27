// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0

// GPU side of the benchmark: designs/mac.vhd and designs/vga.vhd written by
// hand in CUDA.  models.zig is the same for the CPU; main.zig checks that both
// give the same results as GHDL.
#include <cstdint>

struct Mac {
    int32_t x[8] = {};
    int64_t acc[8] = {};  // 48 bits used

    __device__ uint32_t q() const {
        uint32_t v = 0;
        for (int64_t a : acc) v ^= uint32_t(uint64_t(a) >> 16) ^ uint32_t(a);
        return v;
    }

    __device__ void clock(bool rst, uint32_t stim) {
        if (rst) {
            *this = Mac{};
            return;
        }
        const int64_t b = int32_t(stim) >> 14;
        for (int i = 0; i < 8; ++i) acc[i] += x[i] * b;
        // backwards, so that every stage still sees the old value
        for (int i = 7; i > 0; --i) x[i] = x[i - 1];
        x[0] = int32_t(stim << 14) >> 14;
    }
};

struct Vga {
    bool pixel_en = false;
    bool right = true;
    bool down = true;
    int32_t x = 0, y = 0;
    int32_t ball_x = 100, ball_y = 100;
    uint32_t out = 0b0011;

    __device__ uint32_t q() const { return out; }

    __device__ void clock(bool rst, uint32_t) {
        if (rst) {
            *this = Vga{};
            return;
        }
        const Vga old = *this;
        pixel_en = !old.pixel_en;
        if (!old.pixel_en) return;

        if (old.x == 799) {
            x = 0;
            y = old.y == 524 ? 0 : old.y + 1;
        } else {
            x = old.x + 1;
        }

        if (old.x == 0 && old.y == 480) {
            ball_x += old.right ? 3 : -3;
            if (old.right && old.ball_x > 590) right = false;
            if (!old.right && old.ball_x < 50) right = true;
            ball_y += old.down ? 2 : -2;
            if (old.down && old.ball_y > 430) down = false;
            if (!old.down && old.ball_y < 50) down = true;
        }

        out = 0;
        if (!(old.x >= 656 && old.x < 752)) out |= 1;
        if (!(old.y >= 490 && old.y < 492)) out |= 2;
        if (old.x < 640 && old.y < 480) {
            const int32_t dx = old.x - old.ball_x;
            const int32_t dy = old.y - old.ball_y;
            const uint32_t rgb = dx * dx + dy * dy < 40 * 40 ? 0xFC2
                                 : ((old.x ^ old.y) & 32)    ? 0x13B
                                                             : 0x016;
            out |= 4 | rgb << 4;
        }
    }
};

// Same stimulus and hash as tb.vhd.  tb.vhd is seed 1.
template <class Model>
__device__ uint32_t run(uint32_t seed, uint32_t clocks) {
    Model m;
    uint32_t s = seed;
    uint32_t hash = 0;
    for (uint32_t i = 0; i < clocks; ++i) {
        if (i >= 4) hash = ((hash << 5) | (hash >> 27)) ^ m.q();
        m.clock(i < 4, s);
        s ^= s << 13;
        s ^= s >> 17;
        s ^= s << 5;
    }
    return hash;
}

// Many runs: every thread simulates its own copy of the design.
extern "C" __global__ void many_mac(uint32_t* out, uint32_t clocks) {
    const uint32_t id = blockIdx.x * blockDim.x + threadIdx.x;
    out[id] = run<Mac>(id + 1, clocks);
}

extern "C" __global__ void many_vga(uint32_t* out, uint32_t clocks) {
    const uint32_t id = blockIdx.x * blockDim.x + threadIdx.x;
    out[id] = run<Vga>(id + 1, clocks);
}

// One run split over the threads of a block: every thread owns one signal and
// needs its neighbour's value, so all threads must meet after each logic level.
// This is kind to the GPU: one operation per level, all in on-chip memory.
extern "C" __global__ void one_run(uint32_t* out, uint32_t clocks, uint32_t levels) {
    __shared__ uint32_t values[2][1024];
    const uint32_t t = threadIdx.x;
    const uint32_t n = blockDim.x;
    const uint32_t left = t == 0 ? n - 1 : t - 1;
    values[0][t] = t + 1;
    __syncthreads();
    uint32_t now = 0;
    for (uint32_t i = 0; i < clocks * levels; ++i) {
        values[now ^ 1][t] = (values[now][t] * 5) ^ (values[now][left] + 1);
        now ^= 1;
        __syncthreads();
    }
    out[blockIdx.x * n + t] = values[now][t];
}
