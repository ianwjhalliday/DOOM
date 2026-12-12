const doomdef = @import("doomdef.zig");
const SCREENHEIGHT = doomdef.SCREENHEIGHT;
const SCREENWIDTH = doomdef.SCREENWIDTH;
const doomstat = @import("doomstat.zig");
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FRACBITS = m_fixed.FRACBITS;
const r_data = @import("r_data.zig");
const r_main = @import("r_main.zig");
const Colormap = r_main.Colormap;
const r_patch = @import("r_patch.zig");
const Patch = r_patch.Patch;
const v_video = @import("v_video.zig");
const w_wad = @import("w_wad.zig");

const MAXWIDTH = 1120;
const MAXHEIGHT = 832;

/// status bar height at bottom of screen
const SBARHEIGHT = 32;

pub var viewwidth: c_int = 0;
pub var scaledviewwidth: c_int = 0;
pub var viewheight: c_int = 0;
pub var viewwindowx: c_int = 0;
pub var viewwindowy: c_int = 0;

pub var translation_tables: [3][256]u8 = undefined;
pub var dc_translation: *const [256]u8 = undefined;

// R_DrawColumn parameters
pub var dc_colormap: *const Colormap = undefined;
pub var dc_x: c_int = 0;
pub var dc_yl: c_int = 0;
pub var dc_yh: c_int = 0;
pub var dc_iscale: fixed_t = 0;
pub var dc_texturemid: fixed_t = 0;

/// first pixel in a column (possibly virtual)
pub var dc_source: [*]const u8 = undefined;

// R_DrawSpan parameters
pub var ds_y: c_int = 0;
pub var ds_x1: c_int = 0;
pub var ds_x2: c_int = 0;

pub var ds_colormap: *const Colormap = undefined;

pub var ds_xfrac: fixed_t = 0;
pub var ds_yfrac: fixed_t = 0;
pub var ds_xstep: fixed_t = 0;
pub var ds_ystep: fixed_t = 0;

/// start of a 64*64 tile image.
pub var ds_source: [*]u8 = undefined;

