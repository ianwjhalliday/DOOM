const std = @import("std");

const doomdef = @import("doomdef.zig");
const AmmoType = doomdef.AmmoType;
const Card = doomdef.Card;
const PowerType = doomdef.PowerType;
const WeaponType = doomdef.WeaponType;
const d_info = @import("d_info.zig");
const State = d_info.State;
const StateNum = d_info.StateNum;
const d_player = @import("d_player.zig");
const Player = d_player.Player;
const PSprNum = d_player.PSprNum;
const d_ticcmd = @import("d_ticcmd.zig");
const TicCmd = d_ticcmd.TicCmd;
const g_game = @import("g_game.zig");
const m_fixed = @import("m_fixed.zig");
const FRACBITS = m_fixed.FRACBITS;
const mapdefs = @import("mapdefs.zig");
const Sector = mapdefs.Sector;
const p_ceilng = @import("p_ceilng.zig");
const CeilingDirection = p_ceilng.CeilingDirection;
const p_doors = @import("p_doors.zig");
const p_floor = @import("p_floor.zig");
const p_lights = @import("p_lights.zig");
const p_maputil = @import("p_maputil.zig");
const p_mobj = @import("p_mobj.zig");
const MObj = p_mobj.MObj;
const p_plats = @import("p_plats.zig");
const PlatStatus = p_plats.PlatStatus;
const p_setup = @import("p_setup.zig");
const p_tick = @import("p_tick.zig");
const Thinker = p_tick.Thinker;
const z_zone = @import("z_zone.zig");

const native_endian = @import("builtin").cpu.arch.endian();

/// Vanilla pads to 4 bytes before each struct. The padding is part of the
/// file format; the bytes are copied, so buffer alignment doesn't matter.
fn padding(pos: usize) usize {
    return std.mem.alignForward(usize, pos, 4) - pos;
}

fn padWrite(writer: *std.Io.Writer) !void {
    try writer.splatByteAll(0, padding(writer.end));
}

fn padRead(reader: *std.Io.Reader) !void {
    try reader.discardAll(padding(reader.seek));
}

fn stateIndex(state: *const State) usize {
    return @intCast(@backingInt(state.num()));
}

fn stateFromIndex(index: usize) !*State {
    if (index >= StateNum.count) return error.BadSaveGame;
    return &d_info.states[index];
}

fn sectorFromIndex(index: usize) !*Sector {
    if (index >= p_setup.sectors.len) return error.BadSaveGame;
    return &p_setup.sectors[index];
}

fn playerIndex(player: *const Player) usize {
    return player - &g_game.players[0];
}

fn playerFromIndex(index: usize) !*Player {
    if (index >= g_game.players.len) return error.BadSaveGame;
    return &g_game.players[index];
}

pub fn P_ArchivePlayers(writer: *std.Io.Writer) !void {
    for (g_game.playeringame, &g_game.players) |playeringame, *player| if (playeringame) {
        try padWrite(writer);
        const saved = toSaved(SavedPlayer, player.*);
        try writeSaved(SavedPlayer, writer, saved);
    };
}

pub fn P_UnArchivePlayers(reader: *std.Io.Reader) !void {
    for (g_game.playeringame, &g_game.players) |playeringame, *player| if (playeringame) {
        try padRead(reader);

        const saved = try readSaved(SavedPlayer, reader);
        try fromSaved(Player, player, saved);
    };
}

