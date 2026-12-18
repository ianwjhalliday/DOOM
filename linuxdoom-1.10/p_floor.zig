const std = @import("std");

const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FRACUNIT = m_fixed.FRACUNIT;
const mapdefs = @import("mapdefs.zig");
const p_map = @import("p_map.zig");
const p_setup = @import("p_setup.zig");
const p_spec = @import("p_spec.zig");
const p_tick = @import("p_tick.zig");
const r_data = @import("r_data.zig");
const s_sound = @import("s_sound.zig");
const z_zone = @import("z_zone.zig");

pub const FLOORSPEED = FRACUNIT;

pub const FloorType = enum(c_uint) {
    // lower floor to highest surrounding floor
    lowerFloor,

    // lower floor to lowest surrounding floor
    lowerFloorToLowest,

    // lower floor to highest surrounding floor VERY FAST
    turboLower,

    // raise floor to lowest surrounding CEILING
    raiseFloor,

    // raise floor to next highest surrounding floor
    raiseFloorToNearest,

    // raise floor to shortest height texture around it
    raiseToTexture,

    // lower floor to lowest surrounding floor
    //  and change floorpic
    lowerAndChange,

    raiseFloor24,
    raiseFloor24AndChange,
    raiseFloorCrush,

    // raise to next highest floor, turbo-speed
    raiseFloorTurbo,
    donutRaise,
    raiseFloor512,
};

/// extern so `thinker` stays at offset 0, since P_RunThinkers passes the
/// thinker pointer to T_MoveFloor as a *Floor.
pub const Floor = struct {
    thinker: p_tick.Thinker,
    type: FloorType,
    crush: bool,
    sector: *mapdefs.Sector,
    direction: MoveDirection,
    newspecial: mapdefs.Sector.Special,
    texture: u16,
    floordestheight: fixed_t,
    speed: fixed_t,

    pub const thinker_kind = p_tick.kindOf(Floor, T_MoveFloor);
};

pub const StairType = enum(c_uint) {
    build8,     // slowly build by 8
    turbo16,    // quickly build by 16
};

pub const MoveResult = enum(c_int) {
    Ok,
    Crushed,
    PastDest,
};

pub const MovePlane = enum(c_int) {
    Floor,
    Ceiling,
};

pub const MoveDirection = enum(c_int) {
    Down = -1,
    Up = 1,
};

pub fn T_MovePlane(
    sector: *mapdefs.Sector,
    speed: fixed_t,
    dest: fixed_t,
    crush: bool,
    floorOrCeiling: MovePlane,
    direction: MoveDirection,
) MoveResult {
    const height = switch (floorOrCeiling) {
        .Floor => &sector.floorheight,
        .Ceiling => &sector.ceilingheight,
    };
    const lastpos = height.*;

    const pastdest = switch (direction) {
        .Down => lastpos -% speed < dest,
        .Up => lastpos +% speed > dest,
    };

    if (pastdest) {
        height.* = dest;
        if (p_map.P_ChangeSector(sector, crush)) {
            height.* = lastpos;
            _ = p_map.P_ChangeSector(sector, crush);
        }
        return .PastDest;
    }

    height.* = switch (direction) {
        .Down => lastpos -% speed,
        .Up => lastpos +% speed,
    };

    if (!p_map.P_ChangeSector(sector, crush)) return .Ok;

    // Something doesn't fit. A closing plane (floor up, ceiling down) keeps
    // going when crush is set, otherwise the move is undone.
    switch (floorOrCeiling) {
        .Floor => if (direction == .Up and crush) return .Crushed,
        .Ceiling => {
            // vanilla disabled the rising ceiling check with #if 0
            if (direction == .Up) return .Ok;
            if (crush) return .Crushed;
        },
    }

    height.* = lastpos;
    _ = p_map.P_ChangeSector(sector, crush);
    return .Crushed;
}

pub fn T_MoveFloor(floor: *Floor) void {
    const res = T_MovePlane(floor.sector, floor.speed, floor.floordestheight, floor.crush, .Floor, floor.direction);

    if (@mod(p_tick.leveltime, 8) == 0) {
        s_sound.S_StartSound(.ofSector(floor.sector), .stnmov);
    }

    if (res != .PastDest) return;

    floor.sector.specialdata = null;

    if ((floor.direction == .Up and floor.type == .donutRaise) or
        (floor.direction == .Down and floor.type == .lowerAndChange))
    {
        floor.sector.special = floor.newspecial;
        floor.sector.floorpic = floor.texture;
    }

    p_tick.P_RemoveThinker(&floor.thinker);

    s_sound.S_StartSound(.ofSector(floor.sector), .pstop);
}

fn minBottomTextureHeight(sec: *mapdefs.Sector) fixed_t {
    var minsize: fixed_t = std.math.maxInt(fixed_t);
    for (sec.lines) |l| {
        if (!l.flags.two_sided) continue;
        for (l.sides()) |side| {
            // BUG: "-" (no texture) is texture 0, a real placeholder texture, so
            // sides without a lower texture still count with texture 0's height.
            const tex = side.?.bottomtexture;
            minsize = @min(minsize, r_data.texture_heights[tex]);
        }
    }
    return minsize;
}

