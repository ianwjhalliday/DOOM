# Ian's Zig Conversion TODOs

## Rules

Do not change original C files (*.c, *.h) beyond fixing any errors or bugs
that must be fixed to compile and run and implementing video, sound, and input.
- Do not change the tabs to spaces
- Do not run a code formatter
- Do not delete dead or extraneous code
- Etc.

Exception: when converting or deleting code on the Zig side, also remove the C
code that only existed to serve it (prototypes, externs, calls, globals). Leave
anything still used by the remaining C code.

(Could consider doing these cleanup things in a fork of the code down the road
as a separate project after zig conversion.)

Convert .c files one by one to zig files. (Check out zig's builtin converter?)
- Zig 0.17 removed `@cImport`; C headers are translated by the build via
  `b.addTranslateC` (see `cimport/*.h` and `build.zig`)

Do not use tabs in zig files (convert to spaces, if zig converter maintains tabs).

## Thoughts

It might be useful to create a list of all the globals and group it to find ones
that are pertinent to game state. E.g. gamemode and demorecording, etc.

## First Things

### C Codebase Prep

[x] Fix compile errors and warnings

[x] Fix crash on startup

[x] Investigate `Demo is from a different game version!` error
 - maybe that can be ignored? Using a 1.9 version WAD on 1.10 might just work?

[x] Add nodisplay mode with printf output for demo files

[x] Add raylib (or SDL2?) and draw screen
    Or consider adding GLFW and OpenGL instead because they have a zig wrappers
    whereas raylib does not
- Used GLFW and OpenGL simple quad + shaders

[x] Keyboard input

[x] Mouse input

[x] There is a bug that appears to be rendering many portals incorrectly,
    zoomed way up close and full vertical
    - Probably due to 32 bit -> 64 bit
    - Nope! Was due to my own removal of that abs() call on unsigned ints
    - Fix was to restore it and then cast to signed int to eliminate the warning

[o] Consider: Might be nice to have a mostly original C codebase that is
    functional before converting to Zig so that it can also be used as an
    experiment to convert to other languages (like Rust? Nim? Python!?)
 - [x] Consider fixing sound (use raylib or SDL2 and run in process?)
    - used miniaudio library and hand rolled mixing
 - [x] Consider implementing MUS midi music
 - [ ] Consider making the code work cross platform (or at least MacOS + Windows)
    - presumably should just work via GLFW, but might be some unix-isms
      since this is the linux port of the game I'm starting with (like ~/.doomrc)
 - [-] Consider joystick/gamepad input for completeness?
    - nah -- don't have a (working) controller to test with
 - [x] Fix gamma option in I_SetPalette (see x11 code)
 - [x] Remap some of the special keys to lettes, e.g. gamma to G and pause to P,
       so its easy to use them on macOS
 - [x] Disable mouse_disabled mode when menu is up or paused to work around GLFW issue

[x] Fix palette issue: pinkies have incorrect pixels (black mostly) depending on lighting
- seems to affect some other sprites/textures too
- turned out to be the fragment shader mishandling palette index 255. It was
  snapping to 1.0 which put it outside the palette texture (i.e. 256) which is black.
  Also 254 and 253 seemed to get the wrong values, one down. Fix was to switch to using
  usampler2D to get the screen's R8 ubyte directly and then pass it to texelFetch()
  instead of texture() as texelFetch takes an unnormalized integer texture coordinate.

[ ] GLFW mouse disabled handling breaks window moving and resizing
- See https://github.com/glfw/glfw/issues/650
- Can try fixing it though after a half hour of trying its non-trivial for me
  not knowing how Cocoa objective-C works

[ ] Fix bug: Game hangs if esc pressed during screen melt
- Seems might be an infinite loop in the melt code

[ ] Consider: Chocolate Doom zeros out bottom two bits of palette rgb channels to
    emulate VGA. However I don't see an obvious difference. Should do the same?

#### Notes on Sound

- Sound distance volume attenuation calculation results in integer volume
  values between 0 and 15
- Menu sound volume sets global maximum sound volume to integer between 1 and 15
- The attentuation uses the max global sound volume as its nominal value
- Thus lowering the volume worsens the volume distance gradient banding
  E.g. max volume 3 will means sounds can only be 0 1 2 or 3
  but a max volume of 15 means sounds can be 0 through 15

- pitch is specified per sound effect definition but appears to never be
  adjusted for anything despite code passing pitch values around
- Not sure but guessing pitch is 8 bit value with 128 = 0 adjustment and
  > 128 equal increased pitch and < 128 equal to decreased pitch

- there are a fixed number of game sound channels, each is dedicated to a single
  playing sound and nothing else
- the game will evict oldest sounds when trying to play a new sound when
  all channels are full
- when a sound is done or too quiet to hear (vol 0) it will be removed from the
  channels freeing up a channel
- this notion of channels has nothing to do with speaker channels and is more
  like audio tracks on a mixing board

- it appears the game has functionality to try to update sound effect
  volume and pan as the game runs but unclear if this ever takes effect
- i.e. do sound effects simply finish before it has a chance to update?
- actually it might be the case the volume makes no difference but pan will
  change easily if the player is turning e.g.

- if the linux sound code is to be believed the sound effects are
  - 11 kHz
  - 2 channel stereo
  - 16 bit

[x] super shotgun sound effects are 22 kHz rather than 11 kHz;
  need to fix mixing... drop every other frame?
- d26707b dropped every other sample, but it counted a callback's worth of
  source samples while filling only half the output, so the 22050 Hz sounds
  (super shotgun reloads, item respawn) played gated at the callback rate
  and lasted twice as long
- fixed properly in 37a417a: the device runs at its native rate and each
  sound steps through its samples at its own rate with linear interpolation

### Zig Issues

[x] Zig cannot handle Obj-C Selector Stubs feature in XCode 14
Needed to recompile glfw3 with `-fno-objc-msgsend-selector-stubs` C flag in order to link
without missing symbols.
-> Consider simply building dependencies as part of build.zig instead
- No longer an issue: Homebrew's glfw 3.5.1 links with Zig 0.17 without any special flags

### Zig Conversion

#### Approach

Convert C code to equivalent verbatim Zig code and add notes in comments on how
possibly to improve the code to be more sane/efficient/zig-like/etc.

[x] Test building with zig via Makefile using CC=zig cc
[x] First build the C code using a zig build file instead of the Makefile.

Consider putting files into their own directories based on their types.
E.g. I_ files into interface/, D_ into doom/, P_ into play/ etc

[x] Start with `z_zone.c`
- Use Zig memory APIs?
  - no for now keep the doom zone memory allocator with its tag purge mechanic
  - would be useful to add some memory usage measurement utilities to compare
    old C implementation vs zig implementation (with higher 8 byte alignment)
    and vs using a different allocator (binned allocator perhaps?)
  - the purge mechanic requires each allocation have a header block though so
    trying a different allocator would probably require not using the purge
    mechanism (or maintaining a separate freelist for purgeables)

[x] do `w_wad.c` to understand the WAD file structure
[x] do I_Error() function
[x] main entry point
[x] D_DoomMain and D_DoomLoop
[x] `f_wipe.c` because it is small and only used by d_main.zig
[x] `m_misc.c` and make defaultfile a slice
[x] `doomdef.h` because bunch of enums used everywhere
[x] `doomstat.h` because provides some globals with enum types defined in doomdef.h/zig
[x] `d_finale.c` because last bit of menu hud string stuff
[x] `v_video.c` because small just under 500 lines
[x] `wi_stuff.c` because ... not sure
[x] `p_inter.c` because it is last am_map.h include
[x] `doomdata.h` because it has various types
[x] `m_bbox.c` because its tiny and only used by zig after p_setup.zig
[x] `p_maputl.c`
[x] `p_map.c`
[x] `p_sight.c` because small and should be quick
[x] `p_enemy.c` because last c file using a bunch of p_maputil and p_map symbols
[x] `p_pspr.c`
[x] `p_floor.c` because T_MovePlane moves every sector special
[x] `p_plats.c` because small thinker + EV_ functions on T_MovePlane
[x] `p_ceilng.c` because small thinker + EV_ functions on T_MovePlane
[x] `p_lights.c` because small and independent
[x] `p_doors.c` because last T_MovePlane user
[x] `p_switch.c` because P_UseSpecialLine dispatches to the EV_ functions above;
    also has the retail switch texture bug (E4M6 gargoyle switches)
[x] `p_spec.c` because it's the P_Find* helper hub, so convert it after its callees
[x] `p_saveg.c` because it archives every special thinker type, so it can use
    their Zig types
[x] `p_spec.h` special structs and enums to Zig, now that no C uses them
  - [x] merge `cimport/system.h` and `cimport/net.h` headers into cimport/doom.h
        now that there is no collision with `close` with p_spec.h gone
[x] `tables.c` because its quick mechanical work and will eliminate a large .c file
[x] `info.c` because its mechanical work and will eliminate a large .c file
[x] `dstrings.c` and `d_englsh.h`/`d_french.h` to Zig string tables
  - `Strings` struct in d_englsh.zig with English field defaults; d_french.zig
    instance overrides what it translates (E4, Plutonia, TNT stay English)
  - Map name tables become array fields; `endmsg` stays a plain array
  - dstrings.zig selects at runtime: `s()` pointer, `table(comptime lang)`
    for the QSPROMPT/QLPROMPT format strings; DOSY passed as an arg
  - Text language separate from `doomstat.language`, which also picks
    doom2f-only lumps (WIOBJ) and the keymap
  - Commit 1: mechanical, text always English. Commit 2: French for
    doom2f.wad and a `-french` arg
[x] `i_sound.c` because it's the last non-refresh (r_*) C file
[x] `r_data.c` because it's the last C user of p_local.h and the renderer's
    data source for textures, flats, sprites and colormaps
  - Unblocked the thinker and state action pointer cleanup, but it waits
    for the r_*.c conversions; see "Thinker and state action pointers" below
[x] `r_draw.c` because its column/span drawers are leaves called only by r_*
  - The other r_ files reach the drawers through `colfunc`/`spanfunc` (set
    in r_main) and the `dc_*`/`ds_*` globals, which stay exported until
    their writers are converted
  - Its other functions only have Zig callers, which switch from `c.`:
    R_FillBackScreen (d_main, g_game), R_DrawViewBorder (d_main),
    R_VideoErase (hu_lib)
  - About 120 of its 867 lines are `#if 0` blocks
[x] `r_plane.c`, the smallest (453 lines). Owns `visplane_t`, whose
    top/bottom arrays are indexed one past each end into pad bytes
  - The Zig VisPlane folds the pads into `top`/`bottom` of
    SCREENWIDTH + 2, indexed `[x + 1]`; comptime asserts check it against
    the C layout r_segs.c still writes
  - `-fno-sanitize=bounds` stays, for a different reason: r_main.c's
    R_ScaleFromGlobalAngle indexes finesine below 0 (see r_main.c below)
[x] `r_things.c`. Sprite names are compared as bytes, so
    `-fno-sanitize=alignment` is gone. `sprites` is a Zig slice of
    SpriteDef/SpriteFrame that f_finale and r_data read directly
[x] `r_segs.c` (746 lines): R_StoreWallRange, R_RenderSegLoop,
    R_RenderMaskedSegRange
  - Visplane writes become `top[rw_x + 1]`/`bottom[rw_x + 1]`
  - All fixed-point arithmetic wraps (the earlier UBSan overflow crash was
    its `rw_bottomtexturemid += sidedef->rowoffset`)
  - `dc_iscale = 0xffffffffu / (unsigned)rw_scale` is an unsigned divide
    stored back as fixed_t: @bitCast both ways
  - `sprtopclip = lastopening - start` and `maskedtexturecol =
    lastopening - rw_x` point before their data so screen columns index
    in; keep them many-item pointers
  - R_RenderMaskedSegRange steps back 3 from R_GetColumn to the column
    start for R_DrawMaskedColumn
  - r_things.zig calls R_RenderMaskedSegRange through `c.`; switch it.
    Keep exported for r_bsp.c: R_StoreWallRange and the globals r_bsp
    sets before calling it (rw_angle1)
  - `-fwrapv` stays until r_main.c is converted too
[x] `r_bsp.c` (580 lines), the BSP traversal; only r_main calls it.
    solidsegs is an ArrayList over a buffer sized so it can't overflow
    (vanilla's 32 could). The clip functions pass a Wall to
    R_StoreWallRange, replacing the curline, frontsector, backsector and
    rw_angle1 globals
[x] `r_main.c`, the hub: view globals and light tables, R_Init,
    R_ExecuteSetViewSize, R_RenderPlayerView and the geometry functions the
    game logic calls (R_PointToAngle2, R_PointInSubsector). No Doom C is
    left: only the miniaudio shim and TinySoundFont, built with -Wall and
    Debug UBSan, no exemptions. Renderer follow-ups it unlocked are under
    "Renderer follow-ups" below

##### Simple API Improvements

[x] W_CacheLumpName API
- provide expected type and print buf params for string
- e.g.
    ```zig
    foo = W_CacheLumpName(patch_t, "AMMNUM{d}", .{i}, .Static);
    ```

## Zig Specific Ideas

Eliminate old DOS or legacy supporting code, consider backporting to C code base

Is it possible to eliminate libc dependency?
- Probably not since will need to render the screen via some library that probably has libc dependency?

Does Zig have a CLI arg parser that would be nicer to use than the hand rolled
code in `D_DoomMain()`?
- maybe but I have since learned that zig's standard library is all over the place, some good some not good

Move globals into struct singletons or module singletons and access them via these singletons
- as opposed to the willy nilly nature of the global state in the original C code base

Think of a Zig idiomatic way to do the I_ exports and i_ modules pattern that id software used to implement different OS/machine specific versions of interfaces used in the game

Consider using
- zig-opengl instead of direct OpenGL.h: https://github.com/MasterQ32/zig-opengl
  - moved to https://github.com/ikskuh/zig-opengl, last pushed 2025-07
  - https://github.com/castholm/zigglgen is the actively maintained alternative
- ZWL instead of GLFW: https://github.com/Aransentin/ZWL/
  - abandoned, no pushes since 2022-06

## Post-Zig Conversion Ideas

- Use ZiggySynth instead of tsf
  - https://github.com/sinshu/ziggysynth, pure Zig port of MeltySynth (C#),
    MIT, one file, on Zig 0.17 as of Oct 2026
  - Scales SF2 initial attenuation by 0.4 like FluidSynth and E-mu hardware,
    and ramps voice gain across each block, the two things tsf.h is
    patched locally for
  - API maps onto the MUS player: processMidiMessage, noteOn/noteOff,
    noteOffAll, reset, render(left, right). Needs an allocator, renders f32
  - Compare against the tsf build with `-sndtest music -song <lump>` WAVs

- Drop miniaudio's C from the repo. The i_sound conversion keeps a C shim
  (miniaudio compiled in a .c file, a few extern functions, opaque device);
  the mixer only needs one native-rate s16 stereo device and a callback
  - zaudio (https://github.com/zig-gamedev/zaudio): Zig wrapper and build
    package for miniaudio, on Zig 0.17. Least effort, no C file in the repo
  - Hand-written backend: CoreAudio AudioUnit default output via externs
    (~100-150 lines), ALSA likewise for Linux. Pure Zig, most learning
  - Ruled out: Mach sysaudio (pinned to Mach's Zig, lives in the mach
    monorepo), zoto (small, Reader-pull model), SDL (heavy unless it also
    replaces GLFW), PortAudio (more C)

- Consider OPL emulation for music, the sound most DOS players heard
  (Sound Blaster FM rather than a General MIDI module)
  - Instrument patches come from the IWAD's GENMIDI lump; no soundfont
  - Chocolate Doom pairs an emulator with a DMX-style driver
    (src/i_oplmusic.c, GPL-2); https://github.com/chocolate-doom/chocolate-doom
  - Nuked-OPL3 is the accurate emulator (C, LGPL-2.1);
    https://github.com/nukeykt/Nuked-OPL3. libADLMIDI packages OPL3 cores
    as a MIDI synth library. No Zig OPL emulator found as of Nov 2026
  - Could sit beside the soundfont synth as an option, and would show how
    the instrument balance (e.g. D_RUNNIN's organ) sounded on FM

- Move COLORMAP out of CPU code and into shader as another lookup texture

- Compile for webassembly and WebGL and get doom running in the browser

- Convert code to other languages for fun and experiment. E.g. python!?
- Try cleaning up the C code to meet modern C standards?
- Make the code as small as possible while still practical and compatible with original code?
  - taking advantage of any modern tech that affords removing code from the code base

- Use more standard CLI args syntax and provide --version and --help
- Arg list response files ... modernize this?
- Move Doom 1 & 2 & mission pack LUTs and specific data into the WAD format
- Use YAML for defining such things
- Use TOML or YAML for default config files. Also arg list response files?
- Do away with shareware restriction checks

- Write a Doom level editor in Zig?
  - Target web browsers?
  - Target MacOS and combo with Swift / modern MacOS UI?

### Remove remaining @intFromPtr/@ptrFromInt tricks

[ ] `p_mobj.zig` P_SpawnMapThing: replace `p_setup.deathmatch_p` with a
    `deathmatch_count` index, which also replaces the subtraction in
    `g_game.zig` G_DeathMatchSpawnPlayer
[ ] `g_game.zig` demo overrun check: `demoend - demo_p < 16`, or make the demo
    buffer a slice/`std.Io.Writer` along with the read side
[x] `s_sound.zig` S_StartSoundAtVolume: delete the link offset-to-address
    conversion. `link` is only tested `!= 0`, so it can stay an index
    (0 = none, `S_sfx[0]` is `sfx_None`)
  - converted to ?Sfx
[x] Remove `statcopy` and `-statcopy` (`@ptrFromInt` of a CLI arg, never used)
- Keep as is, by design:
  - `z_zone.zig` block address arithmetic and the `user < 0x100` sentinels
    are the allocator's own encoding

### Thinker and state action pointers

[x] Replace `p_tick.ActionFn` with typed think and action pointers
    (d7d3061)
  - Thinker holds `kind: *const Kind` and `state` (active, stasis,
    removed). kindOf(T, f) builds think and destroy that recover the *T
    with @fieldParentPtr, so the thinker can be any field and frees go
    through the owner. Each owner declares `thinker_kind`
  - Removed mobjs are skipped explicitly by the iterators and
    P_UnArchiveThinkers; stasis ceilings are recognized by kind; save
    format unchanged (checked with E3M4's crushers, active and in stasis,
    in doomzig and Chocolate Doom)
  - State.action is a tagged union (none, mobj, psp)
  - MObj, the movers, the lights and State dropped extern

### Demo sync test

[x] Rebuild a real demo sync test: `tools/demosync.sh` (usage in its
    header). `-timedemo`'s "timed N gametics" is set by the recording, so
    matching counts only show a demo ran to the end; a desynced demo still
    plays all its tics
  - It builds two revisions (or a revision and the working tree), each
    patched to print a state line after every P_Ticker: gametic, the
    M_Random and P_Random indexes, a mobj count and hash (position,
    momentum, angle, health, state tics, flags, type), hashes of the
    sectors (heights, flats, light, special, tag, sound, attached
    thinker), sides (texture offsets and textures) and line specials, and
    each player's
    position, momentum, angle, health and kill/item/secret counts. It runs
    every IWAD demo plus tools/audio/pinky.lmp through both and reports the
    first differing tic
  - The P_Random index and mobj hash catch desyncs anywhere in the level,
    not only ones that reach the player. A one-value change to P_Random's
    table showed up at tic 754 of doom2 demo1
  - A difference only in rnd (M_Random) isn't a desync: the status bar
    face, sound pitch and menus use it, gameplay doesn't
  - It replaces two scripts from an earlier session's scratchpad, found in
    that session's transcript: demotest.sh compared each player's end-of-
    demo state (position, health, kills/items/secrets), and tictest.sh
    compared each player's position, momentum, angle and health every tic.
    Both patched g_game.zig in the base and candidate copies the same way
  - The patch matches today's g_game.zig and m_random.zig, so revisions
    from before those conversions fail with "patch failed"

### Low detail mode

[x] Make low detail (blocky, half horizontal resolution) mode work (7d8536e
    and the span fix in 762a300)
  - R_DrawColumnLow and R_DrawSpanLow shifted the shared dc_x/ds_x1/ds_x2.
    Walls call colfunc once per tier and sprites once per post with dc_x
    set once per column, so later calls doubled an already doubled x. They
    now double into a local, as Chocolate Doom does
  - R_DrawSpanLow counted in doubled coordinates and drew spans twice as
    long (vanilla linuxdoom bug); it now steps half-width columns
  - Added R_DrawFuzzColumnLow and R_DrawTranslatedColumnLow, selected with
    a new transcolfunc beside fuzzcolfunc. Checked translated sprites by
    temporarily translating every sprite in single player
  - The menu toggle was reconnected earlier; M_ChangeDetail's FIXME is gone

### Local multiplayer testing

[ ] Let several instances on one machine play a net game together, to test
    netplay and the multiplayer-only drawing (other players' translated
    sprites) without a second computer
  - Two things in i_net.zig stop it today:
    - Every node binds DOOMPORT (or -port) and sends to that same port on
      each host, so a second local instance fails with
      `bind: EADDRINUSE`, and -port can't make them differ because it sets
      both the listen and destination port
    - PacketGet matches a packet to a node by source IP only
      (`fromaddress.addr == sendaddress[i].addr`), so every 127.0.0.1
      instance matches the first node
    - Packets go out through sendsocket, which is never bound, so their
      source port is ephemeral. Matching on port needs the source port to
      be the sender's listen port: send through insocket (a UDP socket
      can do both) and drop sendsocket
  - Change: accept `host:port` in the -net host list (plain `host` still
    means DOOMPORT), use -port only for this instance's listen port, and
    match nodes on address and port. About 20-30 lines in I_InitNetwork
    and PacketGet. Then, in two terminals:
    `doomzig -net 1 .127.0.0.1:5030 -port 5029` and
    `doomzig -net 2 .127.0.0.1:5029 -port 5030`, with the same -skill,
    -warp etc.; they meet in D_ArbitrateNetStart
  - Loopback aliases (`sudo ifconfig lo0 alias 127.0.0.2 up`) don't avoid
    a code change: BindToLocalPort binds INADDR_ANY, so the ports still
    collide
  - Tested so far (December 2026): a two-player deathmatch between two
    laptops. Moving around, collecting items and shooting all work. It first
    panicked on a resend request, fixed in cbb5012.
  - Not tested yet: 3-4 players, co-op, -altdeath

### Windows port

Findings from a trial compile for `x86_64-windows-gnu` from the Mac
(2026-12-19, cbb5012). These are the first errors reported, so more may appear
once they're fixed.

Suggested order: small fixes, then GLFW and OpenGL with networking stubbed out
to get single player running, then networking.

Small fixes:

- [ ] w_wad.zig: `LumpInfo.handle` is a `c_int` with -1 as the sentinel, but
      Windows file handles are pointers (W_AddFile and the read path both fail
      to compile)
  - Storing a `?std.Io.File` per lump grows LumpInfo. A small index into a
    table of open files avoids that.
  - Worth doing on the Mac anyway
- [ ] i_system.zig: I_InstallSigint uses `std.posix.sigaction`, which Windows
      doesn't have. Skip it there or use `SetConsoleCtrlHandler`.
- [ ] i_sound_device.c: add `#include <stdint.h>`. miniaudio supports Windows,
      and tsf.c already compiles.
- [ ] d_main.zig: IdentifyVersion exits if `HOME` isn't set, which is usual on
      Windows. Fall back to `USERPROFILE`.

Graphics:

- [ ] build.zig: get a Windows GLFW, either prebuilt or built from source by
      build.zig. The build currently finds Homebrew's Mac library. Also link
      opengl32, gdi32, user32 and shell32 as needed.
- [ ] i_video.zig: load the roughly 30 `gl*` functions with
      `glfwGetProcAddress` after creating the context. Windows only exports
      GL 1.1, and glcorearb.h doesn't declare the prototypes by default.

Networking (i_net.zig):

- [ ] Replace the POSIX socket code (`getaddrinfo`, `fcntl`, errno)
  - Try `std.Io.net` first, for all platforms. 0.17 has UDP `bind`, `send` and
    `receiveTimeout`. Not yet checked: whether a zero timeout works for Doom's
    non-blocking polling, and how well it works on Windows.
  - Otherwise Winsock: `WSAStartup`, `ioctlsocket`, `WSAGetLastError`
  - If sendsocket is dropped for insocket (see Local multiplayer testing),
    Windows can fail a receive with WSAECONNRESET when an earlier send reached
    a machine that wasn't listening yet. Treat that as "no packet".
- [ ] Test a net game between Windows and the Mac. It should work: the packet
      structs have fixed layouts and multi-byte fields are byte-swapped.

Windows dev environment (expected steps, not tried yet):

- [ ] Install Zig 0.17.0, to match mise.toml: either mise or the zip from
      ziglang.org, unpacked and added to PATH
  - Visual Studio shouldn't be needed: Zig bundles its own C compiler and the
    MinGW headers and libraries for the `windows-gnu` target
- [ ] Get GLFW (see Graphics). If build.zig builds it from source, there's
      nothing to install.
- [ ] Copy the WADs over, as they aren't in git. The soundfonts are. Run from
      linuxdoom-1.10 so the relative soundfont path resolves.
- Alternative: cross-compile on the Mac with
  `zig build -Dtarget=x86_64-windows-gnu` and copy over the exe, WADs and
  soundfont. Windows then needs no tools until something has to be debugged
  there.

### Mute sound when the window isn't focused

[ ] Silence an instance's audio while its window is in the background,
    e.g. for the local multiplayer testing above. linuxdoom has no
    -nosound either
  - i_video.zig registers glfwSetWindowFocusCallback next to its key and
    mouse callbacks; the callback sets a flag in i_sound.zig
  - While it's set, I_AudioCallback still renders music and mixes sounds,
    so their timing carries on, but writes silence to the device. About
    15 lines

### Patch and post interface

[ ] Name Doom's picture format once instead of decoding it by hand. Done:
    r_patch.zig with Patch, Column, Post and PostIterator; v_video's
    V_DrawPatch, V_DrawPatchFlipped and V_DrawPatchCol (which replaced
    f_finale's F_DrawPatchCol) use them. Left: r_data (PatchColumns' "offset + 3",
    R_DrawColumnInCache) and r_things (R_DrawMaskedColumn) still walk posts
    by hand. Originally
    v_video (V_DrawPatch, V_DrawPatchFlipped), f_finale (F_DrawPatchCol),
    r_data (PatchColumns, R_DrawColumnInCache, the header reads in
    R_InitSprites) and r_things (R_DrawVisSprite, R_DrawMaskedColumn) all
    read byte 8 for the column offsets, `+ 3` for a post's pixels,
    `length + 4` to the next post, and 0xff for the end
  - Sketch, e.g. r_patch.zig:
    ```zig
    pub const Patch = struct {
        bytes: [*]const u8,
        pub fn width(self: Patch) i16 { return std.mem.readInt(i16, self.bytes[0..2], .little); }
        // height 2..4, leftOffset 4..6, topOffset 6..8
        pub fn column(self: Patch, x: usize) Column {
            const ofs = std.mem.readInt(u32, self.bytes[8..][x * 4 ..][0..4], .little);
            return .{ .bytes = self.bytes + ofs };
        }
    };
    pub const Column = struct {
        bytes: [*]const u8,
        pub fn posts(self: Column) PostIterator { return .{ .next_post = self.bytes }; }
    };
    pub const Post = struct { topdelta: u8, pixels: []const u8 };
    pub const PostIterator = struct {
        next_post: [*]const u8,
        pub fn next(it: *PostIterator) ?Post {
            const header = it.next_post;
            if (header[0] == 0xff) return null;
            const length = header[1];
            // top delta, length, pad, pixels, pad
            it.next_post += @as(usize, length) + 4;
            return .{ .topdelta = header[0], .pixels = header[3..][0..length] };
        }
    };
    ```
    Callers become `var posts = patch.column(x).posts(); while
    (posts.next()) |post| { ... post.topdelta, post.pixels ... }`
  - Awkward spots:
    - R_DrawTranslatedColumn reads the pad byte before pixels[0] when the
      first row rounds to -1; `post.pixels.ptr - 1` works while dc_source
      is a pointer. Once the drawers take slices, Post could carry that
      byte
    - r_data's column lookup stores "offset + 3" so R_GetColumn returns
      the first post's pixels, and R_RenderMaskedSegRange steps back 3
      for R_DrawMaskedColumn
    - Callers pass `*c.patch_t` (W_CacheLumpName(*c.patch_t, ...)); add a
      `Patch.fromC` or a W_CacheLumpName form returning Patch
  - Doesn't depend on the C renderer: every reader listed above is Zig
    now (r_things included), so it can go in as a commit of its own any
    time

### Renderer follow-ups

[ ] Pass r_segs' per-wall state as a struct from R_StoreWallRange to
    R_RenderSegLoop instead of the rw_* globals (rw_scale, rw_scalestep,
    rw_offset, rw_centerangle, rw_distance, topfrac/bottomfrac and steps,
    pixhigh/pixlow and steps, the tier textures and marks). rw_distance is
    passed alone for now; the struct replaces it
[ ] Replace the dc_*/ds_* globals with parameter structs passed by
    pointer, keeping one function pointer type per drawer kind so
    colfunc/spanfunc still switch variants:
    ```zig
    const ColumnParams = struct {
        x: usize,
        yl: usize,
        yh: usize,
        texturemid: fixed_t,
        iscale: fixed_t,
        source: []const u8,
        colormap: *const Colormap,
        translation: ?*const [256]u8 = null,
    };
    const ColumnFn = *const fn (*const ColumnParams) void;
    ```
    and a SpanParams likewise. A caller fills one per wall or sprite and
    updates x and the row range per column. The globals are DOS history:
    the assembly drawers read them at fixed addresses, a `void (*)(void)`
    pointer let every variant share one signature, and values set once per
    wall weren't passed again per column. The low detail drawers (which
    double dc_x, ds_x1/ds_x2 in place) and the fuzz drawer (which clamps
    dc_yl/dc_yh) would adjust local copies instead; fuzzpos stays a global
    since its pattern carries on across calls
[ ] Pass each post's pixels to the drawers as a slice instead of
    `dc_source`. R_DrawTranslatedColumn reads `dc_source[-1]` (the post's
    padding byte) when the first row rounds to -1, so handle that where the
    post is set up (see "Patch and post interface")
[x] Drop `ylookup` and `columnofs`: the drawers index the typed screen 0
    at [viewwindowy + y][viewwindowx + x], so every pixel write is
    bounds-checked (762a300)
[x] Lay finetangent out directly before finesine in m_angle.zig, one
    combined table in DOS's tables.c order with both names as views into
    it. vanillaFineSine and vanillaFineTangent are plain indexes into it
    (d083808). R_ScaleFromGlobalAngle (negative finesine
    index), R_RenderSegLoop (finetangent past its end) and G_CheckSpot use
    them

### Remaining C header declarations

[x] Move what the Zig code still reaches through `c.` into Zig, until the
    Doom headers can be deleted and cimport/doom.h holds only libc and
    socket headers. Done: no Doom header remains, and the libc header
    module went too (319fbf0). Counts are `c.` uses. Each batch was
    roughly one commit:
  - [x] 1. Use Zig definitions that already exist, drop exports and
    callconv(.c) no C needs, trim cimport/doom.h and delete 21 headers
    (345f447)
  - [x] 2. boolean: c.boolean (22), c.true (30), c.false (157) (53438d8).
    doomtype.h stays: p_local.h and r_defs.h still use boolean, through
    other headers. Savegame fields used a 4-byte SaveBool bridge until the
    savegame split (see "Savegame format"). Zig-owned globals become `bool`: fastparm, modifiedgame,
    netgame, playeringame, st_stuff's oldweaponsowned. Struct
    fields in savegames stay 4 bytes (Player's cards, backpack,
    weaponowned, didsecret; the movers' crush), so they need a 4-byte bool
    type or explicit conversion in p_saveg. P_ChangeSector's crunch
    parameter and d_main.toDoomBoolean go with it
    - deathmatch isn't a boolean: 0 cooperative, 1 deathmatch, 2
      altdeath (-altdeath, demo headers, net packets). Make it an enum
    - fastparm and playeringame are read from demo bytes, so those reads
      become `!= 0`. d_net's doomcom.deathmatch is part of the network
      driver struct and keeps its C type
    - intercept_t.isaline (p_local.h) is the only boolean left in a
      C-header type in use (5 uses in p_map and p_maputil). Moving
      intercept_t and divline_t to p_maputil in this batch, instead of
      batch 4, removes the last c.true and c.false
  - [x] 3. Game constants from p_local.h and d_event.h (6c843a7).
    Blockmap constants and MAXRADIUS to p_setup, the ranges to p_map,
    VIEWHEIGHT to p_user, MAXHEALTH and BASETHRESHOLD to p_inter,
    MAXEVENTS to d_main, PLAYERRADIUS to am_map. PT_* became the
    PathFlags struct; BT_*/BTS_* became TicCmd.buttons, a packed
    union(u8) of Normal and Special packed structs. Deleted p_local.h,
    d_event.h, m_fixed.h and doomdef.h
  - [x] 4. Map data types (10f9858): mapdefs.zig holds Vertex, Sector,
    Subsector, SlopeType, Line, Seg, Side and Node as plain structs with
    Zig pointers; soundorg is a Vertex. Divline and Intercept (a tagged
    union of line and thing) moved to p_maputil. r_defs.h was trimmed to
    the patch types, and d_think.h, doomdata.h, info.h, p_mobj.h and
    tables.h were deleted. Follow-ups:
    - [x] Sector.lines as a []*Line slice, dropping linecount. Keep the
      p_floor lowerAndChange BUG loop bounded by the neighbor's line count
      while indexing sec's lines, for demo sync (39f9afd)
    - [x] Zig-ify fields: c_short indexes, sidenum's -1 for no side,
      specialdata as ?*Thinker (bbox arrays became BBox in 7c730a1).
      Subsector.segs and Line.frontside/backside (39f9afd), LineFlags
      (182678d), specialdata (700e0b2), Node.Child (e1d5beb), Zig int
      types with u16 texture and flat numbers (70a0b04)
  - [x] 5. patch_t and column_t: r_patch.zig's Patch (an extern struct of
    the 8-byte header) with column() and posts() (see "Patch and post
    interface"). Deleted r_defs.h and doomtype.h, the last Doom C. d_main's
    getchar became a std.Io stdin read. The libc and socket uses then
    moved to std (319fbf0), and cimport/doom.h and the "c" module are gone.
    Only cimport/glfw.h (GLFW, OpenGL) is still translated

### Other cleanups noticed

[x] Zig-to-Zig `extern var` declarations and game-code `export`s with no C
    reader (345f447). Left: myargc and myargv stay exported until they're
    replaced by the args slice, and I_Error keeps callconv(.c) for its C
    varargs (see below)
[x] Replace myargc/myargv with the args slice, and drop their exports
    (164b543)
[x] I_Error takes a comptime format string and an argument tuple instead
    of C varargs, and drops callconv(.c) (95119f2). The compiler checks
    each call's format; %.*s/%.8s names pass std.mem.sliceTo(name, 0).
    Builds with runtime safety print the caller's stack trace
[ ] usemouse and usejoystick (m_misc) are loaded from and saved to the
    config file but never read. Keep them for config compatibility or
    drop them
[x] Audit `extern struct`s now that no C reads them. Keep `extern` where
    a byte layout matters: WAD formats (doomdata, w_wad, r_patch's Patch),
    network packets (d_net, d_ticcmd), the WAV and PCX headers, z_zone's
    MemBlock and MemZone, and p_saveg's Saved* structs. MObj, the movers,
    the lights and State dropped it in d7d3061. Player, PspDef,
    WeaponInfo, BBox, CheatSeq and Event dropped it in 7c730a1;
    Sector.blockbox, Line.bbox and Node.bbox are BBox, and fromArray,
    toArray and the offset checks are gone. Follow-ups that extern
    blocked (slices, tagged unions and std.EnumArray aren't allowed in an
    extern struct):
    [x] Event as a tagged union (f78633f): key_down, key_up, mouse and
        joystick with named fields; EventType is gone. Responders and
        D_PostEvent take Event by value
    [x] CheatSeq as a plain code, a parameter count, params and a
        position (410e18a). The scramble table, the byte sequences and
        cht_GetParam are gone; a mismatched key is retried against the
        first letter, so "iiddqd" works
    [x] Player.message as ?[]const u8 (14fe355). Formatted messages use
        bufPrint's slice; message_dontfuckwithme and
        message_nottobefuckedwith are force_message and message_protected
    [x] WeaponType's NUMWEAPONS/NoChange and AmmoType's NUMAMMO/NoAmmo
        members replaced by optionals (feffe6e): pendingweapon is
        ?WeaponType and WeaponInfo.ammo is ?AmmoType. SavedPlayer maps
        null pendingweapon to vanilla's wp_nochange (10)
    [x] Player's enum-indexed arrays (powers, cards, weaponowned, ammo,
        maxammo, psprites) as std.EnumArray (0ed2444). hasCard is gone;
        p_inter's maxammo/clipammo and st_stuff's idbehold cheats are
        EnumArrays too. saveValue/loadValue copy an EnumArray's .values,
        and assertVanillaOrder in p_saveg pins each saved enum to
        vanilla's member order. WeaponInfo and its table moved from
        d_items into doomdef behind WeaponType.info(); d_items.zig is gone
[x] Console output straight through Zig and i_system/i_net on std
    (319fbf0): unbuffered std.Io.File writers replace CFileWriter;
    -debugfile is a std.Io.File writer; I_GetTime uses the monotonic
    .awake clock (and d_main's "tics is negative" print is gone);
    I_WaitVBL uses io.sleep; SIGINT via std.posix.sigaction in
    I_InstallSigint; -net uses Ip4Address.parse and getaddrinfo.
    cimport/doom.h and the "c" module are deleted. Not planned yet:
    std.Io.net in place of the std.c socket calls
[x] Type v_video.screens as five static [SCREENHEIGHT][SCREENWIDTH]
    arrays (8f3e2a3). Screen 4 (status bar background) is full size now.
    V_CopyScreen, V_TileFlat and V_DrawPatchCol were added; I_ReadScreen,
    V_Init, V_DrawBlock and f_wipe's ColorXForm went. R_VideoErase copies
    rectangles
[ ] Validate config values on load. M_LoadDefaults stores whatever the
    file holds, and most numeric settings are used unchecked as indexes or
    positions: detaillevel (detailNames), show_messages (msgNames),
    usegamma (gammatable, 5 entries), key_* (gamekeydown, 256),
    mouseb_*/joyb_* (mousebuttons/joybuttons are [*]bool into 4- and
    5-element arrays, so not even Debug catches it), screenblocks (view
    wider than the screen above 11), mouse_sensitivity and the volumes
    (menu thermometer dot drawn off screen; S_Init only rejects volumes
    outside 0-127), snd_channels (0 or huge). Give each Default an optional
    valid range and clamp to it on load. Vanilla doesn't check; Chocolate
    Doom checks some
[x] Sound origins: s_sound.Origin, a union of *MObj and *sector_t,
    replaces passing sector soundorg cast to an mobj, so sound no longer
    ties MObj's layout to degenmobj_t (2fdcabe). Buttons keep their line
    and get the sector from it; the release pop plays at the switch's
    sector instead of vanilla's garbage address. Null-origin sounds still
    cut each other off as in vanilla (stacking menu clicks sounded better,
    weapon pickups worse; a menu-only S_StartMenuSound could stack them)
[x] Sector.soundtraversed as a small enum (dc21683): Sector.SoundTraversal
    is untraversed, open or blocked_once, and P_RecursiveSound takes it in
    place of soundblocks. The flood's revisit check is improvesOn
[x] Sector.special as a non-exhaustive enum(i16) with a trailing `_`, so
    PWADs' unknown values still load (330d11d). A small fixed set: lights (1-4, 8,
    12, 13, 17), damage floors (4, 5, 7, 16), secret (9), door timers (10,
    14) and exit damage (11). P_PlayerInSpecialSector and P_SpawnSpecials
    switch on them as magic numbers
[ ] Line.special as an enum too: the same idea at a much bigger scale,
    with over 100 linedef specials across several large switches
    (P_CrossSpecialLine, P_ShootSpecialLine, P_UseSpecialLine and the
    others). Do it after Sector.special
[ ] MObj.flags (MF_*) as a packed struct(u32), like LineFlags.
    MF_TRANSLATION is a 2-bit field (bits 26-27, MF_TRANSSHIFT) that
    becomes a u2. The mobjinfo table's OR'd flags become struct literals,
    and masks like `flags & (MF_SOLID | MF_SPECIAL | MF_SHOOTABLE)` become
    field checks or a helper. Its own commit: mobj flags drive the
    simulation, so a demo desync should bisect to it alone
[ ] Handle WAD byte order in the WAD reading layer, so the map loaders
    (P_Load*) drop the SHORT()/USHORT() around every field. Loaders could
    then inline locals like P_LoadLineDefs' frontsidenum/backsidenum

### Savegame format

[x] Write and read vanilla's 32-bit savegame layout, the same bytes as DOS
    and Chocolate Doom, instead of raw 64-bit structs. p_saveg has Saved*
    extern structs for the format and converts with comptime toSaved and
    fromSaved, matching fields by name. Indexes replace pointers, DOS's
    packing gives mobj_t 154 bytes and floormove_t 42, and the data is
    little-endian on any host. Saves load in both directions with Chocolate
    Doom once the header's "version 110" is patched to "version 109"
  - Converted the old saves with a temporary -oldsave option that loaded
    with the old readers and saved straight back out
[x] Remove SaveBool: the live Player, Floor, Ceiling and Plat fields
    become bool, since the converters handle bool <-> i32 (3d12859)
[ ] Decide the header version: keep linuxdoom's "version 110", write
    "version 109" for Chocolate Doom, or accept both on load
[ ] Fire flickers aren't saved (vanilla bug), so after a load their sectors
    stay at a fixed light. Keeping the flickers level setup spawned, and
    re-adding them after P_InitThinkers, fixes it without changing the
    format (tested on E4M2). T_FireFlicker calls P_Random, so play after a
    load diverges from vanilla's. Fits a mode not bound to vanilla
    compatibility


### Make the info tables immutable

[ ] `info.zig` `states` and `mobjinfo` are `var` only because G_InitNew
    rewrites SARG tics and the BRUISERSHOT/HEADSHOT/TROOPSHOT speeds in place
    for -fast and Nightmare. Make them `const` and apply the fast-monster
    values as an override where tics and speed are read (P_SetMobjState,
    P_SpawnMissile and friends)
  - The in-place halving compounds: with -fast every G_InitNew (new game,
    save load) halves the tics again. Reproduce that for demo sync or drop it
    deliberately

### Headphone panning comfort

[ ] Sounds at full separation are uncomfortable on headphones: the far ear
    gets them at -14 dB (sep 32 of s_sound's 32-224 range, through the
    equal power pan law in `i_sound.c` panVolumeToLR), and turning sweeps
    every sound across the full width in a fraction of a second because sep
    follows the sine of the angle to the source
  - In real life and on speakers both ears hear every source, the far ear
    about 0.3-0.7 ms later and duller from head shadow. Headphones give each
    ear one channel only, so a big level difference with no delay or
    dulling sounds stuck at one ear and tires with fast swings
  - Remedies, cheapest first:
    - Narrower stereo width: scale sep toward center before the pan law.
      A width of 0.68 puts the far side at about -8 dB. One line, also eases
      one-sided pile-ups for the limiter, but narrows speakers too. 0.75 is
      a modest default
    - Crossfeed: mix a low-passed (~700 Hz), ~0.3 ms delayed copy of each
      output channel into the other at -6 to -9 dB, music included. About
      20-30 lines (one-pole filter and a short delay line per channel).
      Speakers already crossfeed acoustically, so make it opt-in, e.g.
      `-crossfeed`
    - HRTF binaural filtering per sound direction: far more work
  - Add a `pan` -sndtest scenario that sweeps a sound side to side at the
    speed of a fast turn to judge them

### Stop burning a core while waiting for the next tic

[ ] doomzig uses ~100% of a core (97-99% measured during -playdemo). The
    wait loop in `d_net.zig` TryRunTics spins on NetUpdate until the next
    1/35 s tic is due, which cost nothing on single-tasking DOS. Nothing
    else sleeps: I_WaitVBL's usleep has few callers, and no
    glfwSwapInterval is set, so presenting doesn't wait for vsync either
  - Sleep for the time left until the next tic instead, e.g. usleep, or
    glfwWaitEventsTimeout so input still wakes it promptly
  - Only how the wait is spent changes, and tics run at the same times, so
    demo sync is unaffected

### Sound pitch variation

[ ] The mixer ignores the pitch s_sound passes to I_StartSound and
    I_UpdateSoundParams. db5f6e9 (Delete old linux sound code) dropped it
    with the original mixer, and the miniaudio mixer never added it back.
    Decide whether to restore it, perhaps behind a flag
  - Original linuxdoom i_sound.c (`git show 4eb368a:linuxdoom-1.10/i_sound.c`)
    built `steptable[256]` as `pow(2.0, i/64.0) * 65536` around the middle:
    pitch 128 is normal speed, 64 steps an octave. I_StartSound passed
    `steptable[pitch]` as the playback step (line 495). Pitch was fixed at
    the start; I_UpdateSoundParams was an empty "UNUSED" stub
  - s_sound varies it with M_Random (original s_sound.c:326-340): +-8 for
    the saw sounds, +-16 (about a sixth of an octave) for the rest, none for
    itemup and tink. The chaingun (`chgun`, a link to `pistol`) gets pitch
    150, the pistol sample about 27% faster
  - DOS Doom dropped pitch shifting after v1.2 as I recall (unverified), so
    v1.9 plays every sound at its recorded pitch. Chocolate Doom follows v1.9
    by default with pitch shifting as an option. Restoring it sounds like
    linuxdoom and early DOS instead of v1.9
  - M_Random is the non-gameplay RNG, so demo sync is unaffected either way
  - With the 32.32 resampler it's one line in I_StartSound, scaling
    `step` by `2^((pitch - 128) / 64)`. -sndtest scenarios pass NORM_PITCH
    (128), so their renders stay identical

### Bug fixes and improvements?

- Loading save games does not restore mobj targets and crashes in a few places
  - P_SpawnMissile callers notably, A_SpawnFly, mancubus attack
- Loading save games does not restore final boss spawn targets (hack fixed by running A_BrainAwake for map30)

- attempt to simplify code in general? Try to make it smaller, less to work with?
- separate engine systems from game content?

- can do away with i_* system specific implementations if zig already abstracts it away?

# C to Zig Pain Points

- adding and subtracting differing types of integers require @intCast and this comes up all the time, particularly in code that uses signed ints for indexing arrays
- alignment is a big pain in old C code that just reinterprets data as structs straight from disk reads or other IO buffers
- ~~pointer subtraction for e.g. determining element index from base array isn't supported yet https://github.com/ziglang/zig/issues/1738~~
  - Supported now (verified on 0.17): `p - q` on `[*]T`, `*T`, or `[*c]T` pointers with the
    same child type gives the element count as a `usize`. Wraps silently if `p < q`.
  - Existing `@intFromPtr(a) - @intFromPtr(b)` sites can be simplified
  - [x] Bug introduced in conversion: p_inter.zig and p_mobj.zig use the byte difference as
        an element index (see p_inter.c `target->player-players` and p_mobj.c `S_PLAY_RUN1` check)
- working with enums in array indices is annoying
- enumFromInt does determine result type in comparison to enum value
  - 0.17 deprecates `@enumFromInt`/`@intFromEnum` for `@fromBackingInt`/`@backingInt`.
    `@fromBackingInt` requires exactly the enum's backing int type, so wider ints need an `@intCast`

- global variables are a bit odd with imports
  - var X = @import("foo.zig").X;
  - Does this create a binding such that modifying `x` will modify it for both modules or does it create a copy at startup with two separate variables one for ecah module?
  - I have assumed the latter but not verified.
  - Assuming the latter the proper way to modify it then becomes accessing it through the import itself:
    - `var foo = @import("foo.zig"); ... foo.x = blah;`
  - Verified on 0.17: when `X` is a `var` it doesn't compile ("initializer of container-level
    variable must be comptime-known"). Access it through the import, or alias it with a
    pointer: `const x = &@import("foo.zig").x; ... x.* = blah;`


 - it is annoying to do `somearray[@intFromEnum(Enum.value)]`
   - would be great if could declare arrays with enums instead of size
     and then be able to index directly with shorthand
     ```zig
     const Enum = enum { A, B };
     var somearray = [Enum]bool;
     somearray[.A] = false;
     somearray[.B] = true;
     ```
   - `[Enum]T` still doesn't exist in 0.17, but `std.EnumArray(Enum, T)` does this:
     `var a = std.EnumArray(Enum, bool).initFill(false); a.set(.A, true); a.get(.A)`
     (Player's arrays use it since 0ed2444)
