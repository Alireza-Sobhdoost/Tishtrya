// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0

// What every kind of cell calculates, for the GPU: the same as operations.zig.
//
// cuda.zig puts this file in front of the design.  Numbers up to 32 bits are a u32,
// up to 64 bits a u64, wider ones a Big.  The bits above the width are always 0.
#include <cstdint>
#include <cstring>
#define D static __device__ __forceinline__
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int64_t i64;

template <int W> struct Big { static constexpr int N = (W + 31) / 32; u32 w[N]; };
template <int W, int C = (W <= 32 ? 0 : W <= 64 ? 1 : 2)> struct Type { typedef u32 t; };
template <int W> struct Type<W, 1> { typedef u64 t; };
template <int W> struct Type<W, 2> { typedef Big<W> t; };
template <int W> using T = typename Type<W>::t;

constexpr __host__ __device__ int larger(int a, int b) { return a > b ? a : b; }
template <int W> constexpr __host__ __device__ u64 mask() { return W >= 64 ? ~0ull : (1ull << (W & 63)) - 1; }

// 32 bits of x, starting at bit `from`
D u32 get(u32 x, int from) { return from >= 32 ? 0 : x >> from; }
D u32 get(u64 x, int from) { return from >= 64 ? 0 : (u32)(x >> from); }
template <int W> D u32 get(const Big<W>& x, int from) {
    const int i = from >> 5, s = from & 31;
    const u32 a = i < Big<W>::N ? x.w[i] : 0;
    if (s == 0) return a;
    const u32 b = i + 1 < Big<W>::N ? x.w[i + 1] : 0;
    return (a >> s) | (b << (32 - s));
}
template <class X> D u64 get64(const X& x, int from) { return get(x, from) | (u64)get(x, from + 32) << 32; }
template <class X> D bool bit(const X& x, int i) { return get(x, i) & 1; }
D bool nz(u32 x) { return x != 0; }
D bool nz(u64 x) { return x != 0; }
template <int W> D bool nz(const Big<W>& x) {
    u32 all = 0;
#pragma unroll
    for (int i = 0; i < Big<W>::N; ++i) all |= x.w[i];
    return all != 0;
}
template <int W> D u64 low(const T<W>& x) {
    if constexpr (W <= 64) return x;
    else return get64(x, 0);
}

// Clears the bits above the width.
template <int W> D void trim(Big<W>& x) {
    if constexpr (W % 32 != 0) x.w[Big<W>::N - 1] &= (1u << (W % 32)) - 1;
}
// A number that fits in 64 bits, as one of W bits.
template <int W> D T<W> make(u64 x) {
    if constexpr (W <= 64) return (T<W>)(x & mask<W>());
    else {
        Big<W> y;
#pragma unroll
        for (int i = 0; i < Big<W>::N; ++i) y.w[i] = i == 0 ? (u32)x : i == 1 ? (u32)(x >> 32) : 0;
        return y;
    }
}
// Puts together a wide number from its 64-bit words, lowest first.
template <int W, class... Q> D Big<W> join(Q... words) {
    const u64 a[] = {words...};
    Big<W> y;
#pragma unroll
    for (int i = 0; i < Big<W>::N; ++i) y.w[i] = (u32)(a[i / 2] >> (i % 2 * 32));
    trim(y);
    return y;
}
template <int W> D Big<W> operator|(const Big<W>& a, const Big<W>& b) {
    Big<W> y;
#pragma unroll
    for (int i = 0; i < Big<W>::N; ++i) y.w[i] = a.w[i] | b.w[i];
    return y;
}