pub fn EV_DoFloor(line: *mapdefs.Line, floortype: FloorType) bool {
    var secnum: c_int = -1;
    var rtn = false;

    while (true) {
        secnum = p_spec.P_FindSectorFromLineTag(line, secnum);
        if (secnum < 0) break;

        const sec = &p_setup.sectors[@intCast(secnum)];

        // Already moving? If so, keep going...
        if (sec.specialdata != null) continue;

        // new floor thinker
        rtn = true;
        const floor = z_zone.create(Floor, .LevSpec, null);
        sec.specialdata = &floor.thinker;
        floor.thinker = .{ .kind = Floor.thinker_kind };
        floor.type = floortype;
        floor.sector = sec;
        floor.crush = floortype == .raiseFloorCrush;

        p_tick.P_AddThinker(&floor.thinker);

        floor.direction = switch (floortype) {
            .lowerFloor, .lowerFloorToLowest, .turboLower, .lowerAndChange => .Down,
            else => .Up,
        };

        floor.speed = switch (floortype) {
            .turboLower, .raiseFloorTurbo => FLOORSPEED * 4,
            else => FLOORSPEED,
        };

        floor.floordestheight = switch (floortype) {
            .lowerFloor => p_spec.P_FindHighestFloorSurrounding(sec),
            .lowerFloorToLowest, .lowerAndChange => p_spec.P_FindLowestFloorSurrounding(sec),
            .turboLower => dest: {
                const dest = p_spec.P_FindHighestFloorSurrounding(sec);
                break :dest if (dest != sec.floorheight)
                    dest +% 8 * FRACUNIT
                else
                    dest;
            },
            .raiseFloor, .raiseFloorCrush => dest: {
                const dest = @min(p_spec.P_FindLowestCeilingSurrounding(sec), sec.ceilingheight);
                break :dest if (floortype == .raiseFloorCrush)
                    dest -% 8 * FRACUNIT
                else
                    dest;
            },
            .raiseFloorTurbo, .raiseFloorToNearest => p_spec.P_FindNextHighestFloor(sec, sec.floorheight),
            .raiseFloor24, .raiseFloor24AndChange => sec.floorheight +% 24 * FRACUNIT,
            .raiseFloor512 => sec.floorheight +% 512 * FRACUNIT,
            .raiseToTexture => sec.floorheight +% minBottomTextureHeight(sec),
            .donutRaise => unreachable, // EV_DoDonut builds its own floor thinkers
        };

        switch (floortype) {
            .raiseFloor24AndChange => {
                sec.floorpic = line.frontsector.floorpic;
                sec.special = line.frontsector.special;
            },
            .lowerAndChange => {
                floor.texture = sec.floorpic;

                // BUG: The bound should be sec.lines.len, but vanilla reuses
                // one variable for both the sector and its neighbor, so after
                // the first two-sided line the bound is the neighbor's line
                // count. Kept as s.lines.len for demo sync.
                var s: *mapdefs.Sector = sec;
                var i: usize = 0;
                while (i < s.lines.len) : (i += 1) {
                    // .ptr skips the bounds check: when the neighbor has more
                    // lines than sec, vanilla reads past sec's lines into the
                    // next sector's entries in the shared line buffer.
                    const l = sec.lines.ptr[i];

                    if (!l.flags.two_sided) continue;

                    s = if (l.frontsector == sec) l.backsector.? else l.frontsector;
                    if (s.floorheight == floor.floordestheight) {
                        floor.texture = s.floorpic;
                        floor.newspecial = s.special;
                        break;
                    }
                }
            },
            else => {},
        }
    }

    return rtn;
}

pub fn EV_BuildStairs(line: *mapdefs.Line, stairtype: StairType) bool {
    const speed: fixed_t, const stairsize: fixed_t = switch (stairtype) {
        .build8 => .{ FLOORSPEED / 4, 8 * FRACUNIT },
        .turbo16 => .{ FLOORSPEED * 4, 16 * FRACUNIT },
    };

    var secnum: c_int = -1;
    var rtn = false;
    while (true) {
        secnum = p_spec.P_FindSectorFromLineTag(line, secnum);
        if (secnum < 0) break;

        var sec = &p_setup.sectors[@intCast(secnum)];

        // Already moving? If so, keep going...
        if (sec.specialdata != null) continue;

        rtn = true;
        var height = sec.floorheight +% stairsize;
        addStairStep(sec, speed, height);

        const texture = sec.floorpic;

        // Find next sector to raise
        // 1.   Find 2-sided line with same sector side[0]
        // 2.   Other side is the next sector to raise
        while (true) {
            for (sec.lines) |ln| {
                if (!ln.flags.two_sided) continue;
                if (ln.frontsector != sec) continue;

                const next = ln.backsector.?;
                if (next.floorpic != texture) continue;

                height +%= stairsize;

                if (next.specialdata != null) continue;

                sec = next;
                // BUG: P_FindSectorFromLineTag resumes from the last step's
                // sector number, so it skips tagged sectors numbered below it.
                secnum = @intCast(p_setup.sectorIndex(next));
                addStairStep(sec, speed, height);
                break;
            } else break;
        }
    }

    return rtn;
}

fn addStairStep(sec: *mapdefs.Sector, speed: fixed_t, destheight: fixed_t) void {
    const floor = z_zone.create(Floor, .LevSpec, null);
    sec.specialdata = &floor.thinker;
    floor.thinker = .{ .kind = Floor.thinker_kind };
    // Vanilla leaves type and crush uninitialized for stairs. Zone garbage
    // can't match vanilla's anyway, so give them the intended values.
    floor.type = .lowerFloor;
    floor.crush = false;
    floor.direction = .Up;
    floor.sector = sec;
    floor.speed = speed;
    floor.floordestheight = destheight;
    p_tick.P_AddThinker(&floor.thinker);
}
