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
    floorpic: u16,
    ceilingpic: u16,
    lightlevel: i16,
    special: Special,
    tag: i16,

    /// How the latest noise flood (P_NoiseAlert) reached this sector. Only
    /// meaningful while validcount matches r_main.validcount; stale otherwise.
    soundtraversed: SoundTraversal,

    // thing that made a sound (or null)
    soundtarget: ?*MObj,

    // mapblock bounding box for height changes
    blockbox: BBox,

    // origin for any sounds played by the sector
    soundorg: Vertex,

    // if == validcount, already checked
    validcount: u32,

    // linked list of mobjs in sector
    thinglist: ?*MObj,

    // The door, floor, ceiling or plat thinker moving this sector, or null.
    specialdata: ?*Thinker,

    lines: []*Line,

    pub const Special = enum(i16) {
        none = 0,
        flickering_light = 1,
        strobe_fast = 2,
        strobe_slow = 3,
        strobe_fast_death_slime = 4,
        hellslime_damage = 5,
        nukage_damage = 7,
        glowing_light = 8,
        secret = 9,
        door_close_in_30_sec = 10,
        exit_super_damage = 11,
        sync_strobe_slow = 12,
        sync_strobe_fast = 13,
        door_raise_in_5_min = 14,
        super_hellslime_damage = 16,
        fire_flicker = 17,
        _,
    };

    pub const SoundTraversal = enum(u2) {
        /// No noise has reached this sector since the level loaded.
        untraversed,
        /// Reached without crossing a sound_block line.
        open,
        /// Reached by crossing one sound_block line; a second one stops it.
        blocked_once,

        /// True if reaching a sector this way beats how it was already
        /// reached during the current flood, so it must be flooded again.
        pub fn improvesOn(self: SoundTraversal, previous: SoundTraversal) bool {
            return self == .open and previous == .blocked_once;
        }
    };
};

// References a Sector. Basically, this is a list of LineSegs, indicating
// the visible walls that define (all or some) sides of a convex BSP leaf.
pub const Subsector = struct {
    sector: *Sector,
    segs: []Seg,
};

pub const SlopeType = enum {
    horizontal,
    vertical,
    positive,
    negative,
};

// Texture Pegging: If a texture is pegged, the texture will have the end
// exposed to air held constant at the top or bottom of the texture (stairs or
// pulled down things) and will move with a height change of one of the neighbor
// sectors. Unpegged textures allways have the first row of the texture at the
// top pixel of the line for both top and bottom textures (use next to windows).
pub const LineFlags = packed struct(u16) {
    blocking: bool, //        Solid, is an obstacle.
    block_monsters: bool, //  Blocks monsters only.
    two_sided: bool, //       Backside will not be present at all if not two sided.
    dont_peg_top: bool, //    Upper texture unpegged.
    dont_peg_bottom: bool, // Lower texture unpegged.
    secret: bool, //          AutoMap: don't map as two sided: IT'S A SECRET!
    sound_block: bool, //     Sound rendering: don't let sound cross two of these.
    dont_draw: bool, //       AutoMap: don't draw at all.
    mapped: bool, //          AutoMap: set if already seen, thus draw in automap.
    unused: u7,
};

pub const Line = struct {
    // Vertices, from v1 to v2
    v1: *Vertex,
    v2: *Vertex,

    // Precalculated v2 - v1 for side checking.
    dx: fixed_t,
    dy: fixed_t,

    // Behavior: flags, the linedef special, and the tag linking it to sectors.
    flags: LineFlags,
    special: i16,
    tag: i16,

    // Visual appearance: SideDefs.
    //  backside will be null if one sided
    frontside: *Side,
    backside: ?*Side,

    // Neat. Another bounding box, for the extent of the LineDef.
    bbox: BBox,

    // To aid move clipping.
    slopetype: SlopeType,

    // Front and back sector, cached from frontside.sector and backside.sector.
    // backsector is null when there is no back side, whatever `flags.two_sided`
    // says.
    frontsector: *Sector,
    backsector: ?*Sector,

    // if == validcount, already checked
    validcount: u32,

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
    // linedef's other side, but only when `flags.two_sided` is set (null
    // otherwise, even if the line has a back sidedef). Cached rather than
    // derived because the renderer reads them for every visible seg each frame.
    frontsector: *Sector,
    backsector: ?*Sector,
};

pub const Side = struct {
    // add this to the calculated texture column
    textureoffset: fixed_t,

    // add this to the calculated texture top
    rowoffset: fixed_t,

    // Texture indices. We do not maintain names here.
    toptexture: u16,
    bottomtexture: u16,
    midtexture: u16,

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

    children: [2]Child,

    /// A child of a BSP node: another node, or a leaf subsector. Same bit
    /// layout as the WAD's MapNode children.
    pub const Child = packed struct(u16) {
        index: u15,
        kind: enum(u1) { node, subsector },
    };
};
