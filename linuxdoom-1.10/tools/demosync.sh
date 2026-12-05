#!/usr/bin/env bash
# Demo sync check: plays demos through two builds and compares game state
# tic by tic.
#
#   demosync.sh [-a A] [-b B] [demo...]
#
# A and B are git revisions; B can also be "work", the working tree. A
# defaults to HEAD and B to the working tree. Each build is a copy of the
# source with g_game.zig patched to print one line of state after every
# P_Ticker:
#
#   TIC <gametic> rnd=<M_Random index> prnd=<P_Random index> mobjs=<count>
#       hash=<mobjs> sectors=<hash> sides=<hash> lines=<hash>
#       p0 x= y= z= mx= my= a= hp= k= i= s= ...
#
# The P_Random index advances on every gameplay random number, monster AI
# included. The hashes cover:
#   mobjs:   position, momentum, angle, health, state tics, flags and type
#   sectors: floor and ceiling heights and flats, light level, special, tag,
#            the sound that woke monsters, and whether a thinker (floor,
#            door, plat, light) is attached
#   sides:   texture offsets, which scrolling walls move, and textures,
#            which switches change
#   lines:   specials, which one-shot triggers clear
# so a desync anywhere in the level shows up, not only in the players. The
# two logs are compared and the first differing tic is printed.
#
# rnd is the M_Random index, which the status bar face, sound pitch and
# menus draw from but gameplay never does. A difference only in rnd means
# one of those changed, not that the game desynced.
#
# -timedemo's "timed N gametics" can't tell builds apart: a demo plays all
# of its recorded tics whether it stays in sync or not.
#
# A demo is <wad>:<demo>, where <wad> is a directory under wads/ and <demo>
# is a demo lump name, or a path to a .lmp file, which is loaded with -file.
# The default runs every IWAD demo plus tools/audio/pinky.lmp:
#
#   demosync.sh
#   demosync.sh -a HEAD~3 doom2:demo2
#   demosync.sh doom2:tools/audio/pinky.lmp
#
# The patch targets the current g_game.zig and m_random.zig. A revision
# from before they were converted fails with "patch failed".
#
# Builds and logs go under ${TMPDIR:-/tmp}/demosync. A revision's build is
# reused while this script is unchanged.
set -e

src=$(cd "$(dirname "$0")/.." && pwd)
script=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
cache=${TMPDIR:-/tmp}/demosync
a=HEAD
b=work
while getopts "a:b:" opt; do
  case $opt in
    a) a=$OPTARG ;;
    b) b=$OPTARG ;;
    *) sed -n '2,47p' "$0"; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
if [ $# -gt 0 ]; then
  demos="$*"
else
  demos="doom1:demo1 doom1:demo2 doom1:demo3 doom2:demo1 doom2:demo2 doom2:demo3
         doomu:demo1 doomu:demo2 doomu:demo3 doomu:demo4 doom2:tools/audio/pinky.lmp"
fi

# The state line, inserted after the P_Ticker call in G_Ticker.
tic_print='            {
                const ds_rnd = @import("m_random.zig");
                var ds_it = @import("p_tick.zig").mobj_thinkers();
                var ds_hash = std.hash.Wyhash.init(0);
                var ds_mobjs: usize = 0;
                while (ds_it.next()) |m| {
                    ds_mobjs += 1;
                    std.hash.autoHash(&ds_hash, .{ m.x, m.y, m.z, m.momx, m.momy, m.momz, m.angle, m.health, m.tics, m.flags, m.type });
                }
                const ds_setup = @import("p_setup.zig");
                // Revisions before the pointer copies were dropped name the slices *_slice.
                const ds_sector_list = if (@hasDecl(ds_setup, "sectors_slice")) ds_setup.sectors_slice else ds_setup.sectors;
                const ds_side_list = if (@hasDecl(ds_setup, "sides_slice")) ds_setup.sides_slice else ds_setup.sides;
                const ds_line_list = if (@hasDecl(ds_setup, "lines_slice")) ds_setup.lines_slice else ds_setup.lines;
                var ds_sectors = std.hash.Wyhash.init(0);
                for (ds_sector_list) |s| {
                    std.hash.autoHash(&ds_sectors, .{ s.floorheight, s.ceilingheight, s.floorpic, s.ceilingpic, s.lightlevel, s.special, s.tag, s.soundtraversed, s.specialdata != null });
                }
                var ds_sides = std.hash.Wyhash.init(0);
                for (ds_side_list) |s| {
                    std.hash.autoHash(&ds_sides, .{ s.textureoffset, s.rowoffset, s.toptexture, s.bottomtexture, s.midtexture });
                }
                var ds_lines = std.hash.Wyhash.init(0);
                for (ds_line_list) |l| std.hash.autoHash(&ds_lines, l.special);
                std.debug.print("TIC {d} rnd={d} prnd={d} mobjs={d} hash={x} sectors={x} sides={x} lines={x}", .{ gametic, ds_rnd.rndindex, ds_rnd.prndindex, ds_mobjs, ds_hash.final(), ds_sectors.final(), ds_sides.final(), ds_lines.final() });
                for (playeringame, &players, 0..) |ds_in, *ds_pl, ds_i| if (if (@TypeOf(ds_in) == bool) ds_in else ds_in != 0) {
                    const m = ds_pl.mo.?;
                    std.debug.print(" p{d} x={d} y={d} z={d} mx={d} my={d} a={d} hp={d} k={d} i={d} s={d}", .{ ds_i, m.x, m.y, m.z, m.momx, m.momy, m.angle, ds_pl.health, ds_pl.killcount, ds_pl.itemcount, ds_pl.secretcount });
                };
                std.debug.print("\n", .{});
            }'