// LEN bits of x, starting at FROM, moved to bit TO of a number of W bits.
template <int W, int TO, int LEN, int FROM, class X> D T<W> part(const X& x) {
    if constexpr (W <= 64) {
        const u64 v = LEN <= 32 ? (u64)get(x, FROM) : get64(x, FROM);
        return (T<W>)((v & mask<LEN>()) << TO);
    } else {
        Big<W> y;
#pragma unroll
        for (int i = 0; i < Big<W>::N; ++i) {
            const int at = i * 32 - TO; // the bit of the part that is bit 0 of this word
            u32 v = 0;
            if (at > -32 && at < LEN) {
                v = at >= 0 ? get(x, FROM + at) : get(x, FROM) << (-at & 31);
                if (LEN - at < 32) v &= (1u << ((LEN - at) & 31)) - 1;
            }
            y.w[i] = v;
        }
        return y;
    }
}

// The values of a piece.  32 pieces that run side by side share a block, in which the
// same value of all 32 is together.  Values up to 8, 16 and 32 bits take only that much.
struct Values {
    char* block;
    u32 lane;
    template <int W> __device__ __forceinline__ u64 read(u32 at) const {
        const char* q = block + (size_t)at * 32;
        if (W <= 8) return ((const u8*)q)[lane];
        if (W <= 16) return ((const u16*)q)[lane];
        if (W <= 32) return ((const u32*)q)[lane];
        return ((const u64*)q)[lane];
    }
    template <int W> __device__ __forceinline__ void write(u32 at, u64 x) const {
        char* q = block + (size_t)at * 32;
        if (W <= 8) ((u8*)q)[lane] = (u8)x;
        else if (W <= 16) ((u16*)q)[lane] = (u16)x;
        else if (W <= 32) ((u32*)q)[lane] = (u32)x;
        else ((u64*)q)[lane] = x;
    }
};
// Bytes that a value takes for one piece
constexpr __host__ __device__ u32 bytes(int w) { return w <= 8 ? 1 : w <= 16 ? 2 : w <= 32 ? 4 : 8 * ((w + 63) / 64); }

template <int W, int I = 0> D void loadWords(const Values& v, u32 at, Big<W>& y) {
    if constexpr (I * 64 < W) {
        const u64 x = v.read<(W - 64 * I >= 64 ? 64 : W - 64 * I)>(at + 8 * I);
        y.w[2 * I] = (u32)x;
        if constexpr (2 * I + 1 < Big<W>::N) y.w[2 * I + 1] = (u32)(x >> 32);
        loadWords<W, I + 1>(v, at, y);
    }
}
template <int W, int I = 0> D bool storeWords(const Values& v, u32 at, const Big<W>& y) {
    if constexpr (I * 64 < W) {
        constexpr int own = W - 64 * I >= 64 ? 64 : W - 64 * I;
        u64 x = y.w[2 * I];
        if constexpr (2 * I + 1 < Big<W>::N) x |= (u64)y.w[2 * I + 1] << 32;
        const bool changed = v.read<own>(at + 8 * I) != x;
        if (changed) v.write<own>(at + 8 * I, x);
        return storeWords<W, I + 1>(v, at, y) | changed;
    } else return false;
}
template <int W> D T<W> load(const Values& v, u32 at) {
    if constexpr (W <= 64) return (T<W>)v.read<W>(at);
    else {
        Big<W> y;
        loadWords<W>(v, at, y);
        return y;
    }
}
// Returns whether the value was different before.
template <int W> D bool store(const Values& v, u32 at, const T<W>& x) {
    if constexpr (W <= 64) {
        const bool changed = v.read<W>(at) != x;
        if (changed) v.write<W>(at, x);
        return changed;
    } else return storeWords<W>(v, at, x);
}
// Address `offset` is the first one.  Any other address outside gives 0.
template <int W> D T<W> memory(const Values& v, u32 base, u64 size, u64 offset, u64 address) {
    const u64 i = address - offset;
    return i < size ? load<W>(v, base + (u32)i * bytes(W)) : make<W>(0);
}

// Wide numbers

