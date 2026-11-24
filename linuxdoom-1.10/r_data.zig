const c = @import("c");
const std = @import("std");

const i_system = @import("i_system.zig");
const I_Error = i_system.I_Error;
const g_game = @import("g_game.zig");
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FRACBITS = m_fixed.FRACBITS;
const p_setup = @import("p_setup.zig");
const p_tick = @import("p_tick.zig");
const r_sky = @import("r_sky.zig");
const w_wad = @import("w_wad.zig");
const z_zone = @import("z_zone.zig");

/// Where a texture column's pixels are: in a patch lump, or in the
/// texture's composite when more than one patch covers the column.
const Column = union(enum) {
    patch: struct { lump: c_int, offset: u16 }, // column data in a patch lump
    composite: u16, // offset into the texture's composite
};

/// A patch placed in a texture: its top-left corner in texture coordinates,
/// and the patch's lump, resolved from its PNAMES index at load time.
const TexPatch = struct {
    originx: i16,
    originy: i16,
    lump: c_int,
};

/// The texture columns a patch covers, and where each column's data starts
/// in the patch lump.
const PatchColumns = struct {
    lump: [*]const u8,
    column_offsets: []const [4]u8,
    x1: c_int, // texture column of the patch's first column, negative when it starts left of the texture
    start: usize, // first texture column covered
    end: usize, // one past the last

    fn init(patch: *const TexPatch, texture_width: c_int) PatchColumns {
        const lump = w_wad.W_CacheLumpNum([*]const u8, patch.lump, .Cache);
        const width = std.mem.readInt(i16, lump[0..2], .little);
        const x1: c_int = patch.originx;
        const start = @max(x1, 0);
        return .{
            .lump = lump,
            .column_offsets = std.mem.bytesAsSlice([4]u8, lump[8..][0 .. @as(usize, @intCast(width)) * 4]),
            .x1 = x1,
            .start = @intCast(start),
            .end = @intCast(@max(@min(x1 + width, texture_width), start)),
        };
    }

    /// Offset in the patch lump of the patch column at texture column x.
    fn offset(self: PatchColumns, x: usize) u32 {
        const patch_x: usize = @intCast(@as(c_int, @intCast(x)) - self.x1);
        return std.mem.readInt(u32, &self.column_offsets[patch_x], .little);
    }
};

/// A wall texture from TEXTURE1/TEXTURE2, with its column lookup and composite.
const Texture = struct {
    name: [8]u8,
    width: c_int,
    height: c_int,
    patches: []TexPatch,
    columns: []Column,
    width_mask: c_int,
    composite: ?[*]u8 = null,
    composite_size: u32 = 0,
};

var textures: []Texture = undefined;
pub var texture_heights: []fixed_t = &.{};
pub export var textureheight: [*]fixed_t = undefined;
pub var texture_translations: []c_int = &.{};
pub export var texturetranslation: [*]c_int = undefined;

pub export fn R_InitData() void {
    R_InitTextures();
    R_InitFlats();
    R_InitSprites();
    R_InitColormaps();
}

fn cacheLump(name: []const u8) []const u8 {
    const lumpnum = w_wad.W_GetNumForName(name);
    const lumplength = w_wad.W_LumpLength(lumpnum);
    return w_wad.W_CacheLumpNum([*]const u8, lumpnum, .Static)[0..lumplength];
}

fn cacheOptionalLump(name: []const u8) ?[]const u8 {
    if (w_wad.W_CheckNumForName(name) == -1) return null;
    return cacheLump(name);
}

fn loadPatchLookup(allocator: std.mem.Allocator) []const c_int {
    const pnames = cacheLump("PNAMES");
    defer z_zone.free(pnames);

    const count = std.mem.readInt(u32, pnames[0..4], .little);
    const names = std.mem.bytesAsSlice([8]u8, pnames[4..][0 .. count * 8]);

    const lookup = allocator.alloc(c_int, count) catch
        I_Error("R_InitTextures: can't allocate the patch lookup\n");

    for (lookup, names) |*lump, *name| {
        lump.* = w_wad.W_CheckNumForName(name);
    }
    return lookup;
}

