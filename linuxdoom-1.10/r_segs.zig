const std = @import("std");

const doomdata = @import("doomdata.zig");
const ML_DONTPEGBOTTOM = doomdata.ML_DONTPEGBOTTOM;
const ML_DONTPEGTOP = doomdata.ML_DONTPEGTOP;
const ML_MAPPED = doomdata.ML_MAPPED;
const m_angle = @import("m_angle.zig");
const angle_t = m_angle.angle_t;
const ANG90 = m_angle.ANG90;
const ANG180 = m_angle.ANG180;
const ANGLETOFINESHIFT = m_angle.ANGLETOFINESHIFT;
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FixedMul = m_fixed.FixedMul;
const FRACBITS = m_fixed.FRACBITS;
const mapdefs = @import("mapdefs.zig");
const r_bsp = @import("r_bsp.zig");
const r_data = @import("r_data.zig");
const r_draw = @import("r_draw.zig");
const r_main = @import("r_main.zig");
const Colormap = r_main.Colormap;
const LIGHTLEVELS = r_main.LIGHTLEVELS;
const LIGHTSEGSHIFT = r_main.LIGHTSEGSHIFT;
const LIGHTSCALESHIFT = r_main.LIGHTSCALESHIFT;
const MAXLIGHTSCALE = r_main.MAXLIGHTSCALE;
const r_plane = @import("r_plane.zig");
const r_sky = @import("r_sky.zig");
const r_things = @import("r_things.zig");

/// Marks a masked texture column as already drawn.
const DRAWN_COLUMN = std.math.maxInt(c_short);

/// True if any of the segs textures might be visible.
var segtextured: bool = false;

/// False if the back side is the same plane.
var markfloor: bool = false;
var markceiling: bool = false;

var maskedtexture: bool = false;
var toptexture: ?c_int = null;
var bottomtexture: ?c_int = null;
var midtexture: ?c_int = null;

var rw_x: c_int = 0;
var rw_stopx: c_int = 0;
var rw_centerangle: angle_t = 0;
var rw_offset: fixed_t = 0;
var rw_scale: fixed_t = 0;
var rw_scalestep: fixed_t = 0;
var rw_midtexturemid: fixed_t = 0;
var rw_toptexturemid: fixed_t = 0;
var rw_bottomtexturemid: fixed_t = 0;

var worldtop: c_int = 0;
var worldbottom: c_int = 0;
var worldhigh: c_int = 0;
var worldlow: c_int = 0;

var pixhigh: fixed_t = 0;
var pixlow: fixed_t = 0;
var pixhighstep: fixed_t = 0;
var pixlowstep: fixed_t = 0;

var topfrac: fixed_t = 0;
var topstep: fixed_t = 0;

var bottomfrac: fixed_t = 0;
var bottomstep: fixed_t = 0;

var maskedtexturecol: []c_short = undefined;

/// A wall segment drawn this frame, kept so the sprites and masked textures
/// drawn after the walls can be clipped against it.
pub const DrawSeg = struct {
    seg: *mapdefs.Seg,
    /// Screen columns the seg covers, inclusive.
    x1: c_int,
    x2: c_int,

    scale1: fixed_t,
    scale2: fixed_t,
    scalestep: fixed_t,

    /// Set when the seg's lower edge can hide sprites behind it. A sprite
    /// whose bottom is at or above this height isn't clipped by it.
    bottom_silhouette: ?fixed_t,
    /// Set when the seg's upper edge can hide sprites behind it. A sprite
    /// whose top is at or below this height isn't clipped by it.
    top_silhouette: ?fixed_t,

    /// Per-column clip rows for sprites behind the seg, for columns x1..x2.
    sprtopclip: ?[]const c_short,
    sprbottomclip: ?[]const c_short,
    /// Texture columns of the masked middle texture, for columns x1..x2.
    /// DRAWN_COLUMN once drawn.
    maskedtexturecol: ?[]c_short,
};