template <int W, bool S, int A> D Big<W> widen(const T<A>& a) {
    const u32 fill = S && bit(a, A - 1) ? ~0u : 0;
    Big<W> y;
#pragma unroll
    for (int i = 0; i < Big<W>::N; ++i) {
        const int at = i * 32;
        y.w[i] = at >= A ? fill : A - at < 32 ? get(a, at) | (fill << ((A - at) & 31)) : get(a, at);
    }
    trim(y);
    return y;
}
template <int Y, int W> D T<Y> narrow(const Big<W>& x) {
    if constexpr (Y <= 64) return (T<Y>)(get64(x, 0) & mask<Y>());
    else {
        Big<Y> y;
#pragma unroll
        for (int i = 0; i < Big<Y>::N; ++i) y.w[i] = i < Big<W>::N ? x.w[i] : 0;
        trim(y);
        return y;
    }
}
template <int W> D Big<W> plus(const Big<W>& a, const Big<W>& b, u32 invert) { // invert: a - b
    Big<W> y;
    u64 carry = invert & 1;
#pragma unroll
    for (int i = 0; i < Big<W>::N; ++i) {
        carry += (u64)a.w[i] + (b.w[i] ^ invert);
        y.w[i] = (u32)carry;
        carry >>= 32;
    }
    trim(y);
    return y;
}
template <int W> D Big<W> times(const Big<W>& a, const Big<W>& b) {
    Big<W> y;
    memset(&y, 0, sizeof y);
    for (int i = 0; i < Big<W>::N; ++i) {
        u64 carry = 0;
        for (int j = 0; i + j < Big<W>::N; ++j) {
            carry += (u64)a.w[i] * b.w[j] + y.w[i + j];
            y.w[i + j] = (u32)carry;
            carry >>= 32;
        }
    }
    trim(y);
    return y;
}
template <int W> D int order(Big<W> a, Big<W> b, bool is_signed) { // -1, 0 or 1
    if (is_signed) {
        a.w[(W - 1) / 32] ^= 1u << ((W - 1) % 32);
        b.w[(W - 1) / 32] ^= 1u << ((W - 1) % 32);
    }
    for (int i = Big<W>::N - 1; i >= 0; --i)
        if (a.w[i] != b.w[i]) return a.w[i] < b.w[i] ? -1 : 1;
    return 0;
}
template <int W> D Big<W> shiftLeft(const Big<W>& x, u32 n) {
    Big<W> y;
    for (int i = 0; i < Big<W>::N; ++i) {
        const int at = i * 32 - (int)n;
        y.w[i] = at <= -32 ? 0 : at < 0 ? x.w[0] << -at : get(x, at);
    }
    trim(y);
    return y;
}
template <int W> D Big<W> shiftRight(const Big<W>& x, u32 n) {
    Big<W> y;
    for (int i = 0; i < Big<W>::N; ++i) y.w[i] = get(x, i * 32 + (int)n);
    return y;
}
// How far to shift; anything above 2^20 is as good as that.
template <int B> D u32 distance(const T<B>& b) {
    if constexpr (B <= 64) return b >> (B <= 20 ? 0 : 20) != 0 && B > 20 ? 1u << 20 : (u32)b;
    else return nz(shiftRight(b, 20)) ? 1u << 20 : b.w[0];
}

enum Kind { k_not, k_pos, k_neg, k_and, k_or, k_xor, k_xnor, k_add, k_sub, k_mul, k_div, k_mod, k_divfloor, k_modfloor,
    k_reduce_and, k_reduce_or, k_reduce_bool, k_reduce_xor, k_reduce_xnor, k_logic_not, k_logic_and, k_logic_or,
    k_eq, k_eqx, k_ne, k_nex, k_lt, k_le, k_gt, k_ge, k_shl, k_sshl, k_shr, k_sshr, k_shift, k_shiftx };

