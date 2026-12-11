const std = @import("std");

// A Post is a run of pixels starting at an offset from the top of the Patch.
pub const Post = struct {
    topdelta: u8,
    pixels: []const u8,
};

pub const PostIterator = struct {
    next_post: [*]const u8,

    pub fn next(it: *PostIterator) ?Post {
        const header = it.next_post;
        const topdelta = header[0];
        if (topdelta == 0xff) return null;
        const length = header[1];

        // topdelta, length, pad, pixels, pad
        it.next_post += @as(usize, length) + 4;

        return .{ .topdelta = topdelta, .pixels = header[3..][0..length] };
    }
};

/// A column is a contiguous list of Posts, terminated by Post.topdelta == -1.
pub const Column = struct {
    bytes: [*]const u8,

    pub fn posts(col: Column) PostIterator {
        return .{ .next_post = col.bytes };
    }
};

/// A patch holds one or more columns. Patches are used for sprites and all
/// masked pictures, and we compose textures from the TEXTURE1/2 lists of
/// patches.
pub const Patch = extern struct {
    width: i16, // bounding box size
    height: i16,
    leftoffset: i16, // pixels to the left of origin
    topoffset: i16, // pixels below the origin

    comptime {
        std.debug.assert(@sizeOf(Patch) == 8);
    }

    fn bytes(p: *const Patch) [*]const u8 {
        return @ptrCast(p);
    }

    /// One little-endian offset per column, from the patch start to its posts.
    fn columnOffsets(p: *const Patch) []align(1) const u32 {
        const ofs: [*]align(1) const u32 = @ptrCast(p.bytes() + @sizeOf(Patch));
        return ofs[0..@intCast(std.mem.littleToNative(i16, p.width))];
    }

    pub fn column(p: *const Patch, x: usize) Column {
        const ofs = std.mem.littleToNative(u32, p.columnOffsets()[x]);
        return .{ .bytes = p.bytes() + ofs };
    }
};
