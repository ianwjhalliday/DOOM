const c = @import("c");
const std = @import("std");

const doomdef = @import("doomdef.zig");
const doomstat = @import("doomstat.zig");
const d_player = @import("d_player.zig");
const Player = d_player.Player;
const i_system = @import("i_system.zig");
const I_Error = i_system.I_Error;
const m_angle = @import("m_angle.zig");
const angle_t = m_angle.angle_t;
const ANG45 = m_angle.ANG45;
const ANG180 = m_angle.ANG180;
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FixedAbs = m_fixed.FixedAbs;
const FixedDiv = m_fixed.FixedDiv;
const FixedMul = m_fixed.FixedMul;
const FRACBITS = m_fixed.FRACBITS;
const FRACUNIT = m_fixed.FRACUNIT;
const p_mobj = @import("p_mobj.zig");
const MF_SHADOW = p_mobj.MF_SHADOW;
const MF_TRANSLATION = p_mobj.MF_TRANSLATION;
const MF_TRANSSHIFT = p_mobj.MF_TRANSSHIFT;
const MObj = p_mobj.MObj;
const p_pspr = @import("p_pspr.zig");
const FF_FRAMEMASK = p_pspr.FF_FRAMEMASK;
const FF_FULLBRIGHT = p_pspr.FF_FULLBRIGHT;
const r_data = @import("r_data.zig");
const r_draw = @import("r_draw.zig");
const r_main = @import("r_main.zig");
const Colormap = r_main.Colormap;
const LIGHTLEVELS = r_main.LIGHTLEVELS;
const LIGHTSCALESHIFT = r_main.LIGHTSCALESHIFT;
const LIGHTSEGSHIFT = r_main.LIGHTSEGSHIFT;
const MAXLIGHTSCALE = r_main.MAXLIGHTSCALE;
const r_segs = @import("r_segs.zig");
const w_wad = @import("w_wad.zig");
const z_zone = @import("z_zone.zig");

/// angle_t's top 3 bits pick one of a sprite's 8 rotations.
const ANGLETOROTATIONSHIFT = 29;

pub var pspritescale: fixed_t = 0;
pub var pspriteiscale: fixed_t = 0;

var spritelights: *const [MAXLIGHTSCALE]*const Colormap = undefined;

/// Clip rows that never hide anything from the top (the row above the screen).
pub const negonearray: [doomdef.SCREENWIDTH]c_short = @splat(-1);
pub var screenheightarray: [doomdef.SCREENWIDTH]c_short = @splat(0);

// variables used to look up and range check thing_t sprites patches
pub var sprites: []SpriteDef = undefined;

const SpriteDef = struct {
    frames: []SpriteFrame,
};

const SpriteFrame = struct {
    /// Sprite rotation 0 is facing the viewer, rotation 1 is one angle turn
    /// CLOCKWISE around the axis looking from above. This is not the same as
    /// the angle, which increases counter clockwise (protractor).
    rotate: bool,
    lump: [8]c_short,
    flip: [8]bool,
};

const BuilderFrame = struct {
    rotate: ?bool = null, // null until a lump for this frame is found
    lump: [8]c_short = @splat(-1),
    flip: [8]bool = @splat(false),
};