constexpr __host__ __device__ bool isDivision(Kind k) { return k == k_div || k == k_mod || k == k_divfloor || k == k_modfloor; }
constexpr __host__ __device__ bool isShift(Kind k) { return k == k_shl || k == k_sshl || k == k_shr || k == k_sshr || k == k_shift || k == k_shiftx; }
constexpr __host__ __device__ bool isQuestion(Kind k) { return k >= k_reduce_and && k <= k_logic_or; }

template <int W> D u64 extend(u64 x) { return W >= 64 ? x : (u64)((i64)(x << (64 - W)) >> (64 - W)); }

// Division by zero gives 0.  a and b have at most 64 bits.
template <Kind k, int Y, bool S, int A, int B> D T<Y> divide(const T<A>& a, const T<B>& b) {
    if (b == 0) return make<Y>(0);
    if constexpr (!S) {
        if constexpr (A <= 32 && B <= 32) return make<Y>(k == k_div || k == k_divfloor ? a / b : a % b);
        else return make<Y>(k == k_div || k == k_divfloor ? (u64)a / (u64)b : (u64)a % (u64)b);
    } else {
        // One bit more than needed: the lowest number divided by -1 is positive.
        const __int128 p = (i64)extend<A>(a), q = (i64)extend<B>(b);
        __int128 quotient = p / q, rest = p % q;
        if ((k == k_divfloor || k == k_modfloor) && rest != 0 && (rest < 0) != (q < 0)) {
            quotient -= 1;
            rest += q;
        }
        const __int128 y = k == k_div || k == k_divfloor ? quotient : rest;
        if constexpr (Y <= 64) return (T<Y>)((u64)y & mask<Y>());
        else {
            Big<Y> big;
#pragma unroll
            for (int i = 0; i < Big<Y>::N; ++i) big.w[i] = (u32)(y >> (i < 4 ? i * 32 : 127));
            trim(big);
            return big;
        }
    }
}

template <Kind k, class U, class I> D u64 calculate(U p, U q) { // both already extended
    switch (k) {
        case k_not: return ~p;
        case k_pos: return p;
        case k_neg: return 0 - p;
        case k_and: return p & q;
        case k_or: return p | q;
        case k_xor: return p ^ q;
        case k_xnor: return ~(p ^ q);
        case k_add: return p + q;
        case k_sub: return p - q;
        case k_mul: return p * q;
        case k_eq: case k_eqx: return p == q;
        case k_ne: case k_nex: return p != q;
        case k_lt: return (I)p < (I)q;
        case k_le: return (I)p <= (I)q;
        case k_gt: return (I)p > (I)q;
        default: return (I)p >= (I)q; // ge
    }
}

