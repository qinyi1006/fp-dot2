#!/usr/bin/env python3
"""Integer oracle and reproducible vectors for the fused two-product dot unit.

Each ASCII line is fmt a b c d res category. All fields are hex except for
category (decimal). fmt=0 selects IEEE binary16 and fmt=1 selects bfloat16.
Run with --help for the available suites. Only the Python standard library
is required. No host floating-point operations are used for the oracle.
"""

import argparse
from itertools import product
from pathlib import Path
from random import Random

SIGN = 0x8000
QNAN = 0x7FC00000
INF32 = 0x7F800000
# (fraction bits, exponent bias, infinity encoding)
FORMATS = ((10, 15, 0x7C00), (7, 127, 0x7F80))
NAMES = ("known", "class_cross", "identity", "subnormal", "exact_cancel",
         "near_cancel", "gap", "bf_boundary", "raw_random", "biased_random",
         "cancel_random", "round_random", "jam_bound", "tiny_grid")


def _round32(total, unit_exp):
    """Encode the nonzero integer total multiplied by 2**unit_exp."""
    sign = (total < 0) << 31
    mag = abs(total)
    # Choose the spacing of the output binade, clamped to the subnormal grid.
    spacing = max(unit_exp + mag.bit_length() - 24, -149)
    discard = spacing - unit_exp
    if discard > 0:
        divisor = 1 << discard
        mant, rem = divmod(mag, divisor)
        if 2 * rem > divisor or (2 * rem == divisor and mant & 1):
            mant += 1
    else:
        mant = mag << -discard
    # The hidden bit contributes one to the exponent field. Addition also
    # handles carries out of the fraction and across the normal boundary.
    biased_minus_one = spacing + 149
    bits = (biased_minus_one << 23) + mant
    return sign | min(bits, INF32)


def reference(fmt, a, b, c, d):
    """Return the exact fused RNE result as an unsigned 32-bit integer."""
    f, bias, inf = FORMATS[fmt]
    mag = (a & 0x7FFF, b & 0x7FFF, c & 0x7FFF, d & 0x7FFF)
    neg_ab = bool((a ^ b) & SIGN)
    neg_cd = bool((c ^ d) & SIGN)
    if max(mag) >= inf:
        if max(mag) > inf:
            return QNAN
        x_inf = inf in mag[:2]
        y_inf = inf in mag[2:]
        if (x_inf and 0 in mag[:2]) or (y_inf and 0 in mag[2:]):
            return QNAN
        if x_inf and y_inf and neg_ab != neg_cd:
            return QNAN
        return INF32 | ((neg_ab if x_inf else neg_cd) << 31)

    # Each finite operand is an integer multiple of the smallest positive
    # subnormal, so there is no need for a pairwise alignment or sticky bit.
    def units(x):
        e = x >> f
        if e == 0:
            return x
        return ((1 << f) | (x & ((1 << f) - 1))) << (e - 1)

    p = units(mag[0]) * units(mag[1])
    q = units(mag[2]) * units(mag[3])
    total = (-p if neg_ab else p) + (-q if neg_cd else q)
    if not total:
        # For RNE, exact cancellation is +0. Two negative zeros sum to -0.
        return (neg_ab and neg_cd) << 31
    return _round32(total, 2 * (1 - bias - f))