pub fn P_ArchiveWorld(writer: *std.Io.Writer) !void {
    for (p_setup.sectors) |*sector| {
        // BUG: Heights are saved as whole map units. A sector saved
        // mid-move at a fractional height reloads snapped down a unit.
        try writer.writeInt(c_short, @intCast(sector.floorheight >> FRACBITS), .little);
        try writer.writeInt(c_short, @intCast(sector.ceilingheight >> FRACBITS), .little);
        try writer.writeInt(c_short, sector.floorpic, .little);
        try writer.writeInt(c_short, sector.ceilingpic, .little);
        try writer.writeInt(c_short, sector.lightlevel, .little);
        try writer.writeInt(c_short, sector.special, .little);
        try writer.writeInt(c_short, sector.tag, .little);
    }

    for (p_setup.lines) |*line| {
        try writer.writeInt(c_short, line.flags, .little);
        try writer.writeInt(c_short, line.special, .little);
        try writer.writeInt(c_short, line.tag, .little);

        for (line.sidenum) |sidenum| if (sidenum != -1) {
            const side = &p_setup.sides[@intCast(sidenum)];

            try writer.writeInt(c_short, @intCast(side.textureoffset >> FRACBITS), .little);
            try writer.writeInt(c_short, @intCast(side.rowoffset >> FRACBITS), .little);
            try writer.writeInt(c_short, side.toptexture, .little);
            try writer.writeInt(c_short, side.bottomtexture, .little);
            try writer.writeInt(c_short, side.midtexture, .little);
        };
    }
}

pub fn P_UnArchiveWorld(reader: *std.Io.Reader) !void {
    for (p_setup.sectors) |*sector| {
        sector.floorheight = @as(c_int, try reader.takeInt(c_short, .little)) << FRACBITS;
        sector.ceilingheight = @as(c_int, try reader.takeInt(c_short, .little)) << FRACBITS;
        sector.floorpic = try reader.takeInt(c_short, .little);
        sector.ceilingpic = try reader.takeInt(c_short, .little);
        sector.lightlevel = try reader.takeInt(c_short, .little);
        sector.special = try reader.takeInt(c_short, .little);
        sector.tag = try reader.takeInt(c_short, .little);
        sector.specialdata = null;
        sector.soundtarget = null;
    }

    for (p_setup.lines) |*line| {
        line.flags = try reader.takeInt(c_short, .little);
        line.special = try reader.takeInt(c_short, .little);
        line.tag = try reader.takeInt(c_short, .little);

        for (line.sidenum) |sidenum| if (sidenum != -1) {
            const side = &p_setup.sides[@intCast(sidenum)];

            side.textureoffset = @as(c_int, try reader.takeInt(c_short, .little)) << FRACBITS;
            side.rowoffset = @as(c_int, try reader.takeInt(c_short, .little)) << FRACBITS;
            side.toptexture = try reader.takeInt(c_short, .little);
            side.bottomtexture = try reader.takeInt(c_short, .little);
            side.midtexture = try reader.takeInt(c_short, .little);
        };
    }
}

const ThinkerClass = enum(u8) {
    end,
    mobj,
};

pub fn P_ArchiveThinkers(writer: *std.Io.Writer) !void {
    var it = p_tick.mobj_thinkers();
    while (it.next()) |mo| {
        try writer.writeByte(@backingInt(ThinkerClass.mobj));
        try padWrite(writer);

        const saved = toSaved(SavedMObj, mo.*);
        try writeSaved(SavedMObj, writer, saved);
    }
    try writer.writeByte(@backingInt(ThinkerClass.end));
}

