const std = @import("std");

const doomdata = @import("doomdata.zig");
const NF_SUBSECTOR = doomdata.NF_SUBSECTOR;
const doomdef = @import("doomdef.zig");
const d_net = @import("d_net.zig");
const d_player = @import("d_player.zig");
const Player = d_player.Player;
const m_angle = @import("m_angle.zig");
const angle_t = m_angle.angle_t;
const ANG90 = m_angle.ANG90;
const ANG180 = m_angle.ANG180;
const ANG270 = m_angle.ANG270;
const ANGLETOFINESHIFT = m_angle.ANGLETOFINESHIFT;
const FINEANGLES = m_angle.FINEANGLES;
const SlopeDiv = m_angle.SlopeDiv;
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FixedAbs = m_fixed.FixedAbs;
const FixedDiv = m_fixed.FixedDiv;
const FixedMul = m_fixed.FixedMul;
const FRACBITS = m_fixed.FRACBITS;
const FRACUNIT = m_fixed.FRACUNIT;
const m_menu = @import("m_menu.zig");
const mapdefs = @import("mapdefs.zig");
const p_setup = @import("p_setup.zig");
const r_bsp = @import("r_bsp.zig");
const r_data = @import("r_data.zig");
const r_draw = @import("r_draw.zig");
const r_plane = @import("r_plane.zig");
const r_segs = @import("r_segs.zig");
const r_sky = @import("r_sky.zig");
const r_things = @import("r_things.zig");

const FIELDOFVIEW = 2048;

/// The view's angle from the player's facing, for DOS Doom's three-screen
/// mode, where side machines showed the views to the left and right (and no
/// weapon). Nothing sets it in this port, so it stays 0.
pub var viewangleoffset: c_int = 0;

// increment every time a check is made
pub var validcount: c_int = 1;

pub var centerx: c_int = 0;
pub var centery: c_int = 0;

pub var centerxfrac: fixed_t = 0;
pub var centeryfrac: fixed_t = 0;
pub var projection: fixed_t = 0;

pub var viewx: fixed_t = 0;
pub var viewy: fixed_t = 0;
pub var viewz: fixed_t = 0;

pub var viewangle: angle_t = 0;

pub var viewcos: fixed_t = 0;
pub var viewsin: fixed_t = 0;

pub var viewplayer: *Player = undefined;

/// 0 = high, 1 = low
pub var detailshift: u1 = 0;

pub var clipangle: angle_t = 0;

// The viewangletox[viewangle + FINEANGLES/4] lookup maps the visible view
// angles to screen X coordinates, flattening the arc to a flat projection
// plane. There will be many angles mapped to the same X.
pub var viewangletox: [FINEANGLES / 2]c_int = undefined;

/// Maps a screen pixel to the lowest viewangle that maps back to x ranges
/// from clipangle to -clipangle.
pub var xtoviewangle: [doomdef.SCREENWIDTH + 1]angle_t = undefined;

/// One light level's palette remap: a 256-byte row of colormaps.
pub const Colormap = [256]u8;

/// Number of diminishing brightness levels. There are 32 LUTs in the
/// COLORMAP lump, 0 is brightest and 31 is dimmest.
pub const NUMCOLORMAPS = 32;

/// How many units of scale (scalelight's index) brighten by one colormap.
const DISTMAP = 2;

pub const LIGHTLEVELS = 16;
pub const LIGHTSEGSHIFT = 4;
pub const LIGHTSCALESHIFT = 12;
pub const MAXLIGHTSCALE = 48;
pub const MAXLIGHTZ = 128;
pub const LIGHTZSHIFT = 20;

pub var fixedcolormap: ?*const Colormap = null;
pub var walllights: *const [MAXLIGHTSCALE]*const Colormap = undefined;
pub var scalelight: [LIGHTLEVELS][MAXLIGHTSCALE]*const Colormap = undefined;
pub var scalelightfixed: [MAXLIGHTSCALE]*const Colormap = undefined;
pub var zlight: [LIGHTLEVELS][MAXLIGHTZ]*const Colormap = undefined;

// bumped light from gun blasts
pub var extralight: c_int = 0;

pub var colfunc: *const fn () void = undefined;
pub var basecolfunc: *const fn () void = undefined;
pub var fuzzcolfunc: *const fn () void = undefined;
pub var transcolfunc: *const fn () void = undefined;
pub var spanfunc: *const fn () void = undefined;

/// The colormap a light row fades to at a great distance, 0 being full
/// brightness. lightnum is the row: a sector's lightlevel >> LIGHTSEGSHIFT
/// plus extralight. Dim rows go past NUMCOLORMAPS - 1, so they reach full
/// darkness at a finite distance.
fn startMap(lightnum: usize) i32 {
    return @intCast((LIGHTLEVELS - 1 - lightnum) * 2 * NUMCOLORMAPS / LIGHTLEVELS);
}

