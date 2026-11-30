const c = @import("c");

const doomdef = @import("doomdef.zig");
const doomstat = @import("doomstat.zig");
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FRACBITS = m_fixed.FRACBITS;
const r_data = @import("r_data.zig");
const v_video = @import("v_video.zig");
const w_wad = @import("w_wad.zig");
const z_zone = @import("z_zone.zig");

const MAXWIDTH = 1120;
const MAXHEIGHT = 832;

/// status bar height at bottom of screen
const SBARHEIGHT = 32;

pub export var viewwidth: c_int = 0;
pub export var scaledviewwidth: c_int = 0;
pub export var viewheight: c_int = 0;
pub export var viewwindowx: c_int = 0;
pub export var viewwindowy: c_int = 0;
pub export var ylookup: [MAXHEIGHT][*]u8 = undefined;
pub export var columnofs: [MAXWIDTH]c_int = @splat(0);

pub export var dc_translation: [*]u8 = undefined;
pub var translation_tables: []u8 = undefined;
pub export var translationtables: [*]u8 = undefined;

// R_DrawColumn parameters
pub export var dc_colormap: [*]u8 = undefined;
pub export var dc_x: c_int = 0;
pub export var dc_yl: c_int = 0;
pub export var dc_yh: c_int = 0;
pub export var dc_iscale: fixed_t = 0;
pub export var dc_texturemid: fixed_t = 0;

/// first pixel in a column (possibly virtual)
pub export var dc_source: [*]const u8 = undefined;

// R_DrawSpan parameters
pub export var ds_y: c_int = 0;
pub export var ds_x1: c_int = 0;
pub export var ds_x2: c_int = 0;

pub export var ds_colormap: [*]u8 = undefined;

pub export var ds_xfrac: fixed_t = 0;
pub export var ds_yfrac: fixed_t = 0;
pub export var ds_xstep: fixed_t = 0;
pub export var ds_ystep: fixed_t = 0;

/// start of a 64*64 tile image.
pub export var ds_source: [*]u8 = undefined;

// Spectre/Invisibility
const FUZZTABLE = 50;
const FUZZOFF = doomdef.SCREENWIDTH;

const fuzzoffset = [FUZZTABLE]c_int{
    FUZZOFF,  -FUZZOFF, FUZZOFF,  -FUZZOFF, FUZZOFF,
    FUZZOFF,  -FUZZOFF, FUZZOFF,  FUZZOFF,  -FUZZOFF,
    FUZZOFF,  FUZZOFF,  FUZZOFF,  -FUZZOFF, FUZZOFF,
    FUZZOFF,  FUZZOFF,  -FUZZOFF, -FUZZOFF, -FUZZOFF,
    -FUZZOFF, FUZZOFF,  -FUZZOFF, -FUZZOFF, FUZZOFF,
    FUZZOFF,  FUZZOFF,  FUZZOFF,  -FUZZOFF, FUZZOFF,
    -FUZZOFF, FUZZOFF,  FUZZOFF,  -FUZZOFF, -FUZZOFF,
    FUZZOFF,  FUZZOFF,  -FUZZOFF, -FUZZOFF, -FUZZOFF,
    -FUZZOFF, FUZZOFF,  FUZZOFF,  FUZZOFF,  FUZZOFF,
    -FUZZOFF, FUZZOFF,  FUZZOFF,  -FUZZOFF, FUZZOFF,
};

var fuzzpos: usize = 0;

/// Draws one column of a wall or sprite: screen column dc_x from row dc_yl
/// to dc_yh, reading the texture column dc_source from row dc_texturemid at
/// the view's center row, dc_iscale texture rows per screen row, shaded
/// through dc_colormap.
///
/// A column is a vertical slice/span from a wall texture that, given the DOOM
/// style restrictions on the view orientation, will always have constant z
/// depth. Thus a special case loop for very fast rendering can be used. It has
/// also been used with Wolfenstein 3D.
pub export fn R_DrawColumn() void {
    // Zero length, column does not exceed a pixel.
    if (dc_yh - dc_yl < 0) return;

    var dest = ylookup[@intCast(dc_yl)] + @as(usize, @intCast(columnofs[@intCast(dc_x)]));

    const fracstep = dc_iscale;
    var frac = dc_texturemid +% (dc_yl - c.centery) *% fracstep;

    for (0..@intCast(dc_yh - dc_yl + 1)) |_| {
        // The texture row, wrapping every 128 rows: textures repeat vertically at
        // 128, so taller ones tile wrongly (vanilla's tall texture limit).
        const row: usize = @intCast((frac >> FRACBITS) & 127);
        dest[0] = dc_colormap[dc_source[row]];

        dest += doomdef.SCREENWIDTH;
        frac +%= fracstep;
    }
}