pub fn P_UnArchiveThinkers(reader: *std.Io.Reader) !void {
    // remove all the current thinkers
    var it = p_tick.thinkers();
    while (it.next()) |th| {
        if (th.kind == MObj.thinker_kind and th.state != .removed) {
            p_mobj.P_RemoveMobj(@fieldParentPtr("thinker", th));
        } else {
            // BUG: Vanilla doesn't save fire flickers, so after a load their
            // sectors stay at a fixed light. Keeping the flickers level setup
            // just spawned would fix that. T_FireFlicker calls P_Random,
            // however, so play after a load would then diverge from vanilla's.
            // TODO: Consider fixing fire flicker after save game load in a
            // future version that eliminates or gates compatibility with
            // vanilla. Fix would be to save them to a temporary list and add
            // them back with P_AddThinker after P_InitThinkers below.
            th.kind.destroy(th);
        }
    }
    p_tick.P_InitThinkers();

    // read in saved thinkers
    while (true) {
        const tclass = std.enums.fromInt(ThinkerClass, try reader.takeByte()) orelse return error.BadSaveGame;
        switch (tclass) {
            .end => return, // end of list
            .mobj => {
                try padRead(reader);

                const mo = z_zone.create(MObj, .Level, null);
                const saved = try readSaved(SavedMObj, reader);
                // BUG: Vanilla kept tracer's saved address, so a loaded
                // revenant missile homed on whatever object now occupied that
                // memory. fromSaved loads it as null instead: that memory
                // can't be reproduced.
                try fromSaved(MObj, mo, saved);
                if (mo.player != null) {
                    mo.player.?.mo = mo;
                }
                p_maputil.P_SetThingPosition(mo);
                mo.info = mo.type.info();
                mo.floorz = mo.subsector.sector.floorheight;
                mo.ceilingz = mo.subsector.sector.ceilingheight;
                mo.thinker.kind = MObj.thinker_kind;
                p_tick.P_AddThinker(&mo.thinker);
            },
        }
    }
}

const SpecialKind = struct {
    T: type,
    Saved: type,
    /// Sets sector.specialdata on load (floors and ceilings that move).
    owns_sector: bool,
};

/// Each kind's index is its tag in the file, so this order is the format.
/// BUG: Fire flickers are missing, so they are not saved and a loaded
/// sector stays at the light level it had when saved.
const specials = [_]SpecialKind{
    .{ .T = p_ceilng.Ceiling, .Saved = SavedCeiling, .owns_sector = true },
    .{ .T = p_doors.Door, .Saved = SavedDoor, .owns_sector = true },
    .{ .T = p_floor.Floor, .Saved = SavedFloor, .owns_sector = true },
    .{ .T = p_plats.Plat, .Saved = SavedPlat, .owns_sector = true },
    .{ .T = p_lights.LightFlash, .Saved = SavedLightFlash, .owns_sector = false },
    .{ .T = p_lights.Strobe, .Saved = SavedStrobe, .owns_sector = false },
    .{ .T = p_lights.Glow, .Saved = SavedGlow, .owns_sector = false },
};
const tc_ceiling = 0;
const tc_endspecials = specials.len;

fn archiveSpecial(writer: *std.Io.Writer, comptime tc: u8, th: *p_tick.Thinker) !void {
    try writer.writeByte(tc);
    try padWrite(writer);

    const kind = specials[tc];
    const live: *const kind.T = @fieldParentPtr("thinker", th);
    const saved = toSaved(kind.Saved, live);
    try writeSaved(kind.Saved, writer, saved);
}

fn unarchiveSpecial(reader: *std.Io.Reader, comptime kind: SpecialKind) !*kind.T {
    try padRead(reader);

    const s = z_zone.create(kind.T, .Level, null);
    const saved = try readSaved(kind.Saved, reader);
    try fromSaved(kind.T, s, saved);
    s.thinker.kind = kind.T.thinker_kind;

    return s;
}

pub fn P_ArchiveSpecials(writer: *std.Io.Writer) !void {
    var it = p_tick.thinkers();
    while (it.next()) |th| {
        switch (th.state) {
            .removed => continue,
            // In stasis. Only ceilings are recognized.
            // BUG: Plats in stasis are dropped.
            .stasis => if (th.kind == p_ceilng.Ceiling.thinker_kind)
                try archiveSpecial(writer, tc_ceiling, th),
            .active => inline for (specials, 0..) |kind, tc| {
                if (th.kind == kind.T.thinker_kind) {
                    try archiveSpecial(writer, tc, th);
                    break;
                }
            },
        }
    }
    try writer.writeByte(tc_endspecials);
}