/// The frames found so far for the sprite being defined.
const SpriteBuilder = struct {
    name: [:0]const u8,
    frames: [29]BuilderFrame = @splat(.{}),
    max_frame: i32 = -1, // the highest frame installed, -1 if none

    fn install(self: *SpriteBuilder, lump: c_int, frame: usize, rotation: u8, flipped: bool) void {
        if (frame >= 29 or rotation > 8) {
            I_Error("R_InitSprites: Bad frame characters in lump %i", lump);
        }

        self.max_frame = @max(self.max_frame, @as(i32, @intCast(frame)));

        if (rotation == 0) {
            // the lump should be used for all rotations
            if (self.frames[frame].rotate) |rotate|
                if (rotate) {
                    I_Error("R_InitSprites: Sprite %s frame %c has rotations and a rot=0 lump", self.name.ptr, @as(c_int, @intCast('A' + frame)));
                } else {
                    I_Error("R_InitSprites: Sprite %s frame %c has multiple rot=0 lump", self.name.ptr, @as(c_int, @intCast('A' + frame)));
                };

            self.frames[frame].rotate = false;
            for (0..8) |r| {
                self.frames[frame].lump[r] = @intCast(lump - r_data.firstspritelump);
                self.frames[frame].flip[r] = flipped;
            }

            return;
        }

        // the lump is only used for one rotation
        if (self.frames[frame].rotate == false) {
            I_Error("R_InitSprites: Sprite %s frame %c has rotations and a rot=0 lump", self.name.ptr, @as(c_int, @intCast('A' + frame)));
        }

        self.frames[frame].rotate = true;

        // make zero based; lump names count rotations from 1
        const r = rotation - 1;
        if (self.frames[frame].lump[r] != -1) {
            I_Error("R_InitSprites: Sprite %s : %c : %c has two lumps mapped to it", self.name.ptr, @as(c_int, @intCast('A' + frame)), '1' + r);
        }

        self.frames[frame].lump[r] = @intCast(lump - r_data.firstspritelump);
        self.frames[frame].flip[r] = flipped;
    }
};

/// Pass a null terminated list of sprite names (4 chars exactly) to be used.
/// Builds the sprite rotation matrixes to account for horizontally flipped
/// sprites. Will report an error if the lumps are inconsistant. Only called
/// at startup.
///
/// Sprite lump names are 4 characters for the actor, a letter for the frame,
/// and a number for the rotation. A sprite that is flippable will have an
/// additional letter/number appended. The rotation character can be 0 to
/// signify no rotations.
fn R_InitSpriteDefs(namelist: []const [:0]const u8) void {
    sprites = z_zone.alloc(SpriteDef, namelist.len, .Static, null);

    const first_sprite_lump: usize = @intCast(r_data.firstspritelump);
    const sprite_lumps = w_wad.lumpinfo[first_sprite_lump..][0..r_data.sprite_patches.len];

    for (namelist, 0..) |name, i| {
        var builder = SpriteBuilder{ .name = name };

        for (sprite_lumps, first_sprite_lump..) |*lump, l| {
            // Find sprite's lump by name, noting that the sprite lump name
            // encodes the frame and rotation in its fifth and six characters,
            // so find it by looking only at the four-character prefix.
            // This assumes name buffers are at least four characters long.
            if (!std.mem.eql(u8, lump.name[0..4], name[0..4])) continue;

            const frame = lump.name[4] -% 'A';
            const rotation = lump.name[5] -% '0';
            const patched: c_int = if (doomstat.modifiedgame != c.false)
                w_wad.W_GetNumForName(&lump.name)
            else
                @intCast(l);

            builder.install(patched, frame, rotation, false);

            if (lump.name[6] != 0) {
                // mirror it when there is a second pair of frame and rotation
                const mirror_frame = lump.name[6] -% 'A';
                const mirror_rotation = lump.name[7] -% '0';
                // BUG: `l` is used instead of `patched` so a modified game
                // mirrors the wrong sprite if it was patched by a PWAD.
                builder.install(@intCast(l), mirror_frame, mirror_rotation, true);
            }
        }

        // check the frames that were found for completeness
        if (builder.max_frame == -1) {
            sprites[i].frames = &.{};
            continue;
        }

        const num_frames: usize = @intCast(builder.max_frame + 1);
        for (builder.frames[0..num_frames], 0..) |*frame, frame_num| {
            const rotate = frame.rotate orelse
                I_Error("R_InitSprites: No patches found for %s frame %c", name.ptr, @as(c_int, @intCast('A' + frame_num)));

            // must have all 8 frames
            if (rotate) for (0..8) |r| if (frame.lump[r] == -1)
                I_Error("R_InitSprites: Sprite %s frame %c is missing rotations", name.ptr, @as(c_int, @intCast('A' + frame_num)));
        }

        // allocate the frames present and copy them in
        sprites[i].frames = z_zone.alloc(SpriteFrame, num_frames, .Static, null);
        for (builder.frames[0..num_frames], 0..) |*frame, frame_num| {
            sprites[i].frames[frame_num] = .{
                .lump = frame.lump,
                .flip = frame.flip,
                .rotate = frame.rotate.?,
            };
        }
    }
}

