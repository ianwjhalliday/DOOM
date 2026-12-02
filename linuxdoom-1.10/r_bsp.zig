const c = @import("c");
const std = @import("std");

const doomdata = @import("doomdata.zig");
const NF_SUBSECTOR = doomdata.NF_SUBSECTOR;
const doomdef = @import("doomdef.zig");
const m_angle = @import("m_angle.zig");
const ANG90 = m_angle.ANG90;
const ANG180 = m_angle.ANG180;
const ANGLETOFINESHIFT = m_angle.ANGLETOFINESHIFT;
const angle_t = m_angle.angle_t;
const m_bbox = @import("m_bbox.zig");
const BBox = m_bbox.BBox;
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const p_setup = @import("p_setup.zig");
const r_draw = @import("r_draw.zig");
const r_plane = @import("r_plane.zig");
const r_segs = @import("r_segs.zig");
const Wall = r_segs.Wall;
const r_sky = @import("r_sky.zig");
const r_things = @import("r_things.zig");

const ClipRange = struct {
    first: c_int,
    last: c_int,
};

const MAXSEGS = doomdef.SCREENWIDTH / 2 + 2;
var solidsegs_buf: [MAXSEGS]ClipRange = undefined;
var solidsegs: std.ArrayList(ClipRange) = .initBuffer(&solidsegs_buf);

pub export fn R_ClearClipSegs() void {
    solidsegs.clearRetainingCapacity();
    solidsegs.appendSliceAssumeCapacity(&.{
        .{ .first = -0x7fffffff, .last = -1 },
        .{ .first = r_draw.viewwidth, .last = 0x7fffffff },
    });
}

/// Whether one solid range already covers all of columns first..last.
fn columnsCovered(first: c_int, last: c_int) bool {
    for (solidsegs.items) |r| {
        if (r.last >= last) return r.first <= first;
    }
    unreachable; // the end sentinel's last is past every column
}

/// The covered ranges that overlap or touch columns first..last (adjacent
/// columns count as touching), as solidsegs.items[i..j].
fn touchingRanges(first: c_int, last: c_int) struct { usize, usize } {
    const ranges = solidsegs.items;

    var i: usize = 0;
    while (ranges[i].last < first - 1) i += 1;

    var j = i;
    while (j < ranges.len and ranges[j].first <= last + 1) j += 1;

    return .{ i, j };
}

/// Stores the parts of columns first..last that the touching ranges don't
/// cover, left to right.
fn storeGaps(wall: Wall, first: c_int, last: c_int, touching: []const ClipRange) void {
    var x = first;
    for (touching) |r| {
        if (x < r.first) r_segs.R_StoreWallRange(wall, x, r.first - 1);
        if (r.last >= last) return;
        x = @max(x, r.last + 1);
    }
    r_segs.R_StoreWallRange(wall, x, last);
}

/// A solid wall: draws its visible parts and adds its columns to solidsegs.
fn R_ClipSolidWallSegment(wall: Wall, first: c_int, last: c_int) void {
    const i, const j = touchingRanges(first, last);
    const touching = solidsegs.items[i..j];
    storeGaps(wall, first, last, touching);

    // The wall and every range it touches become one range.
    const merged: ClipRange =
        if (touching.len == 0) .{ .first = first, .last = last } else .{
            .first = @min(first, touching[0].first),
            .last = @max(last, touching[touching.len - 1].last),
        };
    solidsegs.replaceRangeAssumeCapacity(i, j - i, &.{merged});
}

/// A window: draws its visible parts without covering anything.
fn R_ClipPassWallSegment(wall: Wall, first: c_int, last: c_int) void {
    const i, const j = touchingRanges(first, last);
    storeGaps(wall, first, last, solidsegs.items[i..j]);
}

/// Finds the screen columns between the directions from the viewer to two
/// points, given as R_PointToAngle returns them: angle1 the left end, angle2
/// the right end, span apart. Clips to the field of view, and returns the
/// first and last column, or null when none are on screen.
fn screenColumns(angle1: angle_t, angle2: angle_t, span: angle_t) ?struct { c_int, c_int } {
    var left = angle1 -% c.viewangle;
    var right = angle2 -% c.viewangle;
    const fov = 2 *% c.clipangle;

    // Each test is false when the end lies within the view. Otherwise the
    // excess over fov is how far the end lies past that edge.
    const past_left = c.clipangle +% left;
    if (past_left > fov) {
        if (past_left -% fov >= span) return null; // entirely off the left edge
        left = c.clipangle;
    }
    const past_right = c.clipangle -% right;
    if (past_right > fov) {
        if (past_right -% fov >= span) return null; // entirely off the right edge
        right = -%c.clipangle;
    }

    const x1 = c.viewangletox[(left +% ANG90) >> ANGLETOFINESHIFT];
    const x2 = c.viewangletox[(right +% ANG90) >> ANGLETOFINESHIFT];
    if (x1 == x2) return null; // doesn't cross a pixel column
    return .{ x1, x2 - 1 };
}