const MAXDRAWSEGS = 256;

/// The wall segments drawn this frame, in BSP order (front to back), kept
/// for clipping the sprites and masked textures drawn after them.
pub var drawsegs: [MAXDRAWSEGS]DrawSeg = undefined;
var drawsegs_count: usize = 0;

/// The drawsegs r_bsp and r_segs have stored this frame.
pub fn drawSegs() []DrawSeg {
    return drawsegs[0..drawsegs_count];
}

pub fn R_ClearDrawSegs() void {
    drawsegs_count = 0;
}

/// The light row for a wall: the sector's light, a step darker for walls
/// running east-west and a step lighter for walls running north-south,
/// giving the map faked contrast.
fn wallLights(line: *const mapdefs.Seg, sector: *const mapdefs.Sector) *const [MAXLIGHTSCALE]*const Colormap {
    const lightnum = (sector.lightlevel >> LIGHTSEGSHIFT) + r_main.extralight;
    const adjust: c_int = if (line.v1.y == line.v2.y) -1 else if (line.v1.x == line.v2.x) 1 else 0;
    return &r_main.scalelight[@intCast(std.math.clamp(lightnum + adjust, 0, LIGHTLEVELS - 1))];
}

pub fn R_RenderMaskedSegRange(ds: *DrawSeg, x1: c_int, x2: c_int) void {
    const seg = ds.seg;
    const front = seg.frontsector;
    const back = seg.backsector.?;
    const sidedef = seg.sidedef;
    const texnum: usize = @intCast(r_data.texture_translations[@intCast(sidedef.midtexture)]);

    const lights = wallLights(seg, front);
    const texturecols = ds.maskedtexturecol.?;

    r_things.spryscale = ds.scale1 +% (x1 -% ds.x1) *% ds.scalestep;

    // find positioning
    const texturemid = if (seg.linedef.flags & ML_DONTPEGBOTTOM != 0)
        // bottom of the texture at the higher floor
        @max(front.floorheight, back.floorheight) +% r_data.texture_heights[texnum] -% r_main.viewz
    else
        // top of the texture at the lower ceiling
        @min(front.ceilingheight, back.ceilingheight) -% r_main.viewz;
    r_draw.dc_texturemid = texturemid +% sidedef.rowoffset;

    if (r_main.fixedcolormap) |cm| {
        r_draw.dc_colormap = cm;
    }

    // draw the columns
    for (@intCast(x1)..@intCast(x2 + 1)) |x| {
        r_draw.dc_x = @intCast(x); // TODO: Is this still needed?
        const i = x - @as(usize, @intCast(ds.x1));

        // calculate lighting
        if (texturecols[i] != DRAWN_COLUMN) {
            if (r_main.fixedcolormap == null) {
                const index: usize = @intCast(@min(r_things.spryscale >> LIGHTSCALESHIFT, MAXLIGHTSCALE - 1));
                r_draw.dc_colormap = lights[index];
            }

            r_things.sprtopscreen = r_main.centeryfrac -% FixedMul(r_draw.dc_texturemid, r_things.spryscale);
            r_draw.dc_iscale = @bitCast(0xffffffff / @as(u32, @bitCast(r_things.spryscale)));

            // draw the texture
            const col = r_data.R_GetColumn(texnum, texturecols[i]) - 3;
            r_things.R_DrawMaskedColumn(col, ds.sprtopclip.?[i], ds.sprbottomclip.?[i]);
            texturecols[i] = DRAWN_COLUMN;
        }
        r_things.spryscale +%= ds.scalestep;
    }
}

const HEIGHTBITS = 12;
const HEIGHTSHIFT = FRACBITS - HEIGHTBITS;
const HEIGHTUNIT = 1 << HEIGHTBITS;