/// One maptexture_t entry, with its patches' PNAMES indexes resolved to
/// lump numbers.
fn parseTexture(entry: []const u8, patch_lookup: []const c_int) Texture {
    const name = entry[0..8].*;
    const patch_count = std.mem.readInt(u16, entry[20..22], .little);
    const patches = z_zone.alloc(TexPatch, patch_count, .Static, null);
    const patch_entries = std.mem.bytesAsSlice([10]u8, entry[22..][0 .. patch_count * 10]);

    for (patches, patch_entries) |*patch, patch_entry| {
        const pnames_index = std.mem.readInt(u16, patch_entry[4..6], .little);
        patch.* = .{
            .originx = std.mem.readInt(i16, patch_entry[0..2], .little),
            .originy = std.mem.readInt(i16, patch_entry[2..4], .little),
            .lump = patch_lookup[pnames_index],
        };
        if (patch.lump == -1) {
            I_Error("R_InitTextures: Missing patch in texture %.8s", &name);
        }
    }

    const width = std.mem.readInt(i16, entry[12..14], .little);
    const height = std.mem.readInt(i16, entry[14..16], .little);

    // The largest power of two no wider than the texture. Columns wrap at it,
    // so a texture whose width isn't a power of two tiles at the smaller width.
    var mask_width: c_int = 1;
    while (mask_width * 2 <= width) mask_width <<= 1;

    const columns = z_zone.alloc(Column, @intCast(width), .Static, null);
    @memset(columns, .{ .patch = .{ .lump = 0, .offset = 0 } });

    return .{
        .name = name,
        .width = width,
        .height = height,
        .patches = patches,
        .columns = columns,
        .width_mask = mask_width - 1,
    };
}

fn R_InitTextures() void {
    const patch_lookup = loadPatchLookup(std.heap.c_allocator);
    defer std.heap.c_allocator.free(patch_lookup);

    // Load the map texture definitions from textures.lmp.
    // The data is contained in one or two lumps,
    //  TEXTURE1 for shareware, plus TEXTURE2 for commercial.
    const texture1 = cacheLump("TEXTURE1");
    defer z_zone.free(texture1);
    const texture2 = cacheOptionalLump("TEXTURE2");
    defer if (texture2) |t2| z_zone.free(t2);

    const count = std.mem.readInt(u32, texture1[0..4], .little) +
        if (texture2) |t2| std.mem.readInt(u32, t2[0..4], .little) else 0;

    textures = z_zone.alloc(Texture, count, .Static, null);

    const lumps = [_]?[]const u8{ texture1, texture2 };
    var next: usize = 0;

    // TODO: The extra 9 spare blanks are not filled in by the dots printed in
    // R_InitSprites due to R_InitData printing "\nInit*" before each function.
    // Consider fixing it.

    // A progress bar with room for a dot per 64 textures and per 64 sprites,
    // plus 9 spare, then the cursor moved back to its start so the dots
    // printed while loading fill it in.
    const sprite_count = w_wad.W_GetNumForName("S_END") - 1 - w_wad.W_GetNumForName("S_START");
    const dots = @as(usize, @intCast(@divTrunc(sprite_count + 63, 64))) + (count + 63) / 64;

    const stdout = i_system.stdout();
    stdout.writeByte('[') catch {};
    stdout.splatByteAll(' ', dots + 9) catch {};
    stdout.writeByte(']') catch {};
    stdout.splatByteAll('\x08', dots + 10) catch {};

    for (lumps) |maybe_lump| {
        const lump = maybe_lump orelse continue;
        const n = std.mem.readInt(u32, lump[0..4], .little);
        const directory = std.mem.bytesAsSlice([4]u8, lump[4..][0 .. n * 4]);
        for (directory) |*offset_bytes| {
            if (next % 64 == 0) {
                stdout.print(".", .{}) catch {};
            }

            const offset = std.mem.readInt(u32, offset_bytes, .little);
            textures[next] = parseTexture(lump[offset..], patch_lookup);
            next += 1;
        }
    }

    for (textures, 0..) |*texture, texnum| {
        R_GenerateLookup(texture, texnum);
    }

    // TODO: Use slices directly once texturetranslation and textureheight
    // users are all zig
    texture_translations = z_zone.alloc(c_int, count + 1, .Static, null);
    for (texture_translations, 0..) |*t, i| {
        t.* = @intCast(i);
    }
    texturetranslation = texture_translations.ptr;

    texture_heights = z_zone.alloc(fixed_t, count, .Static, null);
    for (texture_heights, textures) |*h, t| h.* = @as(fixed_t, t.height) << FRACBITS;
    textureheight = texture_heights.ptr;
}