const VisSprite = struct {
    x1: c_int,
    x2: c_int,

    // for line side calculation
    gx: fixed_t = 0,
    gy: fixed_t = 0,

    // global bottom / top for silhouette clipping
    gz: fixed_t = 0,
    gzt: fixed_t = 0,

    // horizontal position of x1
    startfrac: fixed_t,
    scale: fixed_t,

    // negative if flipped
    xiscale: fixed_t,

    texturemid: fixed_t,
    patch: c_int,

    // for color translation, shadow draw, and maxbright
    colormap: ?*const Colormap,

    mobjflags: c_int,
};

const MAXVISSPRITES = 128;
var vissprites: [MAXVISSPRITES]VisSprite = undefined;
var vissprite_count: usize = 0;
var overflowsprite: VisSprite = std.mem.zeroes(VisSprite);

pub fn R_InitSprites(namelist: []const [:0]const u8) void {
    R_InitSpriteDefs(namelist);
}

pub fn R_ClearSprites() void {
    vissprite_count = 0;
}

fn R_NewVisSprite() *VisSprite {
    if (vissprite_count == MAXVISSPRITES) return &overflowsprite;
    vissprite_count += 1;
    return &vissprites[vissprite_count - 1];
}

pub var spryscale: fixed_t = 0;
pub var sprtopscreen: fixed_t = 0;

pub fn R_DrawMaskedColumn(column: [*]const u8, ceilingclip: c_short, floorclip: c_short) void {
    const basetexturemid = r_draw.dc_texturemid;

    var post = column;
    while (post[0] != 0xff) {
        const topdelta = post[0];
        const length = post[1];
        // calculate unclipped screen coordinates for post
        const topscreen = sprtopscreen +% spryscale *% topdelta;
        const bottomscreen = topscreen +% spryscale *% length;

        r_draw.dc_yl = @max((topscreen +% FRACUNIT - 1) >> FRACBITS, ceilingclip + 1);
        r_draw.dc_yh = @min((bottomscreen -% 1) >> FRACBITS, floorclip - 1);

        if (r_draw.dc_yl <= r_draw.dc_yh) {
            r_draw.dc_source = post + 3; // the post's pixels
            r_draw.dc_texturemid = basetexturemid -% (@as(c_int, topdelta) << FRACBITS);

            r_main.colfunc();
        }

        post += @as(usize, length) + 4;
    }

    r_draw.dc_texturemid = basetexturemid;
}

fn R_DrawVisSprite(
    vis: *VisSprite,
    ceilingclip: *const [doomdef.SCREENWIDTH]c_short,
    floorclip: *const [doomdef.SCREENWIDTH]c_short,
) void {
    const patch = w_wad.W_CacheLumpNum([*]const u8, vis.patch + r_data.firstspritelump, .Cache);

    if (vis.colormap) |cm| {
        r_draw.dc_colormap = cm;
        if (vis.mobjflags & MF_TRANSLATION != 0) {
            r_main.colfunc = r_draw.R_DrawTranslatedColumn;
            // The translation bits pick a table: 1 gray, 2 brown, 3 red.
            const table: usize = @intCast((vis.mobjflags & MF_TRANSLATION) >> MF_TRANSSHIFT);
            r_draw.dc_translation = &r_draw.translation_tables[table - 1];
        }
    } else {
        // no colormap means shadow draw
        r_main.colfunc = r_main.fuzzcolfunc;
    }

    r_draw.dc_iscale = FixedAbs(vis.xiscale) >> r_main.detailshift;
    r_draw.dc_texturemid = vis.texturemid;

    spryscale = vis.scale;
    sprtopscreen = r_main.centeryfrac -% FixedMul(r_draw.dc_texturemid, spryscale);

    var frac = vis.startfrac;
    for (@intCast(vis.x1)..@intCast(vis.x2 + 1)) |x| {
        r_draw.dc_x = @intCast(x);
        const texturecolumn: usize = @intCast(frac >> FRACBITS);
        const ofs = std.mem.readInt(u32, patch[8..][texturecolumn * 4 ..][0..4], .little);
        R_DrawMaskedColumn(patch + ofs, ceilingclip[x], floorclip[x]);
        frac +%= vis.xiscale;
    }

    r_main.colfunc = r_main.basecolfunc;
}