/// Clips the given segment and adds any visible pieces to the line list.
fn R_AddLine(line: *c.seg_t, front: *c.sector_t) void {
    const angle1 = c.R_PointToAngle(line.v1.*.x, line.v1.*.y);
    const angle2 = c.R_PointToAngle(line.v2.*.x, line.v2.*.y);

    // Back side, facing away from the viewer?
    const span = angle1 -% angle2;
    if (span >= ANG180) return;

    const back_sector: ?*c.sector_t = line.backsector;
    const wall = Wall{ .angle1 = angle1, .front = front, .line = line };
    const first, const last = screenColumns(angle1, angle2, span) orelse return;

    const Clip = enum { pass, solid, skip };
    const clip: Clip = if (back_sector) |back|
        if (back.ceilingheight <= front.floorheight or back.floorheight >= front.ceilingheight)
            .solid // closed door
        else if (back.ceilingheight != front.ceilingheight or back.floorheight != front.floorheight)
            .pass // Window
        else if (back.ceilingpic == front.ceilingpic and back.floorpic == front.floorpic and
            back.lightlevel == front.lightlevel and line.sidedef.*.midtexture == 0)
            .skip // an invisible line, typically for triggers and specials
        else
            .pass // any other two-sided line
    else
        .solid; // single sided line

    switch (clip) {
        .pass => R_ClipPassWallSegment(wall, first, last),
        .solid => R_ClipSolidWallSegment(wall, first, last),
        .skip => {},
    }
}

const Corner = enum { top_left, top_right, bottom_left, bottom_right };

/// The two corners that bound a box as the viewer sees it, left end first, by
/// where the viewer is: [row][column], row above / level with / below the box
/// and column left of / level with / right of it. Null when the viewer is
/// inside the box.
const silhouette_corners = [3][3]?[2]Corner{
    .{ .{ .top_right, .bottom_left }, .{ .top_right, .top_left }, .{ .bottom_right, .top_left } },
    .{ .{ .top_left, .bottom_left }, null, .{ .bottom_right, .top_right } },
    .{ .{ .top_left, .bottom_right }, .{ .bottom_left, .bottom_right }, .{ .bottom_left, .top_right } },
};

fn cornerPoint(box: *const BBox, corner: Corner) struct { fixed_t, fixed_t } {
    return switch (corner) {
        .top_left => .{ box.left, box.top },
        .top_right => .{ box.right, box.top },
        .bottom_left => .{ box.left, box.bottom },
        .bottom_right => .{ box.right, box.bottom },
    };
}

/// Whether any part of a BSP child's bounding box might be visible: false
/// when it's outside the view or behind solid walls already drawn.
fn R_CheckBBox(bspcoord: *const [4]fixed_t) bool {
    const box = BBox.fromArray(bspcoord);
    const row: usize = if (c.viewy >= box.top) 0 else if (c.viewy > box.bottom) 1 else 2;
    const column: usize = if (c.viewx <= box.left) 0 else if (c.viewx < box.right) 1 else 2;

    // Inside the box, so part of it is always visible.
    const corners = silhouette_corners[row][column] orelse return true;
    const x1, const y1 = cornerPoint(box, corners[0]);
    const x2, const y2 = cornerPoint(box, corners[1]);

    const angle1 = c.R_PointToAngle(x1, y1);
    const angle2 = c.R_PointToAngle(x2, y2);
    const span = angle1 -% angle2;

    // The viewer is on the line through one of the box's sides, so the box
    // spans half the view or more: treat it as visible.
    if (span >= ANG180) return true;

    const first, const last = screenColumns(angle1, angle2, span) orelse return false;
    return !columnsCovered(first, last);
}

/// Adds one BSP leaf, a convex subsector, to the frame: picks visplanes for
/// its floor and ceiling, queues its sprites, and clips its segs against
/// the walls already drawn. The BSP walk visits subsectors front to back.
fn R_Subsector(num: c_int) void {
    c.sscount += 1;

    const sub = &p_setup.subsectors_slice[@intCast(num)];
    const front: *c.sector_t = sub.sector;

    // A floor is only visible from above, a ceiling from below. Sky ceilings
    // get a visplane anyway, so the sky fills in above lowered walls.
    r_plane.floorplane =
        if (front.floorheight < c.viewz)
            r_plane.R_FindPlane(front.floorheight, front.floorpic, front.lightlevel)
        else
            null;

    r_plane.ceilingplane =
        if (front.ceilingheight > c.viewz or front.ceilingpic == r_sky.skyflatnum)
            r_plane.R_FindPlane(front.ceilingheight, front.ceilingpic, front.lightlevel)
        else
            null;

    r_things.R_AddSprites(front);

    for (p_setup.segs[@intCast(sub.firstline)..][0..@intCast(sub.numlines)]) |*line| {
        R_AddLine(line, front);
    }
}

/// Renders BSP subtree bspnum front to back: at each node, the half the
/// viewer is in first, then the far half only if its bounding box might
/// still show past the walls already drawn.
pub export fn R_RenderBSPNode(bspnum: c_int) void {
    if (bspnum & NF_SUBSECTOR != 0) {
        // A map with a single subsector has no nodes, so its root is -1.
        R_Subsector(if (bspnum == -1) 0 else bspnum & ~NF_SUBSECTOR);
        return;
    }

    const node = &p_setup.nodes_slice[@intCast(bspnum)];
    const near: usize = @intCast(c.R_PointOnSide(c.viewx, c.viewy, node));
    const far = near ^ 1;

    R_RenderBSPNode(node.children[near]);
    if (R_CheckBBox(&node.bbox[far])) R_RenderBSPNode(node.children[far]);
}
