const c = @import("c");
const std = @import("std");

const doomdef = @import("doomdef.zig");
const i_system = @import("i_system.zig");
const I_Error = i_system.I_Error;
const m_angle = @import("m_angle.zig");
const angle_t = m_angle.angle_t;
const ANG90 = m_angle.ANG90;
const ANGLETOFINESHIFT = m_angle.ANGLETOFINESHIFT;
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FixedAbs = m_fixed.FixedAbs;
const FixedDiv = m_fixed.FixedDiv;
const FixedMul = m_fixed.FixedMul;
const r_data = @import("r_data.zig");
const r_draw = @import("r_draw.zig");
const r_sky = @import("r_sky.zig");
const r_things = @import("r_things.zig");
const ANGLETOSKYSHIFT = r_sky.ANGLETOSKYSHIFT;
const w_wad = @import("w_wad.zig");
const z_zone = @import("z_zone.zig");

const VisPlane = extern struct {
    height: fixed_t,
    picnum: c_int,
    lightlevel: c_int,
    minx: c_int,
    maxx: c_int,
    top: [doomdef.SCREENWIDTH + 2]u8, // TODO: Remove padding when all uses are zig
    bottom: [doomdef.SCREENWIDTH + 2]u8,
};

comptime {
    std.debug.assert(@sizeOf(VisPlane) == @sizeOf(c.visplane_t));
    std.debug.assert(@offsetOf(VisPlane, "top") == @offsetOf(c.visplane_t, "pad1"));
    std.debug.assert(@offsetOf(VisPlane, "bottom") == @offsetOf(c.visplane_t, "pad3"));
}

const MAXVISPLANES = 128;
var visplanes: [MAXVISPLANES]VisPlane = undefined;
var visplane_count: usize = 0;
pub export var floorplane: ?*VisPlane = null;
pub export var ceilingplane: ?*VisPlane = null;

const MAXOPENINGS = doomdef.SCREENWIDTH * 64;
var openings: [MAXOPENINGS]c_short = @splat(0);
var openings_used: usize = 0;

// Clip values are the solid pixel bounding the range.
//  floorclip starts out SCREENHEIGHT
//  ceilingclip starts out -1
pub var floorclip: [doomdef.SCREENWIDTH]c_short = @splat(0);
pub var ceilingclip: [doomdef.SCREENWIDTH]c_short = @splat(0);

// spanstart holds the start of a plane span initialized to 0 at start
var spanstart: [doomdef.SCREENHEIGHT]c_int = @splat(0);

// texture mapping
var planezlight: *const [c.MAXLIGHTZ][*c]u8 = undefined;
var planeheight: fixed_t = 0;

pub export var yslope: [doomdef.SCREENHEIGHT]fixed_t = @splat(0);
pub export var distscale: [doomdef.SCREENWIDTH]fixed_t = @splat(0);
var basexscale: fixed_t = 0;
var baseyscale: fixed_t = 0;

var cachedheight: [doomdef.SCREENHEIGHT]fixed_t = @splat(0);
var cacheddistance: [doomdef.SCREENHEIGHT]fixed_t = @splat(0);
var cachedxstep: [doomdef.SCREENHEIGHT]fixed_t = @splat(0);
var cachedystep: [doomdef.SCREENHEIGHT]fixed_t = @splat(0);

/// Reserves n entries of the openings pool for this frame.
pub fn allocOpenings(n: usize) []c_short {
    defer openings_used += n;
    return openings[openings_used..][0..n];
}

fn R_MapPlane(y: c_int, x1: c_int, x2: c_int) void {
    const uy: usize = @intCast(y);
    const ux1: usize = @intCast(x1);

    if (planeheight != cachedheight[uy]) {
        cachedheight[uy] = planeheight;
        cacheddistance[uy] = FixedMul(planeheight, yslope[uy]);
        cachedxstep[uy] = FixedMul(cacheddistance[uy], basexscale);
        cachedystep[uy] = FixedMul(cacheddistance[uy], baseyscale);
    }

    const distance = cacheddistance[uy];
    r_draw.ds_xstep = cachedxstep[uy];
    r_draw.ds_ystep = cachedystep[uy];

    const length = FixedMul(distance, distscale[ux1]);
    const angle = (c.viewangle +% c.xtoviewangle[ux1]) >> ANGLETOFINESHIFT;
    r_draw.ds_xfrac = c.viewx +% FixedMul(m_angle.finecosine[angle], length);
    r_draw.ds_yfrac = -%c.viewy -% FixedMul(m_angle.finesine[angle], length);

    if (c.fixedcolormap) |map| {
        r_draw.ds_colormap = map;
    } else {
        const index: usize = @min(@as(usize, @intCast(distance >> c.LIGHTZSHIFT)), c.MAXLIGHTZ - 1);
        r_draw.ds_colormap = planezlight[index];
    }

    r_draw.ds_y = y;
    r_draw.ds_x1 = x1;
    r_draw.ds_x2 = x2;

    c.spanfunc.?();
}

pub export fn R_ClearPlanes() void {
    // opening / clipping determination
    const width: usize = @intCast(r_draw.viewwidth);
    @memset(floorclip[0..width], @intCast(r_draw.viewheight));
    @memset(ceilingclip[0..width], -1);

    visplane_count = 0;
    openings_used = 0;

    cachedheight = @splat(0);

    const angle = (c.viewangle -% ANG90) >> ANGLETOFINESHIFT;

    basexscale = FixedDiv(m_angle.finecosine[angle], c.centerxfrac);
    baseyscale = -%FixedDiv(m_angle.finesine[angle], c.centerxfrac);
}

