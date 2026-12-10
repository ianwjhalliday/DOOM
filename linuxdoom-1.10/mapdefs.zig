const c = @import("c");
const std = @import("std");

const m_angle = @import("m_angle.zig");
const angle_t = m_angle.angle_t;
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const p_mobj = @import("p_mobj.zig");
const MObj = p_mobj.MObj;
const p_tick = @import("p_tick.zig");
const Thinker = p_tick.Thinker;

pub const Vertex = struct {
    x: fixed_t,
    y: fixed_t,
};

pub const Sector = struct {
    floorheight: fixed_t,
    ceilingheight: fixed_t,
    floorpic: c_short,
    ceilingpic: c_short,
    lightlevel: c_short,
    special: c_short,
    tag: c_short,

    // 0 = untraversed, 1,2 = sndlines -1
    soundtraversed: c_int,

    // thing that made a sound (or null)
    soundtarget: ?*MObj,

    // mapblock bounding box for height changes
    blockbox: [4]c_int, // TODO: Move to BBox

    // origin for any sounds played by the sector
    soundorg: Vertex,

    // if == validcount, already checked
    validcount: c_int,

    // linked list of mobjs in sector
    thinglist: ?*MObj,

    // thinker_t for reversable actions
    specialdata: ?*anyopaque, // ?*Thinker,

    linecount: c_int,
    lines: [*]*Line, // TODO: convert to slice and remove linecount field once extern is gone
};

// References a Sector. Basically, this is a list of LineSegs, indicating
// the visible walls that define (all or some) sides of a convex BSP leaf.
pub const Subsector = struct {
    sector: *Sector,
    numlines: c_short,
    firstline: c_short,
};

pub const SlopeType = enum(c_uint) {
    horizontal,
    vertical,
    positive,
    negative,
};

pub const Line = struct {
    // Vertices, from v1 to v2
    v1: *Vertex,
    v2: *Vertex,

    // Precalculated v2 - v1 for side checking.
    dx: fixed_t,
    dy: fixed_t,

    // Animation related.
    flags: c_short,
    special: c_short,
    tag: c_short,

    // Visual appearance: SideDefs.
    //  sidenum[1] will be -1 if one sided
    sidenum: [2]c_short,

    // Neat. Another bounding box, for the extent of the LineDef.
    bbox: [4]fixed_t, // TODO: Use BBox

    // To aid move clipping.
    slopetype: SlopeType,

    // Front and back sector.
    // Note: redundant? Can be retrieved from SideDefs.
    frontsector: *Sector,
    backsector: ?*Sector,

    // if == validcount, already checked
    validcount: c_int,

    // thinker_t for reversable actions
    specialdata: ?*anyopaque, // ?*Thinker
};

// TODO: Name this Seg or LineSeg?
pub const Seg = struct {
    v1: *Vertex,
    v2: *Vertex,

    offset: fixed_t,

    angle: angle_t,

    sidedef: *Side,
    linedef: *Line,

    // Sector references.
    // Could be retrieved from linedef, too.
    // backsector is NULL for one sided lines
    frontsector: *Sector,
    backsector: ?*Sector,
};

// TODO: Name this Side or SideDef?
pub const Side = struct {
    // add this to the calculated texture column
    textureoffset: fixed_t,

    // add this to the calculated texture top
    rowoffset: fixed_t,

    // Texture indices. We do not maintain names here.
    toptexture: c_short,
    bottomtexture: c_short,
    midtexture: c_short,

    // Sector the SideDef is facing.
    sector: *Sector,
};

pub const Node = struct {
    // Partition line.
    x: fixed_t,
    y: fixed_t,
    dx: fixed_t,
    dy: fixed_t,

    // Bounding box for each child.
    bbox: [2][4]fixed_t, // TODO: Switch to [2]BBox

    // If NF_SUBSECTOR its a subsector.
    children: [2]c_ushort,
};
