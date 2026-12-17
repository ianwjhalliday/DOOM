const m_angle = @import("m_angle.zig");
const m_bbox = @import("m_bbox.zig");
const m_fixed = @import("m_fixed.zig");
const p_mobj = @import("p_mobj.zig");
const p_tick = @import("p_tick.zig");

const angle_t = m_angle.angle_t;
const BBox = m_bbox.BBox;
const fixed_t = m_fixed.fixed_t;
const MObj = p_mobj.MObj;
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
    blockbox: BBox,

    // origin for any sounds played by the sector
    soundorg: Vertex,

    // if == validcount, already checked
    validcount: c_int,

    // linked list of mobjs in sector
    thinglist: ?*MObj,

    // thinker_t for reversable actions
    specialdata: ?*anyopaque, // ?*Thinker,

    lines: []*Line,
};

// References a Sector. Basically, this is a list of LineSegs, indicating
// the visible walls that define (all or some) sides of a convex BSP leaf.
pub const Subsector = struct {
    sector: *Sector,
    segs: []Seg,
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
    //  backside will be null if one sided
    frontside: *Side,
    backside: ?*Side,

    // Neat. Another bounding box, for the extent of the LineDef.
    bbox: BBox,

    // To aid move clipping.
    slopetype: SlopeType,

    // Front and back sector, cached from frontside.sector and backside.sector.
    // backsector is null when there is no back side, whatever ML_TWOSIDED says.
    frontsector: *Sector,
    backsector: ?*Sector,

    // if == validcount, already checked
    validcount: c_int,

    // thinker_t for reversable actions
    specialdata: ?*anyopaque, // ?*Thinker

    pub fn sides(l: *const Line) [2]?*Side {
        return .{ l.frontside, l.backside };
    }
};

pub const Seg = struct {
    v1: *Vertex,
    v2: *Vertex,

    offset: fixed_t,

    angle: angle_t,

    sidedef: *Side,
    linedef: *Line,

    // Sector references. frontsector is sidedef.sector; backsector is the
    // linedef's other side, but only when ML_TWOSIDED is set (null otherwise,
    // even if the line has a back sidedef). Cached rather than derived because
    // the renderer reads them for every visible seg each frame.
    frontsector: *Sector,
    backsector: ?*Sector,
};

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
    bbox: [2]BBox,

    // If NF_SUBSECTOR its a subsector.
    children: [2]c_ushort,
};