# Patches the source tree in $1 to print the state line and builds it.
patch_and_build() {
  local dir=$1
  TIC_PRINT=$tic_print perl -0pi -e 's/(\n            P_Ticker\(\);\n)/$1$ENV{TIC_PRINT}\n/' "$dir/g_game.zig"
  perl -0pi -e 's/^export var rndindex/pub export var rndindex/m; s/^var prndindex/pub var prndindex/m' "$dir/m_random.zig"
  if ! grep -q '"TIC ' "$dir/g_game.zig" || ! grep -q '^pub var prndindex' "$dir/m_random.zig"; then
    echo "patch failed in $dir" >&2
    return 1
  fi
  (cd "$dir" && zig build >&2) || { echo "build failed in $dir" >&2; return 1; }
}

# Prints the path of a patched build of revision $1, building it if needed.
resolve() {
  local dir
  if [ "$1" = work ]; then
    dir=$cache/work
    mkdir -p "$dir"
    # Keep the copy's .zig-cache so rebuilds are incremental.
    rsync -a --delete --exclude .git --exclude .zig-cache --exclude zig-out "$src/" "$dir/"
    echo "building the working tree in $dir" >&2
    rm -f "$dir/zig-out/bin/doomzig"
    patch_and_build "$dir" || return 1
  else
    local sha key
    sha=$(git -C "$src" rev-parse --verify "$1^{commit}")
    key=$(shasum "$script" | cut -c1-8)
    dir=$cache/$sha-$key
    if [ ! -x "$dir/zig-out/bin/doomzig" ]; then
      rm -rf "$dir"
      mkdir -p "$dir"
      git -C "$src" archive "$sha" . | tar -x -C "$dir"
      echo "building $1 ($sha) in $dir" >&2
      patch_and_build "$dir" || return 1
    fi
  fi
  echo "$dir/zig-out/bin/doomzig"
}

bin_a=$(resolve "$a")
bin_b=$(resolve "$b")
logs=$cache/logs
mkdir -p "$logs"

# Doom runs from linuxdoom-1.10 so it finds the soundfont and relative
# demo paths.
cd "$src"
failed=0
for spec in $demos; do
  wad=${spec%%:*}
  demo=${spec#*:}
  args=""
  case $demo in
    */*) args="-file $demo"; demo=$(basename "$demo" .lmp) ;;
  esac
  name=$wad.$demo
  for v in a b; do
    bin=$bin_a
    [ $v = b ] && bin=$bin_b
    # The alarm stops a run that hangs instead of reaching the demo's end.
    DOOMWADDIR=wads/$wad perl -e 'alarm 600; exec @ARGV' "$bin" -timedemo "$demo" -nodraw $args \
      > "$logs/$name.$v.out" 2>&1 || true
    grep -a '^TIC ' "$logs/$name.$v.out" > "$logs/$name.$v.tics" || true
  done
  n=$(wc -l < "$logs/$name.b.tics" | tr -d ' ')
  if [ ! -s "$logs/$name.a.tics" ] || [ ! -s "$logs/$name.b.tics" ]; then
    echo "NO OUTPUT $spec, see $logs/$name.{a,b}.out"
    failed=1
  elif cmp -s "$logs/$name.a.tics" "$logs/$name.b.tics"; then
    echo "SAME      $spec ($n tics)"
  else
    first=$(cmp "$logs/$name.a.tics" "$logs/$name.b.tics" | sed -E 's/.* line ([0-9]+).*/\1/')
    echo "DIFF      $spec, first at log line $first of $n:"
    echo "  A: $(sed -n "${first}p" "$logs/$name.a.tics")"
    echo "  B: $(sed -n "${first}p" "$logs/$name.b.tics")"
    failed=1
  fi
done
exit $failed