fn R_GenerateLookup(texture: *Texture, texnum: usize) void {
    const patchcount = std.heap.c_allocator.alloc(u8, @intCast(texture.width)) catch {
        I_Error("R_GenerateLookup: can't allocate the patchcount\n");
    };
    defer std.heap.c_allocator.free(patchcount);
    @memset(patchcount, 0);

    for (texture.patches) |*patch| {
        const columns = PatchColumns.init(patch, texture.width);
        for (columns.start..columns.end) |x| {
            patchcount[x] += 1;
            texture.columns[x] = .{ .patch = .{
                .lump = patch.lump,
                .offset = @intCast(columns.offset(x) + 3),
            } };
        }
    }

    for (patchcount, texture.columns) |pc, *col| {
        if (pc == 0) {
            const name = std.mem.sliceTo(&texture.name, 0);
            i_system.stdout().print("R_GenerateLookup: column without a patch ({s})\n", .{name}) catch {};
            // BUG: Returning now leaves the rest of the columns at parseTexture's
            // default, which draws lump 0's bytes. Does not occur with Doom's IWADs.
            return;
        }

        if (pc > 1) {
            // Use the cached block.
            col.* = .{ .composite = @intCast(texture.composite_size) };

            if (texture.composite_size > 0x10000 - texture.height) {
                I_Error("R_GenerateLookup: texture %zu is >64k", texnum);
            }

            texture.composite_size += @intCast(texture.height);
        }
    }
}

pub export var firstflat: c_int = 0;
var numflats: usize = 0;

pub var flat_translations: []c_int = &.{};
pub export var flattranslation: [*]c_int = undefined;

fn R_InitFlats() void {
    firstflat = w_wad.W_GetNumForName("F_START") + 1;
    const lastflat = w_wad.W_GetNumForName("F_END") - 1;
    numflats = @intCast(lastflat - firstflat + 1);

    flat_translations = z_zone.alloc(c_int, numflats + 1, .Static, null);

    for (flat_translations, 0..) |*f, i| f.* = @intCast(i);

    flattranslation = flat_translations.ptr;
}

pub export var firstspritelump: c_int = 0;
pub export var lastspritelump: c_int = 0;

pub export var spritewidth: [*]fixed_t = undefined;
pub export var spriteoffset: [*]fixed_t = undefined;
pub export var spritetopoffset: [*]fixed_t = undefined;