pub fn P_UnArchiveSpecials(reader: *std.Io.Reader) !void {
    while (true) {
        const tc = try reader.takeByte();
        switch (tc) {
            tc_endspecials => return,
            inline 0...specials.len - 1 => |i| {
                const kind = specials[i];
                const s = try unarchiveSpecial(reader, kind);
                if (kind.owns_sector) s.sector.specialdata = s;
                if (kind.T == p_ceilng.Ceiling) p_ceilng.P_AddActiveCeiling(s);
                if (kind.T == p_plats.Plat) p_plats.P_AddActivePlat(s);
                p_tick.P_AddThinker(&s.thinker);
            },
            else => return error.BadSaveGame,
        }
    }
}

/// Vanilla's on-disk size of a saved struct: disk_size where trailing
/// alignment padding isn't written, else its full size.
fn diskSize(comptime S: type) usize {
    return if (@hasDecl(S, "disk_size")) S.disk_size else @sizeOf(S);
}

/// Reads a saved struct. Savegames are little-endian.
fn readSaved(comptime S: type, reader: *std.Io.Reader) !S {
    var saved: S = undefined;
    try reader.readSliceAll(std.mem.asBytes(&saved)[0..diskSize(S)]);
    if (native_endian == .big) std.mem.byteSwap(S, &saved);
    return saved;
}

/// Writes a saved struct, little-endian.
fn writeSaved(comptime S: type, writer: *std.Io.Writer, saved: S) !void {
    var out = saved;
    if (native_endian == .big) std.mem.byteSwap(S, &out);
    try writer.writeAll(std.mem.asBytes(&out)[0..diskSize(S)]);
}

fn toSaved(comptime S: type, live: anytype) S {
    var saved: S = undefined;
    const info = @typeInfo(S).@"struct";
    inline for (info.field_names, info.field_types) |n, t| {
        if (@hasDecl(S, "save_" ++ n)) {
            // Hook for custom conversion logic in the save format struct.
            // Hooks must be pub: @hasDecl only sees public declarations.
            @field(saved, n) = @field(S, "save_" ++ n)(live);
        } else {
            @field(saved, n) = saveValue(t, @field(live, n));
        }
    }
    return saved;
}

fn fromSaved(comptime L: type, live: *L, saved: anytype) !void {
    const S = @TypeOf(saved);
    const info = @typeInfo(S).@"struct";
    inline for (info.field_names) |n| {
        if (@hasDecl(S, "load_" ++ n)) {
            // Hook for custom conversion logic in the save format struct
            // Hooks must be pub: @hasDecl only sees public declarations.
            try @field(S, "load_" ++ n)(live, saved);
        } else {
            @field(live, n) = try loadValue(@FieldType(L, n), @field(saved, n));
        }
    }
}

fn isEnumArray(comptime T: type) bool {
    return @hasDecl(T, "Key") and @hasDecl(T, "Value") and T == std.EnumArray(T.Key, T.Value);
}

fn saveValue(comptime S: type, value: anytype) S {
    const V = @TypeOf(value);
    if (V == S) return value;
    return switch (@typeInfo(V)) {
        .bool => @intFromBool(value),
        .@"enum" => @intCast(@backingInt(value)),
        .int => |i| blk: {
            const s = @typeInfo(S).int;
            if (i.bits != s.bits) @compileError("saved and live integer widths differ for " ++ @typeName(S));
            break :blk @bitCast(value);
        },
        .pointer, .optional => savePointer(value),
        .array => |a| blk: {
            if (a.len != @typeInfo(S).array.len) @compileError("saved and live array lengths differ for " ++ @typeName(S) ++ "; convert this field explicitly");
            var out: S = undefined;
            for (&out, value) |*o, v| o.* = saveValue(@typeInfo(S).array.child, v);
            break :blk out;
        },
        .@"struct" => if (comptime isEnumArray(V))
            saveValue(S, value.values)
        else
            toSaved(S, value),
        else => @compileError("no save conversion from " ++ @typeName(V) ++ " to " ++ @typeName(S)),
    };
}