/// Low detail R_DrawColumn: dc_x counts half-resolution columns, so each row
/// is drawn into the two screen pixels the column covers.
pub export fn R_DrawColumnLow() void {
    // Zero length.
    if (dc_yh - dc_yl < 0) return;

    // Blocky mode, need to multiply by 2.
    dc_x <<= 1;

    var dest = ylookup[@intCast(dc_yl)] + @as(usize, @intCast(columnofs[@intCast(dc_x)]));
    var dest2 = ylookup[@intCast(dc_yl)] + @as(usize, @intCast(columnofs[@intCast(dc_x + 1)]));

    const fracstep = dc_iscale;
    var frac = dc_texturemid +% (dc_yl - c.centery) *% fracstep;

    for (0..@intCast(dc_yh - dc_yl + 1)) |_| {
        // Hack. Does not work correctly.
        const row: usize = @intCast((frac >> FRACBITS) & 127);
        const color = dc_colormap[dc_source[row]];
        dest[0] = color;
        dest2[0] = color;

        dest += doomdef.SCREENWIDTH;
        dest2 += doomdef.SCREENWIDTH;
        frac +%= fracstep;
    }
}

/// Creates a fuzzy image by copying the pixel above or below each one,
/// darkened. Used for spectres and invisible players (SHADOW).
pub export fn R_DrawFuzzColumn() void {
    // Adjust borders. Low and high.
    if (dc_yl == 0) dc_yl = 1;
    if (dc_yh == viewheight - 1) dc_yh = viewheight - 2;

    // Zero length.
    if (dc_yh - dc_yl < 0) return;

    // Does not work with blocky mode.
    var dest = ylookup[@intCast(dc_yl)] + @as(usize, @intCast(columnofs[@intCast(dc_x)]));

    for (0..@intCast(dc_yh - dc_yl + 1)) |_| {
        // Copy the pixel one row above or below, darkened through colormap 6.
        const neighbor = if (fuzzoffset[fuzzpos] > 0) dest + FUZZOFF else dest - FUZZOFF;
        dest[0] = r_data.colormaps[6 * 256 + @as(usize, neighbor[0])];

        fuzzpos += 1;
        if (fuzzpos == FUZZTABLE) fuzzpos = 0;

        dest += doomdef.SCREENWIDTH;
    }
}

/// Used to draw player sprites with the green colorramp mapped to others.
/// Could be used with different translation tables, e.g. the lighter colored
/// version of the BaronOfHell, the HellKnight, uses identical sprites, kinda
/// brightened up.
pub export fn R_DrawTranslatedColumn() void {
    if (dc_yh - dc_yl < 0) return;

    var dest = ylookup[@intCast(dc_yl)] + @as(usize, @intCast(columnofs[@intCast(dc_x)]));
    const fracstep = dc_iscale;
    var frac = dc_texturemid +% (dc_yl - c.centery) *% fracstep;

    // Here we do an additional index remapping.
    for (0..@intCast(dc_yh - dc_yl + 1)) |_| {
        // The row can be -1 at the top of a post. The C reads the byte before
        // the post's pixels then, its padding byte, which matches the first
        // pixel.
        const row = frac >> FRACBITS;
        const texel = if (row >= 0) dc_source[@intCast(row)] else (dc_source - @as(usize, @intCast(-row)))[0];
        dest[0] = dc_colormap[dc_translation[texel]];
        dest += doomdef.SCREENWIDTH;
        frac +%= fracstep;
    }
}