# Hand-computed checks run before any file is written. Includes cases where
# individually rounding products to FP32 would change the final answer.
KNOWN = (
    (0, 0x0001, 0x0001, 0x0000, 0x0000, 0x27800000),  # 2^-48
    (0, 0x7BFF, 0x7BFF, 0x7BFF, 0x7BFF, 0x4FFFC004),
    (0, 0x3C01, 0x3C01, 0xBC02, 0x3C00, 0x35800000),  # 2^-20
    (0, 0x3C00, 0x3C00, 0x0001, 0x3C00, 0x3F800000),  # even tie down
    (0, 0x3C00, 0x3C00, 0x0003, 0x3C00, 0x3F800002),  # even tie up
    (0, 0x3C00, 0x3C00, 0x8001, 0x3800, 0x3F800000),
    (0, 0x3C00, 0x3C00, 0x8003, 0x3800, 0x3F7FFFFE),
    (0, 0x8000, 0x3C00, 0x0000, 0xBC00, 0x80000000),
    (0, 0x8000, 0x3C00, 0x0000, 0x3C00, 0x00000000),
    (0, 0x7C00, 0x0000, 0x3C00, 0x3C00, QNAN),
    (0, 0xFC00, 0x0001, 0x7C00, 0xBC00, 0xFF800000),
    (0, 0x7C01, 0x3C00, 0x3C00, 0x3C00, QNAN),
    (1, 0x0001, 0x7F7F, 0x0000, 0x0000, 0x3CFF0000),
    (1, 0x3F81, 0x3F81, 0xBF82, 0x3F80, 0x38800000),  # 2^-14
    (1, 0x7F7F, 0x7F7F, 0xFF7F, 0x7F7F, 0x00000000),
    (1, 0x7F00, 0x4000, 0xFB80, 0x3F80, 0x7F7F0000),
    (1, 0x7F00, 0x4000, 0xF380, 0x3F80, 0x7F7FFFFF),  # FLT_MAX
    (1, 0x7F00, 0x4000, 0xF300, 0x3F80, 0x7F800000),  # overflow tie
    (1, 0x7F00, 0x4000, 0xF301, 0x3F80, 0x7F7FFFFF),
    (1, 0x0001, 0x3700, 0x0000, 0x0000, 0x00000000),  # half min FP32
    (1, 0x8001, 0x3700, 0x0000, 0x0000, 0x80000000),
    (1, 0x0001, 0x3700, 0x0001, 0x0001, 0x00000001),  # plus 2^-266
    (1, 0x0001, 0x3700, 0x8001, 0x0001, 0x00000000),
    (1, 0x0001, 0x3700, 0x0001, 0x3700, 0x00000001),
    (1, 0x0003, 0x3700, 0x0000, 0x0000, 0x00000002),
    (1, 0x0080, 0x3F80, 0x8001, 0x3780, 0x007FFFFF),
    (1, 0x0080, 0x3F80, 0x8001, 0x3700, 0x00800000),
    (1, 0x0080, 0x3F80, 0x8001, 0x3701, 0x007FFFFF),
    (1, 0x7F80, 0x3F80, 0xFF80, 0x3F80, QNAN),
    (1, 0xFFC1, 0x3F80, 0x0001, 0x0001, QNAN),
)