fn loadValue(comptime L: type, value: anytype) !L {
    const V = @TypeOf(value);
    if (V == L) return value;
    return switch (@typeInfo(L)) {
        .bool => value != 0,
        .@"enum" => std.enums.fromInt(L, value) orelse error.BadSaveGame,
        .int => @bitCast(value),
        .pointer, .optional => try loadPointer(L, value),
        .array => blk: {
            var out: L = undefined;
            for (&out, value) |*o, v| o.* = try loadValue(@typeInfo(L).array.child, v);
            break :blk out;
        },
        .@"struct" => if (comptime isEnumArray(L))
            .{ .values = try loadValue(@FieldType(L, "values"), value) }
        else blk: {
            var out: L = undefined;
            try fromSaved(L, &out, value);
            break :blk out;
        },
        else => @compileError("no load conversion from " ++ @typeName(V) ++ " to " ++ @typeName(L)),
    };
}

/// How vanilla saves a pointer: an index for states, sectors and players,
/// otherwise the raw address, which loading ignores. Writes 0 for those.
fn savePointer(p: anytype) u32 {
    const ptr = if (@typeInfo(@TypeOf(p)) == .optional) (p orelse return 0) else p;
    return switch (std.meta.Child(@TypeOf(ptr))) {
        State => @intCast(stateIndex(ptr)),
        Sector => @intCast(p_setup.sectorIndex(ptr)),
        Player => @intCast(playerIndex(ptr) + 1), // 0 means no player
        else => 0,
    };
}

fn loadPointer(P: type, i: u32) !P {
    const is_optional = @typeInfo(P) == .optional;

    // Note zeros are handled distinctly for each type:
    // - Players are stored as index + 1, so 0 is no player.
    // - A null psprite state is stored as 0, the same as S_NULL, which a
    //   psprite never holds.
    // - Specials always have a sector; 0 is sector 0.
    //
    // Vanilla saved the rest as raw addresses. Optional ones load as null;
    // the caller rebuilds the rest: links, subsector, info.
    const Ptr = if (is_optional) @typeInfo(P).optional.child else P;
    return switch (std.meta.Child(Ptr)) {
        Player => if (i == 0) null else try playerFromIndex(i - 1),
        State => if (is_optional and i == 0) null else try stateFromIndex(i),
        Sector => try sectorFromIndex(i),
        else => if (is_optional) null else undefined,
    };
}

/// mobj_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedMObj = extern struct {
    thinker: SavedThinker,
    x: i32,
    y: i32,
    z: i32,
    snext: u32,
    sprev: u32,
    angle: u32,
    sprite: i32,
    frame: i32,
    bnext: u32,
    bprev: u32,
    subsector: u32,
    floorz: i32,
    ceilingz: i32,
    radius: i32,
    height: i32,
    momx: i32,
    momy: i32,
    momz: i32,
    validcount: i32,
    type: i32,
    info: u32,
    tics: i32,
    state: u32,
    flags: i32,
    health: i32,
    movedir: i32,
    movecount: i32,
    target: u32,
    reactiontime: i32,
    threshold: i32,
    player: u32,
    lastlook: i32,
    spawnpoint: SavedMapThing,
    // DOS packed mobj_t: no padding after the 10-byte spawnpoint.
    tracer: u32 align(2),

    /// The on-disk size. @sizeOf rounds up to 156 for the struct's alignment.
    pub const disk_size = 154;
};

const SavedThinker = extern struct {
    prev: u32,
    next: u32,
    function: u32,

    /// Vanilla wrote the thinker function's address. Only whether it's null
    /// survives a load: a null function marks a ceiling in stasis.
    pub fn save_function(live: Thinker) u32 {
        return @intFromBool(live.state != .stasis);
    }

    /// Sets the state from the saved function: 0 was a ceiling in stasis. The
    /// caller sets the kind.
    pub fn load_function(live: *Thinker, saved: SavedThinker) !void {
        live.kind = undefined;
        live.state = if (saved.function == 0) .stasis else .active;
    }
};