/// Creates the translation tables to map the green color ramp to gray, brown,
/// red. Assumes a given structure of the PLAYPAL. Could be read from a lump
/// instead.
pub export fn R_InitTranslationTables() void {
    translation_tables = z_zone.alloc(u8, 256 * 3, .Static, null);
    translationtables = translation_tables.ptr;

    // Players 2-4 wear gray, brown and red: each table maps the 16-color green
    // ramp (0x70-0x7f) to the matching shade of that ramp, and every other
    // color to itself.
    const gray = translation_tables[0..256];
    const brown = translation_tables[256..512];
    const red = translation_tables[512..768];
    for (gray, brown, red, 0..) |*g, *b, *r, i| {
        const color: u8 = @intCast(i);
        if (color >= 0x70 and color <= 0x7f) {
            const shade = color & 0xf;
            g.* = 0x60 + shade;
            b.* = 0x40 + shade;
            r.* = 0x20 + shade;
        } else {
            g.* = color;
            b.* = color;
            r.* = color;
        }
    }
}

/// With DOOM style restrictions on view orientation, the floors and ceilings
/// consist of horizontal slices or spans with constant z depth. However,
/// rotation around the world z axis is possible, thus this mapping, while
/// simpler and faster than perspective correct texture mapping, has to
/// traverse the texture at an angle in all but a few cases. In consequence,
/// flats are not stored by column (like walls), and the inner loop has to step
/// in texture space u and v.
pub export fn R_DrawSpan() void {
    var xfrac = ds_xfrac;
    var yfrac = ds_yfrac;

    var dest = ylookup[@intCast(ds_y)] + @as(usize, @intCast(columnofs[@intCast(ds_x1)]));
    for (0..@intCast(ds_x2 - ds_x1 + 1)) |_| {
        // Current texture index in u,v.
        const spot: usize = @intCast(((yfrac >> (16 - 6)) & (63 * 64)) + ((xfrac >> 16) & 63));

        // Lookup pixel from flat texture tile, re-index using light/colormap.
        dest[0] = ds_colormap[ds_source[spot]];
        dest += 1;

        // Next step in u,v.
        xfrac +%= ds_xstep;
        yfrac +%= ds_ystep;
    }
}

/// Low graphics quality version of R_DrawSpan
pub export fn R_DrawSpanLow() void {
    var xfrac = ds_xfrac;
    var yfrac = ds_yfrac;

    // Blocky mode, need to multiply by 2.
    ds_x1 <<= 1;
    ds_x2 <<= 1;

    var dest = ylookup[@intCast(ds_y)] + @as(usize, @intCast(columnofs[@intCast(ds_x1)]));
    for (0..@intCast(ds_x2 - ds_x1 + 1)) |_| {
        const spot: usize = @intCast(((yfrac >> (16 - 6)) & (63 * 64)) + ((xfrac >> 16) & 63));
        // Lowres/blocky mode does it twice, while scale is adjusted appropriately.
        dest[0] = ds_colormap[ds_source[spot]];
        dest[1] = ds_colormap[ds_source[spot]];
        dest += 2;

        xfrac +%= ds_xstep;
        yfrac +%= ds_ystep;
    }
}

/// Creates lookup tables that avoid multiplies and other hazzles for getting
/// the framebuffer address of a pixel to draw.
pub export fn R_InitBuffer(width: c_int, height: c_int) void {
    // Handle resize, e.g. smaller view windows with border and/or status bar.
    viewwindowx = (doomdef.SCREENWIDTH - width) >> 1;

    // Column offset. For windows.
    for (columnofs[0..@intCast(width)], 0..) |*ofs, i| {
        ofs.* = viewwindowx + @as(c_int, @intCast(i));
    }

    // Same with base row offset
    viewwindowy = if (width == doomdef.SCREENWIDTH) 0 else (doomdef.SCREENHEIGHT - SBARHEIGHT - height) >> 1;

    // Precalculate all row offsets.
    for (ylookup[0..@intCast(height)], 0..) |*row, i| {
        row.* = v_video.screens[0] + (i + @as(usize, @intCast(viewwindowy))) * doomdef.SCREENWIDTH;
    }
}