/// The colormap for something at a given scale in a sector whose distant
/// colormap is start: one brighter per DISTMAP units of scale.
fn lightColormap(start: i32, scale: i32) *const Colormap {
    return &r_data.colormaps[@intCast(std.math.clamp(start - @divTrunc(scale, DISTMAP), 0, NUMCOLORMAPS - 1))];
}

/// Builds the view angle <-> screen column tables for the current view size.
/// viewangletox maps a view angle (relative to the view, offset by
/// FINEANGLES/4) to the first column it lands on. xtoviewangle maps a column
/// back to the leftmost angle that lands on it. focallength is the distance
/// at which the field of view (FIELDOFVIEW, 90 degrees) spans the view width.
fn R_InitTextureMapping() void {
    const focallength = FixedDiv(centerxfrac, m_angle.finetangent[FINEANGLES / 4 + FIELDOFVIEW / 2]);

    // compute the columns, marking off-screen angles
    for (&viewangletox, 0..) |*vx, i| {
        const tangent = m_angle.finetangent[i];

        // Near +-90 degrees the tangent is huge and FixedMul would overflow, and
        // anything past a tangent of 2 is off screen anyway.
        vx.* = if (tangent > FRACUNIT * 2)
            -1
        else if (tangent < -FRACUNIT * 2)
            r_draw.viewwidth + 1
        else
            std.math.clamp(
                (centerxfrac -% FixedMul(tangent, focallength) +% FRACUNIT - 1) >> FRACBITS,
                -1,
                r_draw.viewwidth + 1,
            );
    }

    // scan for each column's angle generate the inverse map xtoviewangle
    for (xtoviewangle[0..@intCast(r_draw.viewwidth + 1)], 0..) |*xv, x| {
        // The leftmost view angle that lands on column x.
        const i: angle_t = for (viewangletox, 0..) |col, i| {
            if (col <= x) break @intCast(i);
        } else unreachable; // the last angles are off the right edge, column -1
        xv.* = (i << ANGLETOFINESHIFT) -% ANG90;
    }

    // clamp the off-screen markers to the edge columns
    for (&viewangletox) |*vx| {
        vx.* = std.math.clamp(vx.*, 0, r_draw.viewwidth);
    }

    clipangle = xtoviewangle[0];
}

/// Fills zlight, the floor and ceiling light rows. A plane is lit like a wall
/// at the same distance, so each 16-unit distance step (R_MapPlane indexes by
/// distance >> LIGHTZSHIFT) uses the scale a wall there would have at full
/// screen width.
fn R_InitLightTables() void {
    for (&zlight, 0..) |*row, lightnum| {
        const start = startMap(lightnum);
        for (row, 0..) |*colormap, step| {
            const distance: fixed_t = @intCast((step + 1) << LIGHTZSHIFT);
            const scale = FixedDiv(doomdef.SCREENWIDTH / 2 * FRACUNIT, distance) >> LIGHTSCALESHIFT;
            colormap.* = lightColormap(start, scale);
        }
    }
}

pub var setsizeneeded = false;
var setblocks: c_int = 0;
var setdetail: u1 = 0;

/// Queues up view size / detail level change. It takes effect at the next
/// refresh.
pub fn R_SetViewSize(blocks: c_int, detail: c_int) void {
    setsizeneeded = true;
    setblocks = blocks;
    setdetail = @intFromBool(detail != 0); // 0 = high, anything else = 1 = low
}