const MINZ = FRACUNIT * 4;

fn R_ProjectSprite(thing: *MObj) void {
    // transform the origin point
    const tr_x = thing.x -% r_main.viewx;
    const tr_y = thing.y -% r_main.viewy;

    const gxtz = FixedMul(tr_x, r_main.viewcos);
    const gytz = -%FixedMul(tr_y, r_main.viewsin);
    const tz = gxtz -% gytz;

    // thing is behind view plane?
    if (tz < MINZ) return;

    const xscale = FixedDiv(r_main.projection, tz);

    const gxtx = -%FixedMul(tr_x, r_main.viewsin);
    const gytx = FixedMul(tr_y, r_main.viewcos);
    var tx = -%(gytx +% gxtx);

    // too far off to the side?
    if (FixedAbs(tx) > (tz << 2)) return;

    const sprdef = &sprites[@intCast(@backingInt(thing.sprite))];
    const sprframe = &sprdef.frames[@intCast(thing.frame & FF_FRAMEMASK)];

    // The rotation facing the viewer: the direction from the thing to the
    // viewer (the reverse of ang, so + 180°) relative to the thing's facing,
    // rounded to the nearest of the 8 rotations (+ half of 45°), as the top 3
    // bits of the angle.
    const rot: usize =
        if (sprframe.rotate)
            (r_main.R_PointToAngle(thing.x, thing.y) -% thing.angle +% ANG180 +% ANG45 / 2) >> ANGLETOROTATIONSHIFT
        else
            0;

    const lump: usize = @intCast(sprframe.lump[rot]);
    const flip = sprframe.flip[rot];
    const patch = &r_data.sprite_patches[lump];

    // calculate edges of the shape
    tx -%= patch.left_offset;
    const x1 = (r_main.centerxfrac +% FixedMul(tx, xscale)) >> FRACBITS;

    // off the right side?
    if (x1 > r_draw.viewwidth) return;

    tx +%= patch.width;
    const x2 = ((r_main.centerxfrac +% FixedMul(tx, xscale)) >> FRACBITS) - 1;

    // off the left side?
    if (x2 < 0) return;

    const iscale = FixedDiv(FRACUNIT, xscale);

    // store information in a VisSprite
    const vis = R_NewVisSprite();
    vis.mobjflags = thing.flags;
    vis.scale = xscale << r_main.detailshift;
    vis.gx = thing.x;
    vis.gy = thing.y;
    vis.gz = thing.z;
    vis.gzt = thing.z +% patch.top_offset;
    vis.texturemid = vis.gzt -% r_main.viewz;
    vis.x1 = @max(x1, 0);
    vis.x2 = @min(x2, r_draw.viewwidth - 1);
    vis.startfrac = if (flip) patch.width - 1 else 0;
    vis.xiscale = if (flip) -iscale else iscale;
    // Skip the texture columns cut off by the left edge.
    if (x1 < 0) vis.startfrac +%= vis.xiscale *% -x1;
    vis.patch = @intCast(lump);
    // Sprite drawing is either shadow effect, fixed mapping, full bright, or
    // diminished lighting based on xscale.
    vis.colormap = if (thing.flags & MF_SHADOW != 0)
        null
    else if (r_main.fixedcolormap != null)
        r_main.fixedcolormap
    else if (thing.frame & FF_FULLBRIGHT != 0)
        &r_data.colormaps[0]
    else
        spritelights[@intCast(@min(xscale >> (LIGHTSCALESHIFT - @as(u5, r_main.detailshift)), MAXLIGHTSCALE - 1))];
}

