// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0

// Runs many pieces of time at once, one on every GPU thread.  gpu.zig starts these
// kernels; cuda.zig puts this file behind the design.

// A 64-bit word of the design's state, and where a piece keeps it
struct Place { u32 at, size; };

struct Change { u64 mask, value, first, last; u32 input, unused; };

// The same as Job in gpu.zig
struct Job {
    char* values;  // the pieces
    char* starts;  // the state in which each piece really began
    char* pending;
    u64* levels;   // what each input should be, for every piece
    u32* random;
    u32* failed;   // 1: did not settle.  2: did not begin where the one before ended
    const Place* state;   // registers and memories first, then clocks and inputs
    const u64* base;      // the state where the first piece begins
    const Place* given_places;
    const u64* given;     // what is different at the start of each piece
    const Change* changes;
    const u32* random_inputs;
    const u32* used_inputs;
    u32* samples;  // what the monitor sees in every clock, or null
    u32* text;     // the outputs in every clock, or null
    u64* answer;
    const volatile u32* cancel; // in the memory of the computer: 1 to give up
    volatile u32* stop;         // the same on the GPU, where reading is quick
    u64 first_clock;
    u32 length, warm_up;
    u32 value_bytes, pending_bytes;
    u32 state_count, compared; // of `state`, that many are registers and memories
    u32 given_count, change_count, random_count, used_count, input_count;
    u32 count;     // pieces
};

D Values pieceOf(char* all, u32 bytes, u32 n) { return {all + (size_t)(n / 32) * bytes * 32, n % 32}; }

D u64 readPlace(const Values& v, Place p) {
    return p.size == 1 ? v.read<8>(p.at) : p.size == 2 ? v.read<16>(p.at) : p.size == 4 ? v.read<32>(p.at) : v.read<64>(p.at);
}
D void writePlace(const Values& v, Place p, u64 x) {
    if (p.size == 1) v.write<8>(p.at, x);
    else if (p.size == 2) v.write<16>(p.at, x);
    else if (p.size == 4) v.write<32>(p.at, x);
    else v.write<64>(p.at, x);
}

D bool settle(const Values& v, const Values& pending, Active& a) {
    for (int i = 0; i < 1000; ++i) {
        calculate(v, a);
        if (!edges(v, pending, a)) return true;
    }
    return false;
}

struct Piece {
    const Job& job;
    Values v, pending;
    u64* levels;
    u32 n, random;
    u64 next_change; // clocks before this one need no new inputs
    Active a;

    // Sets the inputs for this clock, like Run.clock().
    __device__ void inputs(u64 clock) {
        for (u32 i = 0; i < job.random_count; ++i) levels[job.random_inputs[i] * 32] = random;
        next_change = ~0ull;
        for (u32 i = 0; i < job.change_count; ++i) {
            const Change& c = job.changes[i];
            u64& level = levels[c.input * 32];
            if (clock >= c.first && clock <= c.last) level = (level & ~c.mask) | (c.value & c.mask);
            if (c.first > clock && c.first < next_change) next_change = c.first;
            if (c.last >= clock && c.last + 1 != 0 && c.last + 1 < next_change) next_change = c.last + 1;
        }
        if (job.random_count != 0) next_change = clock + 1;
        for (u32 i = 0; i < job.used_count; ++i) setInput(v, a, job.used_inputs[i], levels[job.used_inputs[i] * 32]);
    }

    // The first half: everything is calculated, and the clock is low.
    __device__ __forceinline__ bool low(u64 clock) {
        if (clock >= next_change) inputs(clock);
        setClocks(v, a, 0);
        return settle(v, pending, a);
    }
    __device__ __forceinline__ bool high() {
        setClocks(v, a, 1);
        const bool stable = settle(v, pending, a);
        random ^= random << 13;
        random ^= random >> 17;
        random ^= random << 5;
        return stable;
    }
};

extern "C" __global__ void runPieces(const Job job) {
    const u32 n = blockIdx.x * blockDim.x + threadIdx.x;
    if (n >= job.count) return; // blocks are full, so there may be more threads than pieces
    if (*job.stop) return;
    Piece p = {job, pieceOf(job.values, job.value_bytes, n), pieceOf(job.pending, job.pending_bytes, n),
        job.levels + (size_t)(n / 32) * job.input_count * 32 + n % 32, n, job.random[n], 0, {}};
    for (u32 i = 0; i < job.state_count; ++i) writePlace(p.v, job.state[i], job.base[i]);
    // The first piece begins in the real state.
    if (n != 0)
        for (u32 i = 0; i < job.given_count; ++i) writePlace(p.v, job.given_places[i], job.given[(size_t)n * job.given_count + i]);
    for (int i = 0; i < ACTIVE_WORDS; ++i) p.a.w[i] = ~0ull;

    const u64 begin = job.first_clock + (u64)n * job.length;
    bool stable = true;
    if (n != 0)
        for (u64 clock = begin - job.warm_up; clock < begin && stable; ++clock) stable = p.low(clock) && p.high();
    const Values start = pieceOf(job.starts, job.value_bytes, n);
    for (u32 i = 0; i < job.compared; ++i) writePlace(start, job.state[i], readPlace(p.v, job.state[i]));

    for (u32 i = 0; i < job.length && stable; ++i) {
        if (i % 8 == 0) {
            // Not all pieces fit on the GPU at once, so some of each wave must look.
            if (n % 1024 == 0 && *job.cancel) *job.stop = 1;
            if (*job.stop) break;
        }
        stable = p.low(begin + i);
        const size_t row = ((size_t)(n / 32) * job.length + i) * 32 + n % 32;
        if (job.samples) job.samples[row] = sample(p.v);
        if (job.text) recordText(p.v, job.text + ((size_t)(n / 32) * job.length + i) * 32 * TEXT_WORDS + n % 32);
        stable = p.high() && stable;
    }
    job.failed[n] = stable ? 0 : 1;
    job.random[n] = p.random;
}

// Marks the pieces that did not begin where the one before ended.
extern "C" __global__ void comparePieces(const Job job) {
    const u32 n = blockIdx.x * blockDim.x + threadIdx.x + 1;
    if (n >= job.count) return;
    const Values end = pieceOf(job.values, job.value_bytes, n - 1), start = pieceOf(job.starts, job.value_bytes, n);
    for (u32 i = 0; i < job.compared; ++i)
        if (readPlace(end, job.state[i]) != readPlace(start, job.state[i])) {
            job.failed[n] |= 2;
            return;
        }
}

// Copies the states of some pieces into `answer`, one after the other: how they ended,
// or how they began.  After each state come the levels of the inputs and the random
// value.
extern "C" __global__ void copyPieces(const Job job, const u32 first, const u32 step, const u32 last, const u32 pieces, const u32 starts) {
    const u32 each = job.state_count + job.input_count + 1;
    for (u32 i = blockIdx.x * blockDim.x + threadIdx.x; i < pieces * each; i += gridDim.x * blockDim.x) {
        const u32 number = i / each, word = i % each;
        const u32 n = first + number * step < last ? first + number * step : last;
        if (word < job.state_count) {
            // Of the start, only registers and memories are kept.
            if (starts && word >= job.compared) continue;
            job.answer[i] = readPlace(pieceOf(starts ? job.starts : job.values, job.value_bytes, n), job.state[word]);
        } else if (word < each - 1) {
            job.answer[i] = job.levels[((size_t)(n / 32) * job.input_count + word - job.state_count) * 32 + n % 32];
        } else job.answer[i] = job.random[n];
    }
}