/// Fills the back screen with a pattern for variable screen sizes.
/// Also draws a beveled edge.
pub fn R_FillBackScreen() void {
    if (scaledviewwidth == doomdef.SCREENWIDTH) return;

    const border_name = if (doomstat.gamemode == .Commercial) "GRNROCK" else "FLOOR7_2";
    const flat = w_wad.W_CacheLumpName([*]const u8, border_name, .Cache);
    const screen = v_video.screens[1][0 .. doomdef.SCREENWIDTH * (doomdef.SCREENHEIGHT - SBARHEIGHT)];

    for (0..doomdef.SCREENHEIGHT - SBARHEIGHT) |y| {
        // Each screen row repeats one row of the 64x64 flat across the width.
        const flat_row = flat[(y & 63) * 64 ..][0..64];
        const screen_row = screen[y * doomdef.SCREENWIDTH ..][0..doomdef.SCREENWIDTH];

        var x: usize = 0;
        while (x < screen_row.len) : (x += 64) {
            const n = @min(64, screen_row.len - x);
            @memcpy(screen_row[x..][0..n], flat_row[0..n]);
        }
    }

    // Draw beveled edge.
    const top = w_wad.W_CacheLumpName(*c.patch_t, "brdr_t", .Cache);
    var x: c_int = 0;
    while (x < scaledviewwidth) : (x += 8) {
        v_video.V_DrawPatchSigned(viewwindowx + x, viewwindowy - 8, 1, top);
    }

    const bottom = w_wad.W_CacheLumpName(*c.patch_t, "brdr_b", .Cache);
    x = 0;
    while (x < scaledviewwidth) : (x += 8) {
        v_video.V_DrawPatchSigned(viewwindowx + x, viewwindowy + viewheight, 1, bottom);
    }

    const left = w_wad.W_CacheLumpName(*c.patch_t, "brdr_l", .Cache);
    var y: c_int = 0;
    while (y < viewheight) : (y += 8) {
        v_video.V_DrawPatchSigned(viewwindowx - 8, viewwindowy + y, 1, left);
    }

    const right = w_wad.W_CacheLumpName(*c.patch_t, "brdr_r", .Cache);
    y = 0;
    while (y < viewheight) : (y += 8) {
        v_video.V_DrawPatchSigned(viewwindowx + scaledviewwidth, viewwindowy + y, 1, right);
    }

    v_video.V_DrawPatchSigned(viewwindowx - 8, viewwindowy - 8, 1, w_wad.W_CacheLumpName(*c.patch_t, "brdr_tl", .Cache));
    v_video.V_DrawPatchSigned(viewwindowx + scaledviewwidth, viewwindowy - 8, 1, w_wad.W_CacheLumpName(*c.patch_t, "brdr_tr", .Cache));
    v_video.V_DrawPatchSigned(viewwindowx - 8, viewwindowy + viewheight, 1, w_wad.W_CacheLumpName(*c.patch_t, "brdr_bl", .Cache));
    v_video.V_DrawPatchSigned(viewwindowx + scaledviewwidth, viewwindowy + viewheight, 1, w_wad.W_CacheLumpName(*c.patch_t, "brdr_br", .Cache));
}

/// Copies `count` bytes at `ofs` from the back screen (screens[1]) to the
/// screen being drawn (screens[0]).
pub fn R_VideoErase(ofs: usize, count: usize) void {
    @memcpy(v_video.screens[0][ofs..][0..count], v_video.screens[1][ofs..][0..count]);
}

/// Restores the border around a reduced view from the back screen, which
/// R_FillBackScreen draws, erasing anything drawn over it, e.g. the menu.
pub fn R_DrawViewBorder() void {
    if (scaledviewwidth == doomdef.SCREENWIDTH) return;

    const top: usize = @intCast(@divTrunc(doomdef.SCREENHEIGHT - SBARHEIGHT - viewheight, 2));
    var side: usize = @intCast(@divTrunc(doomdef.SCREENWIDTH - scaledviewwidth, 2));

    // copy top and one line of left side.
    R_VideoErase(0, top * doomdef.SCREENWIDTH + side);

    // copy one line of right side and bottom
    var ofs = (@as(usize, @intCast(viewheight)) + top) * doomdef.SCREENWIDTH - side;
    R_VideoErase(ofs, top * doomdef.SCREENWIDTH + side);

    // copy sides using wraparound.
    ofs = top * doomdef.SCREENWIDTH + doomdef.SCREENWIDTH - side;
    side *= 2;

    for (1..@intCast(viewheight)) |_| {
        R_VideoErase(ofs, side);
        ofs += doomdef.SCREENWIDTH;
    }
}
