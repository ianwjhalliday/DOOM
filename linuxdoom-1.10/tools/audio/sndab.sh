#!/usr/bin/env bash
# A/B comparison of a -sndtest scenario between two builds.
#
#   sndab.sh [-a A] [-b B] [-o DIR] <scenario> [doom args...]
#
# A and B are each a doom binary or a git revision. A revision is exported
# and built once into a cache under ${TMPDIR:-/tmp}/sndab. A defaults to
# HEAD and B to the working tree's build. Without -o the scenario plays
# through A, then B. With -o it is written to DIR/A-<scenario>.wav and
# DIR/B-<scenario>.wav instead, and the script reports whether they match
# byte for byte.
#
# Doom runs from linuxdoom-1.10 so it finds the soundfont. DOOMWADDIR picks
# the IWAD directory (default wads/doom2).
#
#   sndab.sh pinkies
#   sndab.sh -a HEAD~1 crowd -sfxvol 15 -musicvol 15
#   sndab.sh -o /tmp/ab music -song D_RUNNIN
set -e

src=$(cd "$(dirname "$0")/../.." && pwd)
a=HEAD
b=
out=
while getopts "a:b:o:" opt; do
  case $opt in
    a) a=$OPTARG ;;
    b) b=$OPTARG ;;
    o) out=$OPTARG ;;
    *) sed -n '2,19p' "$0"; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
scenario=${1:?usage: sndab.sh [-a A] [-b B] [-o DIR] <scenario> [doom args...]}
shift

# Prints the path of the binary in build directory $1 after building it.
build_dir() {
  if [ -f "$1/build.zig" ]; then
    (cd "$1" && zig build >&2) && echo "$1/zig-out/bin/doomzig"
  else
    mkdir -p "$1/linux"
    (cd "$1" && make >&2) && echo "$1/linux/linuxxdoom"
  fi
}

# Prints a binary for $1: a binary path as is, otherwise a git revision
# built into the cache.
resolve() {
  if [ -f "$1" ] && [ -x "$1" ]; then
    echo "$1"
    return
  fi
  local sha dir
  sha=$(git -C "$src" rev-parse --verify "$1^{commit}")
  dir=${TMPDIR:-/tmp}/sndab/$sha
  if [ ! -d "$dir" ]; then
    mkdir -p "$dir.tmp"
    git -C "$src" archive "$sha" . | tar -x -C "$dir.tmp"
    mv "$dir.tmp" "$dir"
  fi
  echo "building $1 ($sha) in $dir" >&2
  build_dir "$dir"
}

bin_a=$(resolve "$a")
if [ -n "$b" ]; then bin_b=$(resolve "$b"); else bin_b=$(build_dir "$src"); fi

cd "$src"
export DOOMWADDIR=${DOOMWADDIR:-wads/doom2}
for v in A B; do
  bin=$bin_a
  [ "$v" = B ] && bin=$bin_b
  echo "== $v: $bin"
  if [ -n "$out" ]; then
    mkdir -p "$out"
    "$bin" -sndtest "$scenario" "$@" -wavdump "$out/$v-$scenario.wav" 2>&1 | grep -E "^-sndtest|^$scenario:|Error" || true
  else
    "$bin" -sndtest "$scenario" "$@" 2>&1 | grep -E "^-sndtest|^$scenario:|Error" || true
    sleep 1
  fi
done

if [ -n "$out" ]; then
  if [ ! -f "$out/A-$scenario.wav" ] || [ ! -f "$out/B-$scenario.wav" ]; then
    echo "a render is missing, see the errors above"
    exit 1
  elif cmp -s "$out/A-$scenario.wav" "$out/B-$scenario.wav"; then
    echo "A and B are identical"
  else
    echo "A and B differ"
  fi
fi