/// Handles a queued view size / detail level change.
pub fn R_ExecuteSetViewSize() void {
    setsizeneeded = false;

    if (setblocks == 11) {
        // Full screen without the status bar
        r_draw.scaledviewwidth = doomdef.SCREENWIDTH;
        r_draw.viewheight = doomdef.SCREENHEIGHT;
    } else {
        r_draw.scaledviewwidth = setblocks * 32;
        r_draw.viewheight = @divTrunc(setblocks * 168, 10) & ~@as(c_int, 7);
    }

    detailshift = setdetail;
    r_draw.viewwidth = r_draw.scaledviewwidth >> detailshift;

    centerx = @divTrunc(r_draw.viewwidth, 2);
    centery = @divTrunc(r_draw.viewheight, 2);
    centerxfrac = centerx << FRACBITS;
    centeryfrac = centery << FRACBITS;
    projection = centerxfrac;

    if (detailshift == 0) {
        // High detail
        colfunc = r_draw.R_DrawColumn;
        basecolfunc = r_draw.R_DrawColumn;
        fuzzcolfunc = r_draw.R_DrawFuzzColumn;
        transcolfunc = r_draw.R_DrawTranslatedColumn;
        spanfunc = r_draw.R_DrawSpan;
    } else {
        // Low detail
        colfunc = r_draw.R_DrawColumnLow;
        basecolfunc = r_draw.R_DrawColumnLow;
        fuzzcolfunc = r_draw.R_DrawFuzzColumnLow;
        transcolfunc = r_draw.R_DrawTranslatedColumnLow;
        spanfunc = r_draw.R_DrawSpanLow;
    }

    r_draw.R_InitBuffer(r_draw.scaledviewwidth, r_draw.viewheight);

    R_InitTextureMapping();

    // The weapon sprite's scale: the view width as a fraction of the screen's.
    r_things.pspritescale = @divTrunc(FRACUNIT * r_draw.viewwidth, doomdef.SCREENWIDTH);
    r_things.pspriteiscale = @divTrunc(FRACUNIT * doomdef.SCREENWIDTH, r_draw.viewwidth);

    @memset(r_things.screenheightarray[0..@intCast(r_draw.viewwidth)], @intCast(r_draw.viewheight));

    for (r_plane.yslope[0..@intCast(r_draw.viewheight)], 0..) |*ys, i| {
        const dy = FixedAbs(((@as(c_int, @intCast(i)) - @divTrunc(r_draw.viewheight, 2)) << FRACBITS) + FRACUNIT / 2);
        ys.* = FixedDiv(@divTrunc(r_draw.scaledviewwidth, 2) * FRACUNIT, dy);
    }

    for (r_plane.distscale[0..@intCast(r_draw.viewwidth)], 0..) |*ds, i| {
        const cosadj = FixedAbs(m_angle.finecosine[xtoviewangle[i] >> ANGLETOFINESHIFT]);
        ds.* = FixedDiv(FRACUNIT, cosadj);
    }

    for (&scalelight, 0..) |*row, lightnum| {
        const start = startMap(lightnum);
        for (row, 0..) |*colormap, step| {
            const scale = @divTrunc(@as(c_int, @intCast(step)) * doomdef.SCREENWIDTH, r_draw.scaledviewwidth);
            colormap.* = lightColormap(start, scale);
        }
    }
}

pub fn R_Init() void {
    r_data.R_InitData();
    R_SetViewSize(m_menu.screenblocks, m_menu.detailLevel);
    R_InitLightTables();
    r_sky.R_InitSkyMap();
    r_draw.R_InitTranslationTables();
}

fn R_SetupFrame(player: *Player) void {
    viewplayer = player;
    viewx = player.mo.?.x;
    viewy = player.mo.?.y;
    viewangle = player.mo.?.angle +% @as(angle_t, @bitCast(viewangleoffset));
    extralight = player.extralight;
    viewz = player.viewz;

    viewsin = m_angle.finesine[viewangle >> ANGLETOFINESHIFT];
    viewcos = m_angle.finecosine[viewangle >> ANGLETOFINESHIFT];

    if (player.fixedcolormap == 0) {
        fixedcolormap = null;
    } else {
        fixedcolormap = &r_data.colormaps[@intCast(player.fixedcolormap)];
        scalelightfixed = @splat(fixedcolormap.?);
        walllights = &scalelightfixed;
    }

    validcount += 1;
}

// The BSP root, as a child number: the last node, or, for a map with a
// single subsector and so no nodes, that subsector (NF_SUBSECTOR | 0).
pub fn R_RootBSPNodeNum() u16 {
    if (p_setup.nodes.len == 0) return NF_SUBSECTOR;
    return @intCast(p_setup.nodes.len - 1);
}

pub fn R_RenderPlayerView(player: *Player) void {
    R_SetupFrame(player);

    // Clear buffers.
    r_bsp.R_ClearClipSegs();
    r_segs.R_ClearDrawSegs();
    r_plane.R_ClearPlanes();
    r_things.R_ClearSprites();

    // Check for new console commands in between work.
    d_net.NetUpdate();

    // The head node is the last node output.
    r_bsp.R_RenderBSPNode(R_RootBSPNodeNum());
    d_net.NetUpdate();

    r_plane.R_DrawPlanes();
    d_net.NetUpdate();

    r_things.R_DrawMasked();
    d_net.NetUpdate();
}

/// The subsector containing the point, found by walking the BSP from the
/// root, taking the side of each node's partition line the point is on.
pub fn R_PointInSubsector(x: fixed_t, y: fixed_t) *mapdefs.Subsector {
    var nodenum = R_RootBSPNodeNum();

    while (nodenum & NF_SUBSECTOR == 0) {
        const node = &p_setup.nodes[nodenum];
        nodenum = node.children[R_PointOnSide(x, y, node)];
    }

    return &p_setup.subsectors[nodenum & ~NF_SUBSECTOR];
}