pub export fn R_FindPlane(height: fixed_t, picnum: c_int, lightlevel: c_int) *VisPlane {
    const h = if (picnum == r_sky.skyflatnum) 0 else height;
    const ll = if (picnum == r_sky.skyflatnum) 0 else lightlevel;

    for (visplanes[0..visplane_count]) |*pl| {
        if (h == pl.height and picnum == pl.picnum and ll == pl.lightlevel) {
            return pl;
        }
    }

    if (visplane_count == visplanes.len) {
        I_Error("R_FindPlane: no more visplanes");
    }

    const pl = &visplanes[visplane_count];
    visplane_count += 1;

    pl.height = h;
    pl.picnum = picnum;
    pl.lightlevel = ll;
    pl.minx = doomdef.SCREENWIDTH;
    pl.maxx = -1;
    pl.top = @splat(0xff);

    return pl;
}

pub fn R_CheckPlane(pl: *VisPlane, start: c_int, stop: c_int) *VisPlane {
    const intrl, const unionl = if (start < pl.minx) .{ pl.minx, start } else .{ start, pl.minx };
    const intrh, const unionh = if (stop > pl.maxx) .{ pl.maxx, stop } else .{ stop, pl.maxx };

    // The plane can take the new column range only if none of the columns the
    // two ranges share already have rows.
    const shared_free = intrl > intrh or
        std.mem.allEqual(u8, pl.top[@intCast(intrl + 1)..@intCast(intrh + 2)], 0xff);

    if (shared_free) {
        pl.minx = unionl;
        pl.maxx = unionh;
        return pl; // use the same one
    }

    if (visplane_count == visplanes.len) {
        I_Error("R_CheckPlane: no more visplanes");
    }

    // make a new visplane
    const new_pl = &visplanes[visplane_count];
    visplane_count += 1;

    new_pl.height = pl.height;
    new_pl.picnum = pl.picnum;
    new_pl.lightlevel = pl.lightlevel;
    new_pl.minx = start;
    new_pl.maxx = stop;
    new_pl.top = @splat(0xff);

    return new_pl;
}

/// Turns the change from column x - 1's rows (prev_top..prev_bottom) to
/// column x's rows (top..bottom) into spans: rows only the previous column
/// had end at x - 1 and are drawn, and rows only this column has start at x.
fn R_MakeSpans(x: c_int, prev_top: c_int, prev_bottom: c_int, top: c_int, bottom: c_int) void {
    var t1 = prev_top;
    var b1 = prev_bottom;
    var t2 = top;
    var b2 = bottom;

    // Draw spans that end here: rows above this column's top and rows below
    // its bottom.
    while (t1 < t2 and t1 <= b1) : (t1 += 1) R_MapPlane(t1, spanstart[@intCast(t1)], x - 1);
    while (b1 > b2 and b1 >= t1) : (b1 -= 1) R_MapPlane(b1, spanstart[@intCast(b1)], x - 1);

    // Start spans that begin here: rows above the previous column's top and
    // rows below its bottom.
    while (t2 < t1 and t2 <= b2) : (t2 += 1) spanstart[@intCast(t2)] = x;
    while (b2 > b1 and b2 >= t2) : (b2 -= 1) spanstart[@intCast(b2)] = x;
}

pub export fn R_DrawPlanes() void {
    for (visplanes[0..visplane_count]) |*pl| {
        if (pl.minx > pl.maxx) continue;

        // sky flat
        if (pl.picnum == r_sky.skyflatnum) {
            // Sky is always drawn full bright, using colormaps[0].
            // Due to this, sky is not affected by INVUL inverse mapping.
            r_draw.dc_iscale = r_things.pspriteiscale >> @intCast(c.detailshift);
            r_draw.dc_colormap = r_data.colormaps;
            r_draw.dc_texturemid = r_sky.skytexturemid;

            for (@intCast(pl.minx)..@intCast(pl.maxx + 1)) |x| {
                r_draw.dc_yl = pl.top[x + 1];
                r_draw.dc_yh = pl.bottom[x + 1];

                if (r_draw.dc_yl <= r_draw.dc_yh) {
                    const angle = (c.viewangle +% c.xtoviewangle[x]) >> ANGLETOSKYSHIFT;
                    r_draw.dc_x = @intCast(x);
                    r_draw.dc_source = r_data.R_GetColumn(@intCast(r_sky.skytexture), @intCast(angle));
                    c.colfunc.?();
                }
            }

            continue;
        }

        // regular flat
        const lump = r_data.firstflat + r_data.flat_translations[@intCast(pl.picnum)];
        r_draw.ds_source = w_wad.W_CacheLumpNum([*]u8, lump, .Static);

        planeheight = FixedAbs(pl.height -% c.viewz);
        const light: usize = @intCast(std.math.clamp((pl.lightlevel >> c.LIGHTSEGSHIFT) + c.extralight, 0, c.LIGHTLEVELS - 1));

        planezlight = &c.zlight[light];

        pl.top[@intCast(pl.maxx + 2)] = 0xff;
        pl.top[@intCast(pl.minx)] = 0xff;

        for (@intCast(pl.minx)..@intCast(pl.maxx + 2)) |x| {
            R_MakeSpans(@intCast(x), pl.top[x], pl.bottom[x], pl.top[x + 1], pl.bottom[x + 1]);
        }

        z_zone.Z_ChangeTag(r_draw.ds_source, .Cache);
    }
}