/// Finds the width and hoffset of all sprites in the wad, so the sprite does
/// not need to be cached completely just for having the header info ready
/// during rendering.
fn R_InitSprites() void {
    firstspritelump = w_wad.W_GetNumForName("S_START") + 1;
    lastspritelump = w_wad.W_GetNumForName("S_END") - 1;
    const numspritelumps: usize = @intCast(lastspritelump - firstspritelump + 1);

    const widths = z_zone.alloc(fixed_t, numspritelumps, .Static, null);
    const offsets = z_zone.alloc(fixed_t, numspritelumps, .Static, null);
    const topoffsets = z_zone.alloc(fixed_t, numspritelumps, .Static, null);

    for (widths, offsets, topoffsets, 0..) |*width, *offset, *topoffset, i| {
        if (i % 64 == 0) {
            i_system.stdout().print(".", .{}) catch {};
        }

        const patch = w_wad.W_CacheLumpNum([*]u8, firstspritelump + @as(c_int, @intCast(i)), .Cache);
        width.* = @as(fixed_t, std.mem.readInt(i16, patch[0..2], .little)) << FRACBITS;
        offset.* = @as(fixed_t, std.mem.readInt(i16, patch[4..6], .little)) << FRACBITS;
        topoffset.* = @as(fixed_t, std.mem.readInt(i16, patch[6..8], .little)) << FRACBITS;
    }

    spritewidth = widths.ptr;
    spriteoffset = offsets.ptr;
    spritetopoffset = topoffsets.ptr;
}

/// This could be wider for >8 bit display. Indeed, true color support is
/// possible precalculating 24bpp lightmap/colormap LUT from darkening
/// PLAYPAL to all black. Could even use more than 32 levels.
pub export var colormaps: [*]u8 = undefined;

fn R_InitColormaps() void {
    const lump = w_wad.W_GetNumForName("COLORMAP");
    const length = w_wad.W_LumpLength(lump);
    const tables = z_zone.alloc(u8, length, .Static, null);

    w_wad.W_ReadLump(lump, tables.ptr);
    colormaps = tables.ptr;
}

pub export fn R_GetColumn(texnum: c_int, colnum: c_int) [*]u8 {
    const texture = &textures[@intCast(texnum)];
    const col: usize = @intCast(colnum & texture.width_mask);

    return switch (texture.columns[col]) {
        .patch => |p| w_wad.W_CacheLumpNum([*]u8, p.lump, .Cache)[p.offset..],
        .composite => |ofs| (texture.composite orelse R_GenerateComposite(texture))[ofs..],
    };
}

/// Using the texture definition, the composite texture is created from the
/// patches, and each column is cached.
fn R_GenerateComposite(texture: *Texture) [*]u8 {
    const block = z_zone.alloc(u8, texture.composite_size, .Static, @ptrCast(&texture.composite));

    // Compose the columns together.
    for (texture.patches) |*patch| {
        const columns = PatchColumns.init(patch, texture.width);
        for (columns.start..columns.end) |x| {
            const tex_ofs = switch (texture.columns[x]) {
                .patch => continue,
                .composite => |ofs| ofs,
            };
            R_DrawColumnInCache(
                columns.lump[columns.offset(x)..],
                block[tex_ofs..][0..@intCast(texture.height)],
                patch.originy,
            );
        }
    }

    // Now that the texture has been built in column cache, it is purgeable
    // from zone memory.
    z_zone.Z_ChangeTag(block.ptr, .Cache);
    return block.ptr;
}

/// Patch column layout is a series of posts, each as follows:
/// topdelta: u8, // 0xff (-1) signals the last post in a column
/// length:   u8,
/// padding:  u8,
/// pixels:   [length]u8,
/// padding:  u8,
fn R_DrawColumnInCache(column: [*]const u8, cache: []u8, originy: c_int) void {
    const height: c_int = @intCast(cache.len);

    var post = column;
    while (post[0] != 0xff) : (post += @as(usize, post[1]) + 4) {
        var position = originy + post[0];
        var count: c_int = post[1];

        // BUG: Clipping the top shortens the post but still copies from its
        // first pixel, so a post above the texture's top edge is drawn with
        // its top pixels instead of its bottom ones. Kept from vanilla.
        if (position < 0) {
            count += position;
            position = 0;
        }

        if (position + count > height) {
            count = height - position;
        }

        if (count > 0) {
            const start: usize = @intCast(position);
            const len: usize = @intCast(count);
            @memcpy(cache[start..][0..len], post[3..][0..len]);
        }
    }
}