pub fn R_AddSprites(sec: *c.sector_t) void {
    // BSP is traversed by subsector. A sector might have been split into
    // several subsectors during BSP building. Thus we check whether its
    // already added.
    if (sec.validcount == r_main.validcount) return;

    // Well, now it will be done.
    sec.validcount = r_main.validcount;

    const lightnum = (sec.lightlevel >> LIGHTSEGSHIFT) + r_main.extralight;
    const index: usize = @intCast(std.math.clamp(lightnum, 0, LIGHTLEVELS - 1));
    spritelights = &r_main.scalelight[index];

    // Handle all things in sector.
    var thing = sec.thinglist;
    while (thing != null) : (thing = thing.*.snext) {
        R_ProjectSprite(@ptrCast(thing));
    }
}

const BASEYCENTER = 100;

fn R_DrawPSprite(psp: *p_pspr.PspDef) void {
    const sprdef = &sprites[@intCast(@backingInt(psp.state.?.sprite))];
    const sprframe = &sprdef.frames[@intCast(psp.state.?.frame & FF_FRAMEMASK)];

    const lump: usize = @intCast(sprframe.lump[0]);
    const flip = sprframe.flip[0];
    const patch = &r_data.sprite_patches[lump];

    // calculate edges of the shape
    var tx = psp.sx -% doomdef.SCREENWIDTH / 2 * FRACUNIT;

    tx -%= patch.left_offset;
    const x1 = (r_main.centerxfrac +% FixedMul(tx, pspritescale)) >> FRACBITS;

    // off the right side
    if (x1 > r_draw.viewwidth) return;

    tx +%= patch.width;
    const x2 = ((r_main.centerxfrac +% FixedMul(tx, pspritescale)) >> FRACBITS) - 1;

    // off the left side
    if (x2 < 0) return;

    const colormap: ?*const Colormap =
        if (r_main.viewplayer.powerShows(.Invisibility))
            null
        else if (r_main.fixedcolormap != null)
            r_main.fixedcolormap
        else if (psp.state.?.frame & FF_FULLBRIGHT != 0)
            &r_data.colormaps[0]
        else
            spritelights[MAXLIGHTSCALE - 1];

    // store information in a VisSprite
    var vis = VisSprite{
        .mobjflags = 0,
        .texturemid = (BASEYCENTER << FRACBITS) + FRACUNIT / 2 -% (psp.sy -% patch.top_offset),
        .x1 = @max(x1, 0),
        .x2 = @min(x2, r_draw.viewwidth - 1),
        .scale = pspritescale << r_main.detailshift,
        .xiscale = if (flip) -pspriteiscale else pspriteiscale,
        .startfrac = if (flip) patch.width - 1 else 0,
        .patch = @intCast(lump),
        .colormap = colormap,
    };
    if (x1 < 0) vis.startfrac +%= vis.xiscale *% -x1;

    // clip to screen bounds
    R_DrawVisSprite(&vis, &negonearray, &screenheightarray);
}

fn R_DrawPlayerSprites() void {
    // get light level
    const lightnum = (r_main.viewplayer.mo.?.subsector.sector.*.lightlevel >> LIGHTSEGSHIFT) + r_main.extralight;
    const index: usize = @intCast(std.math.clamp(lightnum, 0, LIGHTLEVELS - 1));
    spritelights = &r_main.scalelight[index];

    // add all active psprites
    for (&r_main.viewplayer.psprites) |*psp| if (psp.state != null) {
        R_DrawPSprite(psp);
    };
}