/// Which side of the line through (lx, ly) along (ldx, ldy) the point is on:
/// 0 in front (to the right, looking along the line) or 1 behind.
fn pointOnSide(x: fixed_t, y: fixed_t, lx: fixed_t, ly: fixed_t, ldx: fixed_t, ldy: fixed_t) u1 {
    // A vertical or horizontal line only needs one coordinate compared.
    if (ldx == 0) return @intFromBool(if (x <= lx) ldy > 0 else ldy < 0);
    if (ldy == 0) return @intFromBool(if (y <= ly) ldx < 0 else ldx > 0);

    const dx = x -% lx;
    const dy = y -% ly;

    // If ldy*dx and ldx*dy differ in sign (by XOR of sign bits), ldy*dx's sign decides.
    if (ldy ^ ldx ^ dx ^ dy < 0) return @intFromBool(ldy ^ dx < 0);

    // Dropping the line deltas' fractions keeps the products in range.
    const left = FixedMul(ldy >> FRACBITS, dx);
    const right = FixedMul(dy, ldx >> FRACBITS);
    return @intFromBool(left <= right);
}

/// Which side of a BSP node's partition line the point is on: 0 front, 1 back.
pub fn R_PointOnSide(x: fixed_t, y: fixed_t, node: *const mapdefs.Node) u1 {
    return pointOnSide(x, y, node.x, node.y, node.dx, node.dy);
}

/// Which side of a seg the point is on: 0 front, 1 back.
pub fn R_PointOnSegSide(x: fixed_t, y: fixed_t, line: *const mapdefs.Seg) u1 {
    return pointOnSide(x, y, line.v1.x, line.v1.y, line.v2.x -% line.v1.x, line.v2.y -% line.v1.y);
}

/// The angle of (x, y) from the origin. The coordinates are flipped into the
/// first quadrant and the smaller over the larger looked up as a slope in
/// tantoangle, giving the angle within its octant, which is then placed in
/// the right one.
fn pointToAngle(x: fixed_t, y: fixed_t) angle_t {
    if (x == 0 and y == 0) return 0;

    const ax = FixedAbs(x);
    const ay = FixedAbs(y);

    // Angles from the nearer axis: the x axis when ax > ay, else the y axis.
    const from_x = m_angle.tantoangle[SlopeDiv(ay, ax)];
    const from_y = m_angle.tantoangle[SlopeDiv(ax, ay)];

    return if (x >= 0)
        if (y >= 0)
            if (ax > ay) from_x else ANG90 - 1 -% from_y
        else if (ax > ay) -%from_x else ANG270 +% from_y
    else if (y >= 0)
        if (ax > ay) ANG180 - 1 -% from_x else ANG90 +% from_y
    else if (ax > ay) ANG180 +% from_x else ANG270 - 1 -% from_y;
}

/// The angle from the viewer to the point.
pub fn R_PointToAngle(x: fixed_t, y: fixed_t) angle_t {
    return pointToAngle(x -% viewx, y -% viewy);
}

/// The angle from (x1, y1) to (x2, y2).
pub fn R_PointToAngle2(x1: fixed_t, y1: fixed_t, x2: fixed_t, y2: fixed_t) angle_t {
    return pointToAngle(x2 -% x1, y2 -% y1);
}

/// The distance from the viewer to the point: the right triangle's longer leg
/// divided by the cosine of its smaller angle.
pub fn R_PointToDist(x: fixed_t, y: fixed_t) fixed_t {
    const adx = FixedAbs(x -% viewx);
    const ady = FixedAbs(y -% viewy);
    const long_leg = @max(adx, ady);
    const short_leg = @min(adx, ady);

    // BUG: with the viewer exactly on the point, vanilla's FixedDiv(0, 0)
    // saturates and indexes far past tantoangle. The distance came out 0
    // anyway (0 divided by any cosine), so return that.
    if (long_leg == 0) return 0;

    const angle = m_angle.tantoangle[@intCast(FixedDiv(short_leg, long_leg) >> m_angle.DBITS)];
    return FixedDiv(long_leg, m_angle.finecosine[angle >> ANGLETOFINESHIFT]);
}

/// Returns the texture mapping scale for the current line (horizontal span)
/// at the given angle.
pub fn R_ScaleFromGlobalAngle(visangle: angle_t, normalangle: angle_t, distance: fixed_t) fixed_t {
    const anglea = ANG90 +% (visangle -% viewangle);
    const angleb = ANG90 +% (visangle -% normalangle);
    const sangleb: c_int = @bitCast(angleb);

    const sinea = m_angle.finesine[anglea >> ANGLETOFINESHIFT];
    const sineb = m_angle.vanillaFineSine(sangleb >> ANGLETOFINESHIFT);
    const num = FixedMul(projection, sineb) << detailshift;
    const den = FixedMul(distance, sinea);

    if (den <= num >> FRACBITS) return 64 * FRACUNIT;
    return std.math.clamp(FixedDiv(num, den), 256, 64 * FRACUNIT);
}