/// Draws rows yl..yh of the current column from a wall texture.
fn drawTier(yl: c_int, yh: c_int, texturemid: fixed_t, texture: c_int, texturecolumn: c_int) void {
    r_draw.dc_yl = yl;
    r_draw.dc_yh = yh;
    r_draw.dc_texturemid = texturemid;
    r_draw.dc_source = r_data.R_GetColumn(@intCast(texture), texturecolumn);
    r_main.colfunc();
}

/// Draws zero, one, or two textures (and possibly a masked texture) for
/// walls. Can draw or mark the starting pixel of floor and ceiling textures.
fn R_RenderSegLoop(distance: fixed_t) void {
    const first_x: usize = @intCast(rw_x);
    for (@intCast(rw_x)..@intCast(rw_stopx)) |x| {
        // mark floor / ceiling areas
        const yl = @max((topfrac +% HEIGHTUNIT - 1) >> HEIGHTBITS, r_plane.ceilingclip[x] + 1);

        if (markceiling) {
            const top = r_plane.ceilingclip[x] + 1;
            const bottom = @min(yl - 1, r_plane.floorclip[x] - 1);
            if (top <= bottom) {
                r_plane.ceilingplane.?.top[x] = @intCast(top);
                r_plane.ceilingplane.?.bottom[x] = @intCast(bottom);
            }
        }

        const yh = @min(bottomfrac >> HEIGHTBITS, r_plane.floorclip[x] - 1);

        if (markfloor) {
            const top = @max(yh + 1, r_plane.ceilingclip[x] + 1);
            const bottom = r_plane.floorclip[x] - 1;
            if (top <= bottom) {
                r_plane.floorplane.?.top[x] = @intCast(top);
                r_plane.floorplane.?.bottom[x] = @intCast(bottom);
            }
        }

        var texturecolumn: c_int = 0;

        // texturecolumn and lighting are independent of wall tiers
        if (segtextured) {
            // calculate texture offset
            const angle = (rw_centerangle +% r_main.xtoviewangle[x]) >> ANGLETOFINESHIFT;
            texturecolumn = (rw_offset -% FixedMul(m_angle.vanillaFineTangent(angle), distance)) >> FRACBITS;

            // calculate lighting
            r_draw.dc_colormap = r_main.walllights[@intCast(@min(rw_scale >> LIGHTSCALESHIFT, MAXLIGHTSCALE - 1))];

            r_draw.dc_x = @intCast(x);
            r_draw.dc_iscale = @bitCast(0xffffffff / @as(u32, @bitCast(rw_scale)));
        }

        // draw the wall tiers
        if (midtexture) |tex| {
            // single sided line
            drawTier(yl, yh, rw_midtexturemid, tex, texturecolumn);
            r_plane.ceilingclip[x] = @intCast(r_draw.viewheight);
            r_plane.floorclip[x] = -1;
        } else {
            // two sided line
            if (toptexture) |tex| {
                // top wall
                const mid = @min(pixhigh >> HEIGHTBITS, r_plane.floorclip[x] - 1);
                pixhigh +%= pixhighstep;

                if (mid >= yl) {
                    drawTier(yl, mid, rw_toptexturemid, tex, texturecolumn);
                    r_plane.ceilingclip[x] = @intCast(mid);
                } else {
                    r_plane.ceilingclip[x] = @intCast(yl - 1);
                }
            } else if (markceiling) {
                // no top wall
                r_plane.ceilingclip[x] = @intCast(yl - 1);
            }

            if (bottomtexture) |tex| {
                // bottom wall
                const mid = @max((pixlow +% HEIGHTUNIT - 1) >> HEIGHTBITS, r_plane.ceilingclip[x] + 1);
                pixlow +%= pixlowstep;

                if (mid <= yh) {
                    drawTier(mid, yh, rw_bottomtexturemid, tex, texturecolumn);
                    r_plane.floorclip[x] = @intCast(mid);
                } else {
                    r_plane.floorclip[x] = @intCast(yh + 1);
                }
            } else if (markfloor) {
                // no bottom wall
                r_plane.floorclip[x] = @intCast(yh + 1);
            }

            if (maskedtexture) {
                // save texturecol for backdrawing of masked mid texture
                maskedtexturecol[x - first_x] = @truncate(texturecolumn);
            }
        }

        rw_scale +%= rw_scalestep;
        topfrac +%= topstep;
        bottomfrac +%= bottomstep;
    }
}

