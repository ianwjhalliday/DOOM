#!/usr/bin/env python3
"""Measurements on 16-bit stereo WAVs from -sndtest or -wavdump.

  wavstats.py windows FILE... [--seconds N]
      Per window: peak, wraparounds and samples at full scale per channel.
      A wraparound is a jump of over half the range between neighbouring
      samples, which int16 overflow makes and real audio doesn't.

  wavstats.py boundary FILE --callback N [--from SEC]
      Mean sample-to-sample jump on callback boundaries against elsewhere,
      and how many large jumps land on a boundary. Abrupt changes made
      between callbacks (gain steps, sounds cut or started away from
      silence) show up as extra jump on the boundaries. -wavdump prints the
      callback size.

  wavstats.py clicks FILE [--seconds N]
      Per second, how many 10 ms blocks hold a kink: a second difference far
      above the block's average. Sharp drum attacks count too, so compare
      two builds rather than reading the counts alone.

  wavstats.py rms FILE START END
      RMS level between two times in seconds.
"""
import argparse
import array
import math
import sys
import wave


def load(path):
    w = wave.open(path)
    if w.getnchannels() != 2 or w.getsampwidth() != 2:
        sys.exit(f"{path}: expected 16-bit stereo")
    return w.getframerate(), array.array("h", w.readframes(w.getnframes()))


def windows(args):
    for path in args.files:
        rate, d = load(path)
        frames = len(d) // 2
        win = int(args.seconds * rate)
        print(f"{path}: {frames / rate:.1f} s at {rate} Hz")
        for start in range(0, frames, win):
            cols = []
            for ch, name in ((0, "L"), (1, "R")):
                seg = d[2 * start + ch : 2 * min(start + win, frames) : 2]
                wraps = sum(1 for i in range(1, len(seg)) if abs(seg[i] - seg[i - 1]) > 32768)
                full = sum(1 for v in seg if v >= 32767 or v <= -32767)
                cols.append(f"{name}: wraps {wraps:4d} full scale {full:5d}")
            peak = max(abs(v) for v in d[2 * start : 2 * min(start + win, frames)])
            print(f"  {start / rate:6.1f} s  peak {peak:5d}   " + "   ".join(cols))


def boundary(args):
    rate, d = load(args.file)
    frames = len(d) // 2
    p = args.callback
    on = [0, 0]
    off = [0, 0]
    big = {1000: [0, 0], 2000: [0, 0], 5000: [0, 0]}
    for f in range(max(1, int(args.start * rate)), frames):
        for ch in (0, 1):
            j = abs(d[2 * f + ch] - d[2 * f - 2 + ch])
            bucket = on if f % p == 0 else off
            bucket[0] += j
            bucket[1] += 1
            for t, counts in big.items():
                if j > t:
                    counts[0] += 1
                    counts[1] += f % p == 0
    print(f"{args.file}: mean jump on boundaries {on[0] / on[1]:.0f}, elsewhere {off[0] / off[1]:.0f}")
    for t, (total, at) in big.items():
        print(f"  jumps over {t}: {total}, on a boundary: {at} (chance: {total / p:.1f})")


def clicks(args):
    rate, d = load(args.file)
    left = d[0::2]
    block = rate // 100
    counts = []
    for s in range(min(args.seconds, len(left) // rate)):
        n = 0
        for b in range(max(s * rate, 1), (s + 1) * rate - block, block):
            dd = [abs(left[i + 1] - 2 * left[i] + left[i - 1]) for i in range(b, b + block)]
            avg = sum(dd) / len(dd) + 1
            if max(dd) > 12 * avg and max(dd) > 300:
                n += 1
        counts.append(n)
    print(f"{args.file}: clicks per second {counts}")


def rms(args):
    rate, d = load(args.file)
    seg = d[2 * int(args.start * rate) : 2 * int(args.end * rate)]
    print(f"{math.sqrt(sum(float(v) * v for v in seg) / len(seg)):.0f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("windows")
    p.add_argument("files", nargs="+")
    p.add_argument("--seconds", type=float, default=10)
    p.set_defaults(run=windows)

    p = sub.add_parser("boundary")
    p.add_argument("file")
    p.add_argument("--callback", type=int, required=True)
    p.add_argument("--from", dest="start", type=float, default=0)
    p.set_defaults(run=boundary)

    p = sub.add_parser("clicks")
    p.add_argument("file")
    p.add_argument("--seconds", type=int, default=30)
    p.set_defaults(run=clicks)

    p = sub.add_parser("rms")
    p.add_argument("file")
    p.add_argument("start", type=float)
    p.add_argument("end", type=float)
    p.set_defaults(run=rms)

    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