template <Kind k, int Y, bool S, bool SA, int A, int B> D T<Y> run(const T<A>& a, const T<B>& b) {
    if constexpr (isDivision(k)) return divide<k, Y, S, A, B>(a, b);
    else if constexpr (isQuestion(k)) {
        if constexpr (k == k_reduce_and) {
            if constexpr (A <= 64) return make<Y>(a == (T<A>)mask<A>());
            else {
                Big<A> ones;
                memset(&ones, 255, sizeof ones);
                trim(ones);
                return make<Y>(order(a, ones, false) == 0);
            }
        } else if constexpr (k == k_reduce_xor || k == k_reduce_xnor) {
            u32 all = 0;
#pragma unroll
            for (int i = 0; i < (A + 31) / 32; ++i) all ^= get(a, i * 32);
            return make<Y>((__popc(all) & 1) ^ (k == k_reduce_xnor));
        } else return make<Y>(k == k_logic_not ? !nz(a) : k == k_logic_and ? nz(a) && nz(b) : k == k_logic_or ? nz(a) || nz(b) : nz(a));
    } else if constexpr (isShift(k)) {
        constexpr int W = larger(A, Y);
        constexpr bool sign = S && k != k_shiftx;
        u32 n;
        bool left = k == k_shl || k == k_sshl;
        if (SA && (k == k_shift || k == k_shiftx) && bit(b, B - 1)) { // a negative amount shifts left
            left = true;
            if constexpr (B <= 64) n = distance<B>((T<B>)((0 - (u64)b) & mask<B>()));
            else n = distance<B>(plus(widen<B, false, 1>(0u), b, ~0u));
        } else n = distance<B>(b);
        if constexpr (W <= 64) {
            const u64 x = (sign ? extend<A>(a) : (u64)a) & mask<W>();
            if (left) return (T<Y>)((n >= 64 ? 0 : x << n) & mask<Y>());
            if (k == k_sshr && S) return (T<Y>)((u64)((i64)extend<A>(a) >> (n > 63 ? 63 : n)) & mask<Y>());
            return (T<Y>)((n >= 64 ? 0 : x >> n) & mask<Y>());
        } else {
            const Big<W> x = widen<W, sign, A>(a);
            if (left) return narrow<Y>(shiftLeft(x, n));
            Big<W> y = shiftRight(x, n);
            if (k == k_sshr && S && bit(x, W - 1)) {
                Big<W> ones;
                memset(&ones, 255, sizeof ones);
                trim(ones);
                y = y | shiftLeft(ones, n >= W ? 0 : W - n);
            }
            return narrow<Y>(y);
        }
    } else if constexpr (A <= 32 && B <= 32 && Y <= 32) { // enough for most, and twice as fast
        const u32 p = S ? (u32)extend<A>(a) : a, q = S ? (u32)extend<B>(b) : b;
        if constexpr (S) return (u32)calculate<k, u32, int>(p, q) & (u32)mask<Y>();
        else return (u32)calculate<k, u32, u32>(p, q) & (u32)mask<Y>();
    } else if constexpr (A <= 64 && B <= 64 && Y <= 64) {
        const u64 p = S ? extend<A>(a) : (u64)a, q = S ? extend<B>(b) : (u64)b;
        if constexpr (S) return (T<Y>)(calculate<k, u64, i64>(p, q) & mask<Y>());
        else return (T<Y>)(calculate<k, u64, u64>(p, q) & mask<Y>());
    } else {
        constexpr int W = larger(larger(A, B), Y);
        const Big<W> p = widen<W, S, A>(a), q = widen<W, S, B>(b);
        if constexpr (k == k_add) return narrow<Y>(plus(p, q, 0));
        else if constexpr (k == k_sub) return narrow<Y>(plus(p, q, ~0u));
        else if constexpr (k == k_neg) return narrow<Y>(plus(widen<W, false, 1>(0u), p, ~0u));
        else if constexpr (k == k_mul) return narrow<Y>(times(p, q));
        else if constexpr (k <= k_xnor) {
            Big<W> y;
#pragma unroll
            for (int i = 0; i < Big<W>::N; ++i) y.w[i] = (u32)calculate<k, u32, u32>(p.w[i], q.w[i]);
            trim(y);
            return narrow<Y>(y);
        } else {
            const int o = order(p, q, S);
            return make<Y>(calculate<k, int, int>(o, 0));
        }
    }
}

// Writes the bits of `data` that have a 1 in `enable`.  Returns whether the memory
// changed.
template <int W> D bool write(const Values& v, u32 base, u64 size, u64 offset, u64 address, const T<W>& data, const T<W>& enable) {
    const u64 i = address - offset;
    if (i >= size) return false;
    const u32 at = base + (u32)i * bytes(W);
    const T<W> old = load<W>(v, at);
    T<W> y;
    if constexpr (W <= 64) y = (old & ~enable) | (data & enable);
    else
#pragma unroll
        for (int i = 0; i < Big<W>::N; ++i) y.w[i] = (old.w[i] & ~enable.w[i]) | (data.w[i] & enable.w[i]);
    return store<W>(v, at, y);
}

// Which groups must be calculated again
struct Active { u64 w[ACTIVE_WORDS]; };