// Spectre/Invisibility
const FUZZTABLE = 50;
const fuzzoffset = [FUZZTABLE]c_int{
    1,  -1, 1,  -1, 1,
    1,  -1, 1,  1,  -1,
    1,  1,  1,  -1, 1,
    1,  1,  -1, -1, -1,
    -1, 1,  -1, -1, 1,
    1,  1,  1,  -1, 1,
    -1, 1,  1,  -1, -1,
    1,  1,  -1, -1, -1,
    -1, 1,  1,  1,  1,
    -1, 1,  1,  -1, 1,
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
pub fn R_DrawColumn() void {
    // Zero length, column does not exceed a pixel.
    if (dc_yh - dc_yl < 0) return;

    const screen = &v_video.screens[0];
    const x: usize = @intCast(viewwindowx + dc_x);
    const top: usize = @intCast(viewwindowy + dc_yl);
    const bottom: usize = @intCast(viewwindowy + dc_yh);

    const fracstep = dc_iscale;
    var frac = dc_texturemid +% (dc_yl - r_main.centery) *% fracstep;

    for (screen[top .. bottom + 1]) |*row| {
        // The texture row, wrapping every 128 rows: textures repeat vertically at
        // 128, so taller ones tile wrongly (vanilla's tall texture limit).
        const texrow: usize = @intCast((frac >> FRACBITS) & 127);
        row[x] = dc_colormap[dc_source[texrow]];

        frac +%= fracstep;
    }
}

/// Low detail R_DrawColumn: dc_x counts half-resolution columns, so each row
/// is drawn into the two screen pixels the column covers.
pub fn R_DrawColumnLow() void {
    // Zero length.
    if (dc_yh - dc_yl < 0) return;

    const screen = &v_video.screens[0];
    // Blocky mode, need to multiply by 2.
    const x: usize = @intCast(viewwindowx + 2 * dc_x);
    const top: usize = @intCast(viewwindowy + dc_yl);
    const bottom: usize = @intCast(viewwindowy + dc_yh);

    const fracstep = dc_iscale;
    var frac = dc_texturemid +% (dc_yl - r_main.centery) *% fracstep;

    for (screen[top .. bottom + 1]) |*row| {
        // Hack. Does not work correctly.
        const texrow: usize = @intCast((frac >> FRACBITS) & 127);
        const color = dc_colormap[dc_source[texrow]];
        row[x] = color;
        row[x + 1] = color;

        frac +%= fracstep;
    }
}

/// Creates a fuzzy image by copying the pixel above or below each one,
/// darkened. Used for spectres and invisible players (SHADOW).
pub fn R_DrawFuzzColumn() void {
    // Adjust borders. Low and high.
    if (dc_yl == 0) dc_yl = 1;
    if (dc_yh == viewheight - 1) dc_yh = viewheight - 2;

    // Zero length.
    if (dc_yh - dc_yl < 0) return;

    const screen = &v_video.screens[0];
    const x: usize = @intCast(viewwindowx + dc_x);
    const top: usize = @intCast(viewwindowy + dc_yl);
    const bottom: usize = @intCast(viewwindowy + dc_yh);

    for (top .. bottom + 1) |y| {
        // Copy the pixel one row above or below, darkened through colormap 6.
        const neighbor = if (fuzzoffset[fuzzpos] > 0) y + 1 else y - 1;
        screen[y][x] = r_data.colormaps[6][screen[neighbor][x]];

        fuzzpos = (fuzzpos + 1) % FUZZTABLE;
    }
}

pub fn R_DrawFuzzColumnLow() void {
    // Adjust borders. Low and high.
    if (dc_yl == 0) dc_yl = 1;
    if (dc_yh == viewheight - 1) dc_yh = viewheight - 2;

    // Zero length.
    if (dc_yh - dc_yl < 0) return;

    const screen = &v_video.screens[0];
    // Multiply by 2 for blocky mode
    const x: usize = @intCast(viewwindowx + 2 * dc_x);
    const top: usize = @intCast(viewwindowy + dc_yl);
    const bottom: usize = @intCast(viewwindowy + dc_yh);

    for (top .. bottom + 1) |y| {
        // Copy the pixel one row above or below, darkened through colormap 6.
        const neighbor = if (fuzzoffset[fuzzpos] > 0) y + 1 else y - 1;
        const color = r_data.colormaps[6][screen[neighbor][x]];
        screen[y][x] = color;
        screen[y][x + 1] = color;

        fuzzpos = (fuzzpos + 1) % FUZZTABLE;
    }
}

/// Used to draw player sprites with the green colorramp mapped to others.
/// Could be used with different translation tables, e.g. the lighter colored
/// version of the BaronOfHell, the HellKnight, uses identical sprites, kinda
/// brightened up.
pub fn R_DrawTranslatedColumn() void {
    if (dc_yh - dc_yl < 0) return;

    const screen = &v_video.screens[0];
    const x: usize = @intCast(viewwindowx + dc_x);
    const top: usize = @intCast(viewwindowy + dc_yl);
    const bottom: usize = @intCast(viewwindowy + dc_yh);

    const fracstep = dc_iscale;
    var frac = dc_texturemid +% (dc_yl - r_main.centery) *% fracstep;

    // Here we do an additional index remapping.
    for (screen[top .. bottom + 1]) |*row| {
        // The row can be -1 at the top of a post. The C reads the byte before
        // the post's pixels then, its padding byte, which matches the first
        // pixel.
        const texrow = frac >> FRACBITS;
        const texel = if (texrow >= 0) dc_source[@intCast(texrow)] else (dc_source - @as(usize, @intCast(-texrow)))[0];
        row[x] = dc_colormap[dc_translation[texel]];
        frac +%= fracstep;
    }
}

pub fn R_DrawTranslatedColumnLow() void {
    if (dc_yh - dc_yl < 0) return;

    const screen = &v_video.screens[0];
    // Multiply by 2 for blocky mode
    const x: usize = @intCast(viewwindowx + 2 * dc_x);
    const top: usize = @intCast(viewwindowy + dc_yl);
    const bottom: usize = @intCast(viewwindowy + dc_yh);

    const fracstep = dc_iscale;
    var frac = dc_texturemid +% (dc_yl - r_main.centery) *% fracstep;

    // Here we do an additional index remapping.
    for (screen[top .. bottom + 1]) |*row| {
        // The row can be -1 at the top of a post. The C reads the byte before
        // the post's pixels then, its padding byte, which matches the first
        // pixel.
        const texrow = frac >> FRACBITS;
        const texel = if (texrow >= 0) dc_source[@intCast(texrow)] else (dc_source - @as(usize, @intCast(-texrow)))[0];
        const color = dc_colormap[dc_translation[texel]];
        row[x] = color;
        row[x + 1] = color;
        frac +%= fracstep;
    }
}

/// Creates the translation tables to map the green color ramp to gray, brown,
/// red. Assumes a given structure of the PLAYPAL. Could be read from a lump
/// instead.
pub fn R_InitTranslationTables() void {
    // Players 2-4 wear gray, brown and red: each table maps the 16-color green
    // ramp (0x70-0x7f) to the matching shade of that ramp, and every other
    // color to itself.
    const gray = &translation_tables[0];
    const brown = &translation_tables[1];
    const red = &translation_tables[2];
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
pub fn R_DrawSpan() void {
    var xfrac = ds_xfrac;
    var yfrac = ds_yfrac;

    const row = &v_video.screens[0][@intCast(viewwindowy + ds_y)];
    const left: usize = @intCast(viewwindowx + ds_x1);
    const right: usize = @intCast(viewwindowx + ds_x2);

    for (row[left .. right + 1]) |*px| {
        // Current texture index in u,v.
        const spot: usize = @intCast(((yfrac >> (16 - 6)) & (63 * 64)) + ((xfrac >> 16) & 63));

        // Lookup pixel from flat texture tile, re-index using light/colormap.
        px.* = ds_colormap[ds_source[spot]];

        // Next step in u,v.
        xfrac +%= ds_xstep;
        yfrac +%= ds_ystep;
    }
}

/// Low graphics quality version of R_DrawSpan
pub fn R_DrawSpanLow() void {
    var xfrac = ds_xfrac;
    var yfrac = ds_yfrac;

    const row = &v_video.screens[0][@intCast(viewwindowy + ds_y)];
    // Blocky mode, need to multiply by 2.
    const left: usize = @intCast(viewwindowx + 2 * ds_x1);
    const right: usize = @intCast(viewwindowx + 2 * ds_x2);

    // Vanilla counted steps in the doubled coordinates, drawing each span
    // twice as long and past the view's right edge. Step through the span's
    // half-width columns instead.
    var x = left;
    while (x < right + 1) : (x += 2) {
        const spot: usize = @intCast(((yfrac >> (16 - 6)) & (63 * 64)) + ((xfrac >> 16) & 63));
        // Lowres/blocky mode does it twice, while scale is adjusted appropriately.
        row[x] = ds_colormap[ds_source[spot]];
        row[x + 1] = ds_colormap[ds_source[spot]];

        xfrac +%= ds_xstep;
        yfrac +%= ds_ystep;
    }
}

/// Creates lookup tables that avoid multiplies and other hazzles for getting
/// the framebuffer address of a pixel to draw.
pub fn R_InitBuffer(width: c_int, height: c_int) void {
    // Handle resize, e.g. smaller view windows with border and/or status bar.
    // Same with base row offset.
    viewwindowx = (SCREENWIDTH - width) >> 1;
    viewwindowy = if (width == SCREENWIDTH) 0 else (SCREENHEIGHT - SBARHEIGHT - height) >> 1;
}

/// Fills the back screen with a pattern for variable screen sizes.
/// Also draws a beveled edge.
pub fn R_FillBackScreen() void {
    if (scaledviewwidth == SCREENWIDTH) return;

    const border_name = if (doomstat.gamemode == .Commercial) "GRNROCK" else "FLOOR7_2";
    const flat = w_wad.W_CacheLumpName(*const [64 * 64]u8, border_name, .Cache);
    v_video.V_TileFlat(1, flat, SCREENHEIGHT - SBARHEIGHT);

    // Draw beveled edge.
    const top = w_wad.W_CacheLumpName(*Patch, "brdr_t", .Cache);
    var x: c_int = 0;
    while (x < scaledviewwidth) : (x += 8) {
        v_video.V_DrawPatchSigned(viewwindowx + x, viewwindowy - 8, 1, top);
    }

    const bottom = w_wad.W_CacheLumpName(*Patch, "brdr_b", .Cache);
    x = 0;
    while (x < scaledviewwidth) : (x += 8) {
        v_video.V_DrawPatchSigned(viewwindowx + x, viewwindowy + viewheight, 1, bottom);
    }

    const left = w_wad.W_CacheLumpName(*Patch, "brdr_l", .Cache);
    var y: c_int = 0;
    while (y < viewheight) : (y += 8) {
        v_video.V_DrawPatchSigned(viewwindowx - 8, viewwindowy + y, 1, left);
    }

    const right = w_wad.W_CacheLumpName(*Patch, "brdr_r", .Cache);
    y = 0;
    while (y < viewheight) : (y += 8) {
        v_video.V_DrawPatchSigned(viewwindowx + scaledviewwidth, viewwindowy + y, 1, right);
    }

    v_video.V_DrawPatchSigned(viewwindowx - 8, viewwindowy - 8, 1, w_wad.W_CacheLumpName(*Patch, "brdr_tl", .Cache));
    v_video.V_DrawPatchSigned(viewwindowx + scaledviewwidth, viewwindowy - 8, 1, w_wad.W_CacheLumpName(*Patch, "brdr_tr", .Cache));
    v_video.V_DrawPatchSigned(viewwindowx - 8, viewwindowy + viewheight, 1, w_wad.W_CacheLumpName(*Patch, "brdr_bl", .Cache));
    v_video.V_DrawPatchSigned(viewwindowx + scaledviewwidth, viewwindowy + viewheight, 1, w_wad.W_CacheLumpName(*Patch, "brdr_br", .Cache));
}

/// Copies a rectangle from the back screen (screens[1]) to the screen being
/// drawn (screens[0]).
pub fn R_VideoErase(x: usize, y: usize, w: usize, h: usize) void {
    v_video.V_CopyRect(x, y, 1, w, h, x, y, 0);
}

/// Restores the border around a reduced view from the back screen, which
/// R_FillBackScreen draws, erasing anything drawn over it, e.g. the menu.
pub fn R_DrawViewBorder() void {
    if (scaledviewwidth == SCREENWIDTH) return;

    const top: usize = @intCast(@divTrunc(SCREENHEIGHT - SBARHEIGHT - viewheight, 2));
    const side: usize = @intCast(@divTrunc(SCREENWIDTH - scaledviewwidth, 2));
    const vh: usize = @intCast(viewheight);

    R_VideoErase(0, 0, SCREENWIDTH, top);                  // top
    R_VideoErase(0, top + vh, SCREENWIDTH, top);           // bottom
    R_VideoErase(0, top, side, vh);                        // left
    R_VideoErase(SCREENWIDTH - side, top, side, vh);       // right
}
