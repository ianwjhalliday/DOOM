# Audio test tools

Tools and inputs for checking changes to `i_sound.c` (the sound mixer, music
player and their audio device), built around its debug options:

- `-sndtest <scenario>` renders a scripted scenario through the mixer, prints
  peak, full scale, wraparound and limiter figures, and plays it. Run it with
  no scenario name for the list. `-sfxvol`, `-musicvol` and `-song <lump>`
  adjust it.
- `-wavdump <file>` writes the `-sndtest` render to a WAV instead of playing
  it. During a game it records what the device plays and writes it on quit.

`-sndtest` renders offline, so a build produces the same samples on every
run. Two builds whose WAVs match byte for byte mix identically, which is the
check for refactors and for the Zig conversion of `i_sound.c`. `-wavdump`
during a game records live, so those recordings vary a little between runs.

The commands below run from `linuxdoom-1.10`, where doom finds the soundfont.
The doom binary is `zig-out/bin/doomzig` on zigbuild (`zig build`) and
`linux/linuxxdoom` on master (`make`).

## sndab.sh

Plays a scenario through build A, then build B, or with `-o DIR` writes both
renders and says whether they match. A and B are binaries or git revisions,
defaulting to HEAD and the working tree.

    tools/audio/sndab.sh pinkies
    tools/audio/sndab.sh -a HEAD~1 crowd -sfxvol 15 -musicvol 15
    tools/audio/sndab.sh -o /tmp/ab music -song D_RUNNIN

## wavstats.py

Measurements on a render or recording: wraparounds and full-scale samples per
window, jumps on audio callback boundaries (gain steps and cut sounds), clicks
per second, and RMS level. `wavstats.py -h` describes each.

## mus.py

Inspects a WAD's MUS songs: a scan of every song for late instrument changes
and notes held at the end, an event dump, per-channel instruments and levels,
and conversion to MIDI for a reference synth such as FluidSynth.

## pinky.lmp

A Doom II demo of MAP08 on skill 4 that crowds pinkies, cacodemons and other
monsters close by and to the sides, with rockets fired into them. It was
recorded to reproduce the cracking of the int16 mix overflowing, and it
exercises hard panning, stacked identical sounds, sound cutoffs and the
limiter. Record a build's audio with:

    DOOMWADDIR=wads/doom2 zig-out/bin/doomzig -file tools/audio/pinky.lmp \
        -playdemo pinky -nodraw -wavdump /tmp/pinky.wav

then compare two builds with `wavstats.py windows` and `wavstats.py boundary`.
`-playdemo` only finds a demo by lump name, so `-file` loads it as the lump
PINKY. Doom also prints that it couldn't open `pinky.lmp` in the current
directory, which is harmless. It plays in real time, about three minutes.
It was recorded with the `2c02371` build; a demo only stays in sync while
game logic is unchanged.
