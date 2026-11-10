#!/usr/bin/env python3
"""Inspect the MUS songs in a WAD.

  mus.py scan WAD
      Per song: length, events, instrument changes after the start, and
      notes still held when the score ends.

  mus.py events WAD LUMP [--channel N]
      Every event as time, type, MUS channel and data.

  mus.py channels WAD LUMP
      Per MUS channel: instrument, controller settings, velocity range and
      median note length.

  mus.py mid WAD LUMP OUT.mid [--mask HEX] [--seconds N]
      Convert to a standard MIDI file for a reference synth, e.g.
        fluidsynth -ni -R 0 -C 0 -T raw -O s16 -r 44100 -F out.raw SF2 OUT.mid
      --mask keeps notes only on the MUS channels whose bits are set (bit 15
      is percussion), so channels can be compared in isolation. All sounds
      are switched off at the end, or FluidSynth keeps rendering held notes.
"""
import argparse
import statistics
import struct
import sys

TYPES = {0: "off", 1: "on", 2: "bend", 3: "system", 4: "controller", 6: "end"}
# MUS controller and system event numbers to MIDI controllers, as i_sound.c
# maps them. MUS controller 0 is the instrument (a MIDI program change).
CONTROLLERS = [0, 0, 1, 7, 10, 11, 91, 93, 64, 67, 120, 123, 126, 127, 121]


def lumps(path):
    data = open(path, "rb").read()
    count, offset = struct.unpack("<4xii", data[:12])
    for i in range(count):
        pos, size, name = struct.unpack("<ii8s", data[offset + 16 * i : offset + 16 * i + 16])
        yield name.rstrip(b"\0").decode(), data[pos : pos + size]


def songs(path):
    for name, data in lumps(path):
        if data[:4] == b"MUS\x1a":
            yield name, data


def find(path, lump):
    for name, data in songs(path):
        if name == lump:
            return data
    sys.exit(f"{path}: no MUS lump {lump}")


def events(data):
    """Yields (tick, type, channel, data1, data2), ticks at 140 Hz. A note
    without a velocity gets the channel's last one, as in MUS."""
    p = struct.unpack("<H", data[6:8])[0]
    t = 0
    velocity = {}
    while True:
        b = data[p]
        p += 1
        last, typ, ch = b & 0x80, (b >> 4) & 7, b & 15
        d1 = d2 = None
        if typ <= 4:
            d1 = data[p]
            p += 1
        if typ == 1:
            if d1 & 0x80:
                d1 &= 0x7F
                velocity[ch] = data[p]
                p += 1
            d2 = velocity.get(ch, 127)
        if typ == 4:
            d2 = data[p]
            p += 1
        yield t, typ, ch, d1, d2
        if typ == 6:
            return
        if last:
            delay = 0
            while True:
                b = data[p]
                p += 1
                delay = (delay << 7) | (b & 0x7F)
                if not b & 0x80:
                    break
            t += delay


def scan(args):
    for name, data in songs(args.wad):
        held = set()
        late = []
        n = 0
        t = 0
        for t, typ, ch, d1, d2 in events(data):
            n += 1
            if typ == 0:
                held.discard((ch, d1))
            elif typ == 1:
                held.add((ch, d1))
            elif typ == 4 and d1 == 0 and t > 0:
                late.append(t)
        first = f", first at {late[0] / 140:.1f} s" if late else ""
        print(f"{name:9s} {t / 140:6.1f} s {n:5d} events, {len(late):2d} late instrument changes{first}, {len(held)} notes held at the end")


def dump(args):
    for t, typ, ch, d1, d2 in events(find(args.wad, args.lump)):
        if args.channel is None or ch == args.channel:
            print(f"{t / 140:8.3f} s {TYPES.get(typ, typ):10s} ch {ch:2d} {d1 if d1 is not None else '':>4} {d2 if d2 is not None else '':>4}")


def channels(args):
    info = {}
    on = {}
    for t, typ, ch, d1, d2 in events(find(args.wad, args.lump)):
        c = info.setdefault(ch, {"controllers": {}, "velocities": [], "lengths": [], "first": None})
        if typ == 4:
            c["controllers"].setdefault(d1, d2)
        elif typ == 1:
            c["velocities"].append(d2)
            on[(ch, d1)] = t
            if c["first"] is None:
                c["first"] = t
        elif typ == 0 and (ch, d1) in on:
            c["lengths"].append(t - on.pop((ch, d1)))
    for ch, c in sorted(info.items()):
        if not c["velocities"]:
            continue
        v = c["velocities"]
        length = statistics.median(c["lengths"]) / 140 * 1000 if c["lengths"] else 0
        print(f"ch {ch:2d} instrument {c['controllers'].get(0, '-'):>3}, first note {c['first'] / 140:6.1f} s, "
              f"controllers {dict(c['controllers'])}, velocity {min(v)}-{max(v)}, median note {length:.0f} ms")


def vlq(n):
    out = [n & 0x7F]
    n >>= 7
    while n:
        out.insert(0, 0x80 | (n & 0x7F))
        n >>= 7
    return bytes(out)


def mid(args):
    mask = int(args.mask, 16)
    track = bytearray()
    last = 0

    def emit(t, msg):
        nonlocal last
        track.extend(vlq(t - last))
        track.extend(msg)
        last = t

    # 70 ticks per quarter note at 120 bpm makes one MIDI tick a MUS tick.
    emit(0, b"\xff\x51\x03" + (500000).to_bytes(3, "big"))
    end = int(args.seconds * 140) if args.seconds else None
    for t, typ, ch, d1, d2 in events(find(args.wad, args.lump)):
        if end is not None and t > end:
            break
        end_t = t
        c = 9 if ch == 15 else ch + 1 if ch >= 9 else ch
        if typ == 0:
            emit(t, bytes([0x80 | c, d1, 64]))
        elif typ == 1 and (mask >> ch) & 1:
            emit(t, bytes([0x90 | c, d1, d2]))
        elif typ == 2:
            emit(t, bytes([0xE0 | c, (d1 * 64) & 0x7F, (d1 * 64) >> 7]))
        elif typ == 3 and 10 <= d1 <= 14:
            emit(t, bytes([0xB0 | c, CONTROLLERS[d1], 0]))
        elif typ == 4 and d1 == 0:
            emit(t, bytes([0xC0 | c, d2]))
        elif typ == 4 and 1 <= d1 <= 9:
            emit(t, bytes([0xB0 | c, CONTROLLERS[d1], min(d2, 127)]))
    stop = end if end is not None else end_t
    for c in range(16):
        emit(stop, bytes([0xB0 | c, 120, 0]))
    emit(stop, b"\xff\x2f\x00")
    with open(args.out, "wb") as f:
        f.write(b"MThd" + struct.pack(">IHHH", 6, 0, 1, 70) + b"MTrk" + struct.pack(">I", len(track)) + track)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("scan")
    p.add_argument("wad")
    p.set_defaults(run=scan)

    p = sub.add_parser("events")
    p.add_argument("wad")
    p.add_argument("lump")
    p.add_argument("--channel", type=int)
    p.set_defaults(run=dump)

    p = sub.add_parser("channels")
    p.add_argument("wad")
    p.add_argument("lump")
    p.set_defaults(run=channels)

    p = sub.add_parser("mid")
    p.add_argument("wad")
    p.add_argument("lump")
    p.add_argument("out")
    p.add_argument("--mask", default="FFFF")
    p.add_argument("--seconds", type=float)
    p.set_defaults(run=mid)

    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
