const doomdef = @import("doomdef.zig");
const SCREENHEIGHT = doomdef.SCREENHEIGHT;
const SCREENWIDTH = doomdef.SCREENWIDTH;
const M_Random = @import("m_random.zig").M_Random;
const v_video = @import("v_video.zig");
const zone = @import("z_zone.zig");

const HALFSCREENWIDTH = SCREENWIDTH / 2;

// when zero, stop the wipe
var go = false;

var cols: [SCREENWIDTH]i32 = @splat(0);

const scr_display = 0;
const scr_start = 2;
const scr_end = 3;

fn screenAsWords(scr: usize) *[HALFSCREENWIDTH * SCREENHEIGHT]c_short {
    return @ptrCast(@alignCast(&v_video.screens[scr]));
}

fn wipe_shittyColMajorXform(array: []c_short) void {
    const dest = zone.alloc(c_short, array.len, .Static, null);
    defer zone.free(dest);

    for (0..SCREENHEIGHT) |y| for (0..HALFSCREENWIDTH) |x| {
        dest[x * SCREENHEIGHT + y] = array[y * HALFSCREENWIDTH + x];
    };

    @memcpy(array, dest);
}

fn wipe_initMelt() void {
    // makes this wipe faster (in theory)
    // to have stuff in column-major format
    wipe_shittyColMajorXform(screenAsWords(scr_start));
    wipe_shittyColMajorXform(screenAsWords(scr_end));

    // BUG: Vanilla allocates SCREENWIDTH amount of cols but only uses
    // HALFWIDTH. Fixing the init loop, however, would change the number
    // of M_Random() calls made during a wipe init. Left as-is for now.
    //
    // setup initial column positions
    // (y<0 => not ready to scroll yet)
    cols[0] = -@mod(M_Random(), 16);
    for (1..SCREENWIDTH) |i| {
        const r = @mod(M_Random(), 3) - 1;
        cols[i] = cols[i - 1] + r;
        if (cols[i] > 0) {
            cols[i] = 0;
        } else if (cols[i] == -16) {
            cols[i] = -15;
        }
    }
}

fn wipe_doMelt(ticks: usize) bool {
    const display = screenAsWords(scr_display);
    const start = screenAsWords(scr_start);
    const end = screenAsWords(scr_end);

    var done = true;

    for (0..ticks) |_| {
        for (0..HALFSCREENWIDTH) |i| {
            if (cols[i] < 0) {
                cols[i] += 1;
                done = false;
            } else if (cols[i] < SCREENHEIGHT) {
                var dy = if (cols[i] < 16) cols[i] + 1 else 8;

                if (cols[i] + dy >= SCREENHEIGHT) {
                    dy = @as(i32, SCREENHEIGHT) - cols[i];
                }

                const col_i: usize = @intCast(cols[i]);
                for (0..@intCast(dy)) |j| {
                    display[(col_i + j) * HALFSCREENWIDTH + i] = end[i * SCREENHEIGHT + col_i + j];
                }

                cols[i] += dy;
                const col_i_dy: usize = @intCast(cols[i]);
                for (0..SCREENHEIGHT - col_i_dy) |j| {
                    display[(col_i_dy + j) * HALFSCREENWIDTH + i] = start[i * SCREENHEIGHT + j];
                }

                done = false;
            }
        }
    }

    return done;
}

pub fn StartScreen() void {
    v_video.V_CopyScreen(scr_start, scr_display);
}

pub fn EndScreen() void {
    v_video.V_CopyScreen(scr_end, scr_display);
    v_video.V_CopyScreen(scr_display, scr_start); // restore start scr.
}

pub fn ScreenWipe(ticks: usize) bool {
    // initial stuff
    if (!go) {
        go = true;
        wipe_initMelt();
    }

    // do a piece of wipe-in
    go = !wipe_doMelt(ticks);

    return !go;
}