def directed(full):
    for fmt, a, b, c, d, _ in KNOWN:
        yield 0, fmt, a, b, c, d
    for fmt, (f, bias, inf) in enumerate(FORMATS):
        one = bias << f
        first = 1 << f
        classes = (0, 1, one, inf, inf | (first >> 1), inf | 1)
        if full:
            classes += tuple(x | SIGN for x in classes)
        for i, operands in enumerate(product(classes, repeat=4)):
            if not full:
                operands = tuple(v ^ (((i >> j) & 1) << 15)
                                 for j, v in enumerate(operands))
            yield 1, fmt, *operands

        if full:
            # Other product is -0, so the identity test preserves either
            # sign of zero. Each of the four positions sees every bit pattern.
            for value in range(65536):
                yield 2, fmt, value, one, SIGN, one
                yield 2, fmt, one, value, SIGN, one
                yield 2, fmt, SIGN, one, value, one
                yield 2, fmt, SIGN, one, one, value

        # Amplify every subnormal, then cancel against the adjacent value.
        # All such residues are nonzero and exactly representable as FP32.
        for sub in (range(1, first) if full else (1, 2, first - 2, first - 1)):
            for sign in (0, SIGN):
                x, y = sign | sub, (sign ^ SIGN) | (sub + 1)
                z = inf - 1
                yield 3, fmt, x, z, y, z
                yield 3, fmt, z, x, z, y
                yield 3, fmt, y, z, x, z
                yield 3, fmt, z, y, z, x

        for x, y in product((1, first - 1, first, one - 1, one, one + 1,
                             inf - 2, inf - 1), repeat=2):
            yield 4, fmt, x, y, y, x | SIGN
            yield 5, fmt, x, y, x - 1, y | SIGN
            yield 5, fmt, y, x - 1, x | SIGN, y

        # Consecutive powers include both ends of the input exponent range.
        powers = [1 << i for i in range(f)] + list(range(first, inf, first))
        for i in range(2 * len(powers) - 1):
            x, y = powers[i // 2], powers[(i + 1) // 2]
            for sign in (0, SIGN):
                yield 6, fmt, one, one, x | sign, y
                yield 6, fmt, x, y, one | sign, one
                yield 6, fmt, powers[-1], powers[-1], x | sign, y

    # Raw-mode worst case: hi significand = 1 * 1024. Subtract
    # a lower-scale product so that the leading one moves to bit 9.
    # Sweep exponent gaps around F=16 with many low-bit residues.
    for gap in range(12, 30):
        for low_a in (1, 3, 1023, 1024, 1025, 2047):
            for low_b in (range(1, 2048) if full else (1, 2, 3, 5, 1023, 2047)):
                high_b = (gap + 1) << 10
                yield 12, 0, 1, high_b, SIGN | low_a, low_b
                yield 12, 0, low_b, low_a, high_b, SIGN | 1

    # Hit many BF16 products near the FP32 subnormal grid, including
    # opposite-signed perturbations far below one output ulp.
    for sub in (range(1, 128) if full else (1, 3, 127)):
        for factor in range(0x3680, 0x3800, 3):
            for perturb in (1, SIGN | 1):
                yield 13, 1, sub, factor, perturb, 1

    # Half-subnormal quanta perturbed by the tiniest possible second product.
    for odd in range(1, 128, 2):
        for perturb in (0, 1, 0x8001):
            for sign in (0, SIGN):
                yield 7, 1, odd | sign, 0x3700, perturb, 1
    # Below, at and above the FP32 overflow and normal/subnormal midpoints.
    for delta in range(-4, 5):
        for sign in (0, SIGN):
            yield 7, 1, 0x7F00 ^ sign, 0x4000, (0xF300 + delta) ^ sign, 0x3F80
            yield 7, 1, 0x0080 ^ sign, 0x3F80, (0x8001 ^ sign), 0x3700 + delta


def random_cases(seed, count):
    rng = Random(seed)
    for i in range(count):
        fmt = i & 1
        f, bias, inf = FORMATS[fmt]
        first = 1 << f
        one = bias << f
        category = 8 + (i // 2) % 4
        if category == 8:
            ops = [rng.getrandbits(16) for _ in range(4)]
        elif category == 9:
            edges = (0, 1, first - 1, first, first + 1, one - 1, one, one + 1,
                     inf - 2, inf - 1, rng.randrange(first), rng.randrange(inf))
            ops = [rng.choice(edges) | (rng.getrandbits(1) << 15)
                   for _ in range(4)]
        elif category == 10:
            # Opposite signs and almost equal products with varying depths
            # of cancellation. The signs of both exact products vary.
            x, y = rng.randrange(1, inf - 1), rng.randrange(1, inf - 1)
            sx, sy = rng.getrandbits(1) << 15, rng.getrandbits(1) << 15
            ops = [x | sx, y | sy, (x + rng.choice((-1, 0, 1))) | (sx ^ SIGN),
                   (y + rng.choice((-1, 0, 1))) | sy]
        else:
            # 2^k +/- odd * 2^(k-24), with optional one-input-ulp perturbation.
            # Splitting each power in half keeps all four operands normal.
            k = rng.randint(max(-126, 2 * (1 - bias) + 24), min(127, 2 * bias))
            odd = rng.randrange(1, 128, 2)
            shift = odd.bit_length() - 1
            x = (bias + k // 2) << f
            y = (bias + k - k // 2) << f
            z = (bias + k // 2 - 12) << f
            w = ((bias + k - k // 2 - 12 + shift) << f) + ((odd << (f - shift)) - first)
            w += rng.choice((-1, 0, 0, 1))
            ops = [x | (rng.getrandbits(1) << 15), y, z | (rng.getrandbits(1) << 15), w]
        if rng.getrandbits(1):
            ops = ops[2:] + ops[:2]
        yield category, fmt, *ops


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--seed", type=lambda s: int(s, 0), default=2026)
    parser.add_argument("--random", type=int, default=10000, metavar="N",
                        help="number of additional random cases across both modes")
    parser.add_argument("--full", action="store_true",
                        help="add all encodings per port, signed cross and all subnormal residues")
    args = parser.parse_args()
    if args.random < 0:
        parser.error("--random cannot be negative")

    for *operands, expected in KNOWN:
        actual = reference(*operands)
        if actual != expected:
            raise ValueError(f"oracle failed for {operands}: {actual:08x} != {expected:08x}")

    counts = [[0, 0] for _ in NAMES]
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="ascii") as stream:
        for suite in (directed(args.full), random_cases(args.seed, args.random)):
            for category, fmt, a, b, c, d in suite:
                res = reference(fmt, a, b, c, d)
                stream.write("%x %04x %04x %04x %04x %08x %d\n" %
                             (fmt, a, b, c, d, res, category))
                counts[category][fmt] += 1

    print(f"seed={args.seed} random={args.random} full={args.full} known_pass={len(KNOWN)}")
    for i, (name, (fp, bf)) in enumerate(zip(NAMES, counts)):
        print(f"{i:2} {name:16} FP16={fp:7} BF16={bf:7} total={fp+bf:8}")
    print(f"vectors={sum(map(sum, counts))}")


if __name__ == "__main__":
    main()