const SavedMapThing = extern struct {
    x: i16,
    y: i16,
    angle: i16,
    type: i16,
    options: i16,
};

/// player_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedPlayer = extern struct {
    // Vanilla's array sizes and enum marker values. These are part of the
    // file format, so they don't follow the live code's enum counts.
    const NUMPOWERS = 6;
    const NUMCARDS = 6;
    const NUMWEAPONS = 9;
    const wp_nochange = 10;
    const NUMAMMO = 4;
    const MAXPLAYERS = 4;
    const NUMPSPRITES = 2;

    mo: u32,
    playerstate: i32,
    cmd: SavedTicCmd,
    viewz: i32,
    viewheight: i32,
    deltaviewheight: i32,
    bob: i32,
    health: i32,
    armorpoints: i32,
    armortype: i32,
    powers: [NUMPOWERS]i32,
    cards: [NUMCARDS]i32,
    backpack: i32,
    frags: [MAXPLAYERS]i32,
    readyweapon: i32,
    pendingweapon: i32,
    weaponowned: [NUMWEAPONS]i32,
    ammo: [NUMAMMO]i32,
    maxammo: [NUMAMMO]i32,
    attackdown: i32,
    usedown: i32,
    cheats: i32,
    refire: i32,
    killcount: i32,
    itemcount: i32,
    secretcount: i32,
    message: u32,
    damagecount: i32,
    bonuscount: i32,
    attacker: u32,
    extralight: i32,
    fixedcolormap: i32,
    colormap: i32,
    psprites: [NUMPSPRITES]SavedPspDef,
    didsecret: i32,

    pub fn save_pendingweapon(live: Player) i32 {
        return saveValue(i32, live.pendingweapon orelse return wp_nochange);
    }

    pub fn load_pendingweapon(live: *Player, saved: SavedPlayer) !void {
        live.pendingweapon = if (saved.pendingweapon == wp_nochange)
            null
        else
            try loadValue(WeaponType, saved.pendingweapon);
    }
};

pub const SavedTicCmd = extern struct {
    forwardmove: i8,
    sidemove: i8,
    angleturn: i16,
    consistancy: i16,
    chatchar: u8,
    buttons: u8,

    pub fn save_buttons(live: TicCmd) u8 {
        return live.buttons.raw;
    }

    pub fn load_buttons(live: *TicCmd, saved: SavedTicCmd) !void {
        live.buttons.raw = saved.buttons;
    }
};

/// pspdef_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedPspDef = extern struct {
    state: u32,
    tics: i32,
    sx: i32,
    sy: i32,
};

/// lightflash_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedLightFlash = extern struct {
    thinker: SavedThinker,
    sector: u32,
    count: i32,
    maxlight: i32,
    minlight: i32,
    maxtime: i32,
    mintime: i32,
};

/// strobe_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedStrobe = extern struct {
    thinker: SavedThinker,
    sector: u32,
    count: i32,
    minlight: i32,
    maxlight: i32,
    darktime: i32,
    brighttime: i32,
};

/// glow_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedGlow = extern struct {
    thinker: SavedThinker,
    sector: u32,
    minlight: i32,
    maxlight: i32,
    direction: i32,
};

/// plat_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedPlat = extern struct {
    thinker: SavedThinker,
    sector: u32,
    speed: i32,
    low: i32,
    high: i32,
    wait: i32,
    count: i32,
    status: i32,
    oldstatus: i32,
    crush: i32,
    tag: i32,
    type: i32,

    /// Vanilla never initializes oldstatus; only EV_StopPlat sets it. Outside
    /// stasis it's leftover heap bytes and unused, so anything goes. In stasis
    /// it must be real.
    pub fn load_oldstatus(live: anytype, saved: anytype) !void {
        live.oldstatus = std.enums.fromInt(PlatStatus, @as(c_uint, @bitCast(saved.oldstatus))) orelse
            if (live.status == .InStasis) return error.BadSaveGame else live.status;
    }
};