pub fn R_FlatNumForName(name: []const u8) c_int {
    const i = w_wad.W_CheckNumForName(name);
    if (i == -1) {
        I_Error("R_FlatNumForName: %.*s not found", @as(c_int, @intCast(name.len)), name.ptr);
    }
    return i - firstflat;
}

pub fn R_CheckTextureNumForName(name: []const u8) ?c_int {
    // "NoTexture" marker.
    if (name.len > 0 and name[0] == '-') return 0;

    // Names compare up to 8 bytes or a NUL, ignoring case, as strncasecmp did.
    const wanted = std.mem.sliceTo(name[0..@min(name.len, 8)], 0);
    for (textures, 0..) |*texture, i| {
        if (std.ascii.eqlIgnoreCase(std.mem.sliceTo(&texture.name, 0), wanted)) return @intCast(i);
    }

    return null;
}

pub fn R_TextureNumForName(name: []const u8) c_int {
    return R_CheckTextureNumForName(name) orelse {
        I_Error("R_TextureNumForName: %.*s not found", @as(c_int, @intCast(name.len)), name.ptr);
    };
}

/// Preloads all relevant graphics for the level.
pub fn R_PrecacheLevel() void {
    if (g_game.demoplayback) return;

    // Precache flats
    const flatpresent = std.heap.c_allocator.alloc(bool, numflats) catch {
        I_Error("R_PrecacheLevel: can't allocate the flatpresent list\n");
    };
    defer std.heap.c_allocator.free(flatpresent);
    @memset(flatpresent, false);

    for (p_setup.sectors_slice) |*sector| {
        flatpresent[@intCast(sector.floorpic)] = true;
        flatpresent[@intCast(sector.ceilingpic)] = true;
    }

    for (flatpresent, 0..) |present, i| if (present) {
        const lump = firstflat + @as(c_int, @intCast(i));
        _ = w_wad.W_CacheLumpNum([*]const u8, lump, .Cache);
    };

    // Precache textures.
    const texturepresent = std.heap.c_allocator.alloc(bool, textures.len) catch {
        I_Error("R_PrecacheLevel: can't allocate the texturepresent list\n");
    };
    defer std.heap.c_allocator.free(texturepresent);
    @memset(texturepresent, false);

    for (p_setup.sides_slice) |*side| {
        texturepresent[@intCast(side.toptexture)] = true;
        texturepresent[@intCast(side.midtexture)] = true;
        texturepresent[@intCast(side.bottomtexture)] = true;
    }

    // Sky texture is always present. Note that F_SKY1 is the name used to
    // indicate a sky floor/ceiling as a flat, while the sky texture is stored
    // like a wall texture, with an episode dependent name.
    texturepresent[@intCast(r_sky.skytexture)] = true;

    for (texturepresent, textures) |present, *texture| if (present) {
        for (texture.patches) |*patch| {
            _ = w_wad.W_CacheLumpNum([*]const u8, patch.lump, .Cache);
        }
    };

    // Precache sprites.
    const spritepresent = std.heap.c_allocator.alloc(bool, @intCast(c.numsprites)) catch {
        I_Error("R_PrecacheLevel: can't allocate the spritepresent list\n");
    };
    defer std.heap.c_allocator.free(spritepresent);
    @memset(spritepresent, false);

    var it = p_tick.mobj_thinkers();
    while (it.next()) |th| {
        spritepresent[@intCast(@backingInt(th.sprite))] = true;
    }

    for (spritepresent, c.sprites[0..@intCast(c.numsprites)]) |present, *sprite| if (present) {
        for (sprite.spriteframes[0..@intCast(sprite.numframes)]) |*frame| {
            for (0..8) |k| {
                const lump = firstspritelump + frame.lump[k];
                _ = w_wad.W_CacheLumpNum([*]const u8, lump, .Cache);
            }
        }
    };
}