/// The seg being clipped and stored, with what R_StoreWallRange needs about it.
pub const Wall = struct {
    seg: *mapdefs.Seg,
    /// The subsector's sector, which vanilla uses rather than seg.frontsector.
    front: *mapdefs.Sector,
    /// The unclipped angle from the viewer to the seg's first vertex.
    angle1: angle_t,
};

/// A side's texture after animation, or null for none. Texture 0 doubles
/// as the "no texture" marker, so it's never drawn (vanilla).
fn wallTexture(texture: c_short) ?c_int {
    const t = r_data.texture_translations[@intCast(texture)];
    return if (t == 0) null else t;
}

pub fn R_StoreWallRange(wall: Wall, start: c_int, stop: c_int) void {
    // don't overflow and crash
    if (drawsegs_count == MAXDRAWSEGS) return;

    const seg = wall.seg;
    const sidedef = seg.sidedef;
    const linedef = seg.linedef;

    // mark the segment as visible for auto map
    linedef.flags |= ML_MAPPED;

    // calculate distance for scale calculation
    const normalangle = seg.angle +% ANG90;
    // The angle between the wall's normal and the direction from the viewer to
    // the seg's first vertex, folded into 0..90 degrees.
    const v1_angle = @min(@abs(@as(i32, @bitCast(normalangle -% wall.angle1))), ANG90);
    const hyp = r_main.R_PointToDist(seg.v1.x, seg.v1.y);
    // The viewer's perpendicular distance to the wall's line.
    const distance = FixedMul(hyp, m_angle.finesine[(ANG90 - v1_angle) >> ANGLETOFINESHIFT]);

    const drawseg = &drawsegs[drawsegs_count];
    drawsegs_count += 1;

    rw_x = start;
    drawseg.x1 = start;
    drawseg.x2 = stop;
    drawseg.seg = seg;
    rw_stopx = stop + 1;

    // calculate scale at both ends and step
    rw_scale = r_main.R_ScaleFromGlobalAngle(r_main.viewangle +% r_main.xtoviewangle[@intCast(start)], normalangle, distance);
    drawseg.scale1 = rw_scale;

    if (stop > start) {
        drawseg.scale2 = r_main.R_ScaleFromGlobalAngle(r_main.viewangle +% r_main.xtoviewangle[@intCast(stop)], normalangle, distance);
        rw_scalestep = @divTrunc(drawseg.scale2 -% rw_scale, stop - start);
        drawseg.scalestep = rw_scalestep;
    } else {
        // BUG: a one-column seg can't compute a scale step (id's disabled fix
        // for the stretched line bug)
        drawseg.scale2 = drawseg.scale1;
        drawseg.scalestep = 0;
    }

    const front = wall.front;
    const back_sector = seg.backsector;

    // calculate texture boundaries and decide if floor / ceiling marks are
    // needed
    worldtop = front.ceilingheight -% r_main.viewz;
    worldbottom = front.floorheight -% r_main.viewz;

    midtexture = null;
    toptexture = null;
    bottomtexture = null;
    maskedtexture = false;
    drawseg.maskedtexturecol = null;

    const SIL_ALWAYS_BOTTOM = std.math.maxInt(fixed_t);
    const SIL_ALWAYS_TOP = std.math.minInt(fixed_t);

    const columns: usize = @intCast(stop - start + 1);
    const first: usize = @intCast(start);

    if (back_sector) |back| {
        // two sided line
        drawseg.sprtopclip = null;
        drawseg.sprbottomclip = null;

        drawseg.bottom_silhouette =
            if (front.floorheight > back.floorheight)
                front.floorheight
            else if (back.floorheight > r_main.viewz)
                SIL_ALWAYS_BOTTOM
            else
                null;

        drawseg.top_silhouette =
            if (front.ceilingheight < back.ceilingheight)
                front.ceilingheight
            else if (back.ceilingheight < r_main.viewz)
                SIL_ALWAYS_TOP
            else
                null;

        if (back.ceilingheight <= front.floorheight) {
            drawseg.sprbottomclip = r_things.negonearray[first..][0..columns];
            drawseg.bottom_silhouette = SIL_ALWAYS_BOTTOM;
        }

        if (back.floorheight >= front.ceilingheight) {
            drawseg.sprtopclip = r_things.screenheightarray[first..][0..columns];
            drawseg.top_silhouette = SIL_ALWAYS_TOP;
        }

        worldhigh = back.ceilingheight -% r_main.viewz;
        worldlow = back.floorheight -% r_main.viewz;

        // hack to allow height changes in outdoor areas
        if (front.ceilingpic == r_sky.skyflatnum and back.ceilingpic == r_sky.skyflatnum) {
            worldtop = worldhigh;
        }

        // false if same plane on both sides, otherwise true
        const closed_door = back.ceilingheight <= front.floorheight or back.floorheight >= front.ceilingheight;
        markfloor = closed_door or worldlow != worldbottom or back.floorpic != front.floorpic or back.lightlevel != front.lightlevel;
        markceiling = closed_door or worldhigh != worldtop or back.ceilingpic != front.ceilingpic or back.lightlevel != front.lightlevel;

        if (worldhigh < worldtop) {
            // top texture
            toptexture = wallTexture(sidedef.toptexture);

            if (linedef.flags & ML_DONTPEGTOP != 0) {
                // top of texture at top
                rw_toptexturemid = worldtop;
            } else {
                const vtop = back.ceilingheight +% r_data.texture_heights[@intCast(sidedef.toptexture)];
                // bottom of texture
                rw_toptexturemid = vtop -% r_main.viewz;
            }
        }

        if (worldlow > worldbottom) {
            // bottom texture
            bottomtexture = wallTexture(sidedef.bottomtexture);

            if (linedef.flags & ML_DONTPEGBOTTOM != 0) {
                // bottom of texture at bottom
                // top of texture at top
                rw_bottomtexturemid = worldtop;
            } else {
                // top of texture at top
                rw_bottomtexturemid = worldlow;
            }
        }
        rw_toptexturemid +%= sidedef.rowoffset;
        rw_bottomtexturemid +%= sidedef.rowoffset;

        // allocate space for masked texture tables
        if (sidedef.midtexture != 0) {
            // masked midtexture
            maskedtexture = true;
            maskedtexturecol = r_plane.allocOpenings(columns);
            drawseg.maskedtexturecol = maskedtexturecol;
        }
    } else {
        // single sided line
        midtexture = wallTexture(sidedef.midtexture);
        // a single sided line is terminal, so it must mark ends
        markfloor = true;
        markceiling = true;

        if (linedef.flags & ML_DONTPEGBOTTOM != 0) {
            const vtop = front.floorheight +% r_data.texture_heights[@intCast(sidedef.midtexture)];
            // bottom of texture at bottom
            rw_midtexturemid = vtop -% r_main.viewz;
        } else {
            // top of texture at top
            rw_midtexturemid = worldtop;
        }
        rw_midtexturemid +%= sidedef.rowoffset;

        drawseg.sprtopclip = r_things.screenheightarray[first..][0..columns];
        drawseg.sprbottomclip = r_things.negonearray[first..][0..columns];
        drawseg.bottom_silhouette = SIL_ALWAYS_BOTTOM;
        drawseg.top_silhouette = SIL_ALWAYS_TOP;
    }

    // calculate rw_offset (only needed for textured lines)
    segtextured = midtexture != null or toptexture != null or bottomtexture != null or maskedtexture;

    if (segtextured) {
        // How far along the wall the first vertex is from the foot of that
        // perpendicular, for texture alignment.
        rw_offset = FixedMul(hyp, m_angle.finesine[v1_angle >> ANGLETOFINESHIFT]);
        if (normalangle -% wall.angle1 < ANG180) rw_offset = -%rw_offset;

        rw_offset +%= sidedef.textureoffset +% seg.offset;
        rw_centerangle = ANG90 +% r_main.viewangle -% normalangle;

        if (r_main.fixedcolormap == null) {
            r_main.walllights = wallLights(seg, front);
        }
    }

    // If a floor / ceiling plane is on the wrong side of the view plane, it
    // is definitely invisible and doesn't need to be marked.
    if (front.floorheight >= r_main.viewz) {
        // above view plane
        markfloor = false;
    }

    // Note: sky ceilings stay marked below eye level so the sky fills in above
    // lowered walls. Sky floors, "pits", do not have this property on raised
    // walls.
    if (front.ceilingheight <= r_main.viewz and
        front.ceilingpic != r_sky.skyflatnum)
    {
        // below view plane
        markceiling = false;
    }

    // calculate incremental stepping values for texture edges
    worldtop >>= HEIGHTSHIFT;
    worldbottom >>= HEIGHTSHIFT;

    topstep = -%FixedMul(rw_scalestep, worldtop);
    topfrac = (r_main.centeryfrac >> HEIGHTSHIFT) -% FixedMul(worldtop, rw_scale);

    bottomstep = -%FixedMul(rw_scalestep, worldbottom);
    bottomfrac = (r_main.centeryfrac >> HEIGHTSHIFT) -% FixedMul(worldbottom, rw_scale);

    if (back_sector != null) {
        worldhigh >>= HEIGHTSHIFT;
        worldlow >>= HEIGHTSHIFT;

        if (worldhigh < worldtop) {
            pixhigh = (r_main.centeryfrac >> HEIGHTSHIFT) -% FixedMul(worldhigh, rw_scale);
            pixhighstep = -%FixedMul(rw_scalestep, worldhigh);
        }

        if (worldlow > worldbottom) {
            pixlow = (r_main.centeryfrac >> HEIGHTSHIFT) -% FixedMul(worldlow, rw_scale);
            pixlowstep = -%FixedMul(rw_scalestep, worldlow);
        }
    }

    // render it
    if (markceiling) {
        r_plane.ceilingplane = r_plane.R_CheckPlane(r_plane.ceilingplane.?, rw_x, rw_stopx - 1);
    }

    if (markfloor) {
        r_plane.floorplane = r_plane.R_CheckPlane(r_plane.floorplane.?, rw_x, rw_stopx - 1);
    }

    R_RenderSegLoop(distance);

    // save sprite clipping info
    if ((drawseg.top_silhouette != null or maskedtexture) and drawseg.sprtopclip == null) {
        const clip = r_plane.allocOpenings(columns);
        @memcpy(clip, r_plane.ceilingclip[first..][0..columns]);
        drawseg.sprtopclip = clip;
    }

    if ((drawseg.bottom_silhouette != null or maskedtexture) and drawseg.sprbottomclip == null) {
        const clip = r_plane.allocOpenings(columns);
        @memcpy(clip, r_plane.floorclip[first..][0..columns]);
        drawseg.sprbottomclip = clip;
    }

    if (maskedtexture and drawseg.top_silhouette == null) {
        drawseg.top_silhouette = SIL_ALWAYS_TOP;
    }

    if (maskedtexture and drawseg.bottom_silhouette == null) {
        drawseg.bottom_silhouette = SIL_ALWAYS_BOTTOM;
    }
}