/// vldoor_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedDoor = extern struct {
    thinker: SavedThinker,
    type: i32,
    sector: u32,
    topheight: i32,
    speed: i32,
    direction: i32,
    topwait: i32,
    topcountdown: i32,
};

/// ceiling_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedCeiling = extern struct {
    thinker: SavedThinker,
    type: i32,
    sector: u32,
    bottomheight: i32,
    topheight: i32,
    speed: i32,
    crush: i32,
    direction: i32,
    tag: i32,
    olddirection: i32,

    /// Vanilla never initializes olddirection; only EV_CeilingCrushStop sets
    /// it. Outside stasis it's leftover heap bytes and unused, so anything
    /// goes. In stasis it must be real.
    pub fn load_olddirection(live: anytype, saved: anytype) !void {
        live.olddirection = std.enums.fromInt(CeilingDirection, saved.olddirection) orelse
            if (live.direction == .InStasis) return error.BadSaveGame else live.direction;
    }
};

/// floormove_t as vanilla's 32-bit build laid it out, the savegame format.
const SavedFloor = extern struct {
    thinker: SavedThinker,
    type: i32,
    crush: i32,
    sector: u32,
    direction: i32,
    newspecial: i32,
    texture: i16,
    // DOS packed floormove_t: no padding after texture.
    floordestheight: i32 align(2),
    speed: i32 align(2),

    pub const disk_size = 42;
};

/// Asserts the enum's members have the values vanilla's C enum gave them,
/// which savegames store.
fn assertVanillaOrder(comptime E: type, comptime names: []const []const u8) void {
    std.debug.assert(names.len == @typeInfo(E).@"enum".field_names.len);
    for (names, 0..) |name, i| std.debug.assert(@backingInt(@field(E, name)) == i);
}

comptime {
    std.debug.assert(@sizeOf(SavedMObj) == 156);
    std.debug.assert(@offsetOf(SavedMObj, "tracer") + 4 == SavedMObj.disk_size);
    std.debug.assert(@sizeOf(SavedPlayer) == 280);
    std.debug.assert(@sizeOf(SavedPspDef) == 16);
    std.debug.assert(@sizeOf(SavedTicCmd) == 8);
    std.debug.assert(@sizeOf(SavedMapThing) == 10);
    std.debug.assert(@sizeOf(SavedThinker) == 12);
    std.debug.assert(@sizeOf(SavedCeiling) == 48);
    std.debug.assert(@sizeOf(SavedDoor) == 40);
    std.debug.assert(@sizeOf(SavedFloor) == 44);
    std.debug.assert(@offsetOf(SavedFloor, "speed") + 4 == SavedFloor.disk_size);
    std.debug.assert(@sizeOf(SavedPlat) == 56);
    std.debug.assert(@sizeOf(SavedLightFlash) == 36);
    std.debug.assert(@sizeOf(SavedStrobe) == 36);
    std.debug.assert(@sizeOf(SavedGlow) == 28);

    // saveValue and loadValue write enums as their values and copy EnumArrays
    // slot for slot, so these enums must keep vanilla's member order. To
    // reorder one, convert its fields with save_ and load_ hooks.
    assertVanillaOrder(AmmoType, &.{ "Clip", "Shell", "Cell", "Missile" });
    assertVanillaOrder(Card, &.{ "BlueCard", "YellowCard", "RedCard", "BlueSkull", "YellowSkull", "RedSkull" });
    assertVanillaOrder(PowerType, &.{ "Invulnerability", "Strength", "Invisibility", "IronFeet", "AllMap", "Infrared" });
    assertVanillaOrder(PSprNum, &.{ "Weapon", "Flash" });
    assertVanillaOrder(WeaponType, &.{ "Fist", "Pistol", "Shotgun", "Chaingun", "Missile", "Plasma", "Bfg", "Chainsaw", "SuperShotgun" });
}