/// Sorts the sprites far to near (by ascending scale), so nearer ones are
/// drawn over farther ones. The sort is stable, so sprites at equal scale
/// keep the order R_ProjectSprite added them in, as vanilla's selection
/// sort did.
fn R_SortVisSprites() void {
    std.mem.sort(VisSprite, vissprites[0..vissprite_count], {}, struct {
        fn lessThan(_: void, a: VisSprite, b: VisSprite) bool {
            return a.scale < b.scale;
        }
    }.lessThan);
}

fn R_DrawSprite(spr: *VisSprite) void {
    var clipbot: [doomdef.SCREENWIDTH]c_short = undefined;
    var cliptop: [doomdef.SCREENWIDTH]c_short = undefined;
    @memset(clipbot[@intCast(spr.x1)..@intCast(spr.x2 + 1)], -2);
    @memset(cliptop[@intCast(spr.x1)..@intCast(spr.x2 + 1)], -2);

    // Scan drawsegs from end to start for obscuring segs. The first drawseg
    // that has a greater scale is the clip seg.
    var segs = std.mem.reverseIterator(r_segs.drawSegs());
    while (segs.nextPtr()) |ds| {
        // determine if the drawseg obscures the sprite
        if (ds.x1 > spr.x2 or ds.x2 < spr.x1 or
            (ds.bottom_silhouette == null and ds.top_silhouette == null and ds.maskedtexturecol == null))
        {
            // does not cover sprite
            continue;
        }

        const r1 = if (ds.x1 < spr.x1) spr.x1 else ds.x1;
        const r2 = if (ds.x2 > spr.x2) spr.x2 else ds.x2;

        const lowscale = @min(ds.scale1, ds.scale2);
        const scale = @max(ds.scale1, ds.scale2);

        if (scale < spr.scale or
            (lowscale < spr.scale and
                r_main.R_PointOnSegSide(spr.gx, spr.gy, ds.curline) == 0))
        {
            // masked mid texture?
            if (ds.maskedtexturecol != null) {
                r_segs.R_RenderMaskedSegRange(ds, r1, r2);
            }
            // seg is behind sprite
            continue;
        }

        // clip this piece of the sprite
        const clip_bot = if (ds.bottom_silhouette) |h| spr.gz < h else false;
        const clip_top = if (ds.top_silhouette) |h| spr.gzt > h else false;
        for (@intCast(r1)..@intCast(r2 + 1)) |x| {
            const i = x - @as(usize, @intCast(ds.x1));
            if (clip_bot and clipbot[x] == -2) clipbot[x] = ds.sprbottomclip.?[i];
            if (clip_top and cliptop[x] == -2) cliptop[x] = ds.sprtopclip.?[i];
        }
    }

    // all clipping has been performed, so draw the sprite

    // check for unclipped columns
    for (@intCast(spr.x1)..@intCast(spr.x2 + 1)) |x| {
        if (clipbot[x] == -2) clipbot[x] = @intCast(r_draw.viewheight);
        if (cliptop[x] == -2) cliptop[x] = -1;
    }

    R_DrawVisSprite(spr, &cliptop, &clipbot);
}

pub fn R_DrawMasked() void {
    // draw all vissprites back to front
    R_SortVisSprites();
    for (vissprites[0..vissprite_count]) |*spr| {
        R_DrawSprite(spr);
    }

    // render any remaining masked mid textures
    var segs = std.mem.reverseIterator(r_segs.drawSegs());
    while (segs.nextPtr()) |ds| {
        if (ds.maskedtexturecol != null) {
            r_segs.R_RenderMaskedSegRange(ds, ds.x1, ds.x2);
        }
    }

    // draw the psprites on top of everything (but only on main screen if
    // using three screen mode)
    if (r_main.viewangleoffset == 0) {
        R_DrawPlayerSprites();
    }
}
