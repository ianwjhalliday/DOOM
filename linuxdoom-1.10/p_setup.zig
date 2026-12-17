const std = @import("std");

const d_main = @import("d_main.zig");
const doomdata = @import("doomdata.zig");
const MapLineDef = doomdata.MapLineDef;
const MapNode = doomdata.MapNode;
const MapSector = doomdata.MapSector;
const MapSeg = doomdata.MapSeg;
const MapSideDef = doomdata.MapSideDef;
const MapSubSector = doomdata.MapSubSector;
const MapThing = doomdata.MapThing;
const MapVertex = doomdata.MapVertex;
const doomdef = @import("doomdef.zig");
const MAXPLAYERS = doomdef.MAXPLAYERS;
const Skill = doomdef.Skill;
const doomstat = @import("doomstat.zig");
const d_info = @import("d_info.zig");
const g_game = @import("g_game.zig");
const G_DeathMatchSpawnPlayer = g_game.G_DeathMatchSpawnPlayer;
const i_system = @import("i_system.zig");
const m_angle = @import("m_angle.zig");
const angle_t = m_angle.angle_t;
const m_bbox = @import("m_bbox.zig");
const BBox = m_bbox.BBox;
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FixedDiv = m_fixed.FixedDiv;
const FRACBITS = m_fixed.FRACBITS;
const FRACUNIT = m_fixed.FRACUNIT;
const I_Error = i_system.I_Error;
const m_swap = @import("m_swap.zig");
const SHORT = m_swap.SHORT;
const USHORT = m_swap.USHORT;
const mapdefs = @import("mapdefs.zig");
const p_mobj = @import("p_mobj.zig");
const MObj = p_mobj.MObj;
const P_SpawnMapThing = p_mobj.P_SpawnMapThing;
const p_spec = @import("p_spec.zig");
const p_switch = @import("p_switch.zig");
const p_tick = @import("p_tick.zig");
const P_InitThinkers = p_tick.P_InitThinkers;
const r_data = @import("r_data.zig");
const r_things = @import("r_things.zig");
const s_sound = @import("s_sound.zig");
const S_Start = s_sound.S_Start;
const w_wad = @import("w_wad.zig");
const W_CacheLumpNum = w_wad.W_CacheLumpNum;
const W_GetNumForName = w_wad.W_GetNumForName;
const W_LumpLength = w_wad.W_LumpLength;
const W_Reload = w_wad.W_Reload;
const z_zone = @import("z_zone.zig");


// mapblocks are used to check movement
// against lines and things
pub const MAPBLOCKUNITS = 128;
pub const MAPBLOCKSIZE = MAPBLOCKUNITS * FRACUNIT;
pub const MAPBLOCKSHIFT = FRACBITS + 7;
pub const MAPBTOFRAC = MAPBLOCKSHIFT - FRACBITS;
// MAXRADIUS is for precalculated sector block boxes. The spider demon is
// larger, but we do not have any moving sectors nearby.
// BUG: Every blockmap search for things pads by MAXRADIUS too: collision
// (P_CheckPosition, P_TeleportMove), the Arch-vile's corpse search and
// P_RadiusAttack. Things are linked into the block holding their center,
// and several monsters are wider than 32 (Spider Mastermind 128,
// Arachnotron 64, Mancubus 48, Cyberdemon 40), so a search near a block
// edge can miss them.
pub const MAXRADIUS = 32 * FRACUNIT;

//
// MAP related Lookup tables.
// Store VERTEXES, LINEDEFS, SIDEDEFS, etc.
//
pub var vertexes: []mapdefs.Vertex = undefined;
pub var segs: []mapdefs.Seg = undefined;
pub var sectors: []mapdefs.Sector = undefined;
pub var subsectors: []mapdefs.Subsector = undefined;
pub var nodes: []mapdefs.Node = undefined;
pub var lines: []mapdefs.Line = undefined;
pub var sides: []mapdefs.Side = undefined;


// BLOCKMAP
// Created from axis aligned bounding box
// of the map, a rectangular array of
// blocks of size ...
// Used to speed up collision detection
// by spatial subdivision in 2D.
//
// Blockmap size.
pub var bmapwidth: c_int = undefined;
pub var bmapheight: c_int = undefined;       // size in mapblocks
pub var blockmap: [*]c_short = undefined;    // int for larger maps
// offsets in blockmap are from here
pub var blockmaplump: [*]c_short = undefined;
// origin of block map
pub var bmaporgx: fixed_t = undefined;
pub var bmaporgy: fixed_t = undefined;
// for thing chains
pub var blocklinks: []?*MObj = undefined;


// REJECT
// For fast sight rejection.
// Speeds up enemy AI by skipping detailed
//  LineOf Sight calculation.
// Without special effect, this could be
//  used as a PVS lookup as well.
//
pub var rejectmatrix: [*]u8 = undefined;


// Maintain single and multi player starting spots.
const MAX_DEATHMATCH_STARTS = 10;

pub var deathmatchstarts: [MAX_DEATHMATCH_STARTS]MapThing = undefined;
pub var deathmatch_p: [*]MapThing = undefined;
pub var playerstarts: [MAXPLAYERS]MapThing = undefined;


/// The index of a sector in sectors.
pub fn sectorIndex(sector: *const mapdefs.Sector) usize {
    return sector - sectors.ptr;
}

//
// P_LoadVertexes
//
fn P_LoadVertexes(lump: c_int) void {
    // Determine number of lumps:
    //  total lump length / vertex record length.
    const numvertexes = @divTrunc(W_LumpLength(lump), @sizeOf(MapVertex));

    // Allocate zone memory for buffer.
    vertexes = z_zone.alloc(mapdefs.Vertex, numvertexes, .Level, null);

    // Load data into cache.
    const ml = W_CacheLumpNum([*]MapVertex, lump, .Static);
    defer z_zone.Z_Free(ml);

    // Copy and convert vertex coordinates,
    // internal representation as fixed.
    for (vertexes, 0..) |*li, i| {
        li.* = .{
            .x = @as(fixed_t, SHORT(ml[i].x)) << FRACBITS,
            .y = @as(fixed_t, SHORT(ml[i].y)) << FRACBITS,
        };
    }
}


//
// P_LoadSegs
//
fn P_LoadSegs(lump: c_int) void {
    const numsegs = @divTrunc(W_LumpLength(lump), @sizeOf(MapSeg));

    segs = z_zone.alloc(mapdefs.Seg, numsegs, .Level, null);

    const ml = W_CacheLumpNum([*]MapSeg, lump, .Static);
    defer z_zone.Z_Free(ml);

    for (segs, 0..) |*li, i| {
        const linedef = SHORT(ml[i].linedef);
        const ldef = &lines[@intCast(linedef)];
        const ldef_sides = ldef.sides();
        const side = SHORT(ml[i].side);

        li.* = .{
            .v1 = &vertexes[@intCast(SHORT(ml[i].v1))],
            .v2 = &vertexes[@intCast(SHORT(ml[i].v2))],
            .offset = @as(fixed_t, SHORT(ml[i].offset)) << 16,
            .angle = @as(angle_t, @as(c_ushort, @bitCast(SHORT(ml[i].angle)))) << 16,
            .linedef = ldef,
            .sidedef = ldef_sides[@intCast(side)].?,
            .frontsector = ldef_sides[@intCast(side)].?.sector,
            .backsector =
                if (ldef.flags & doomdata.ML_TWOSIDED != 0)
                    ldef_sides[@intCast(side ^ 1)].?.sector
                else
                    null,
        };
    }
}


//
// P_LoadSubsectors
//
fn P_LoadSubsectors(lump: c_int) void {
    const numsubsectors = W_LumpLength(lump) / @sizeOf(MapSubSector);
    subsectors = z_zone.alloc(mapdefs.Subsector, numsubsectors, .Level, null);

    const ms = W_CacheLumpNum([*]MapSubSector, lump, .Static);
    defer z_zone.Z_Free(ms);

    for (subsectors, 0..) |*ss, i| {
        const numsegs: usize = @intCast(SHORT(ms[i].numsegs));
        const firstseg: usize = @intCast(SHORT(ms[i].firstseg));
        ss.* = .{
            .sector = undefined, // Filled in by P_GroupLines
            .segs = segs[firstseg..][0..numsegs],
        };
    }
}


//
// P_LoadSectors
//
fn P_LoadSectors(lump: c_int) void {
    const numsectors = W_LumpLength(lump) / @sizeOf(MapSector);
    sectors = z_zone.alloc(mapdefs.Sector, numsectors, .Level, null);

    const ms = W_CacheLumpNum([*]MapSector, lump, .Static);
    defer z_zone.Z_Free(ms);

    for (sectors, 0..) |*ss, i| {
        // undefined values are initialized in P_GroupLines
        ss.* = .{
            .floorheight = @as(fixed_t, SHORT(ms[i].floorheight)) << FRACBITS,
            .ceilingheight = @as(fixed_t, SHORT(ms[i].ceilingheight)) << FRACBITS,
            .floorpic = @intCast(r_data.R_FlatNumForName(&ms[i].floorpic)),
            .ceilingpic = @intCast(r_data.R_FlatNumForName(&ms[i].ceilingpic)),
            .lightlevel = SHORT(ms[i].lightlevel),
            .special = SHORT(ms[i].special),
            .tag = SHORT(ms[i].tag),
            .soundtraversed = 0,
            .soundtarget = null,
            .blockbox = undefined,
            .soundorg = .{ .x = undefined, .y = undefined },
            .validcount = 0,
            .thinglist = null,
            .specialdata = null,
            .lines = undefined,
        };
    }
}



//
// P_LoadNodes
//
fn P_LoadNodes(lump: c_int) void {
    const numnodes = W_LumpLength(lump) / @sizeOf(MapNode);
    nodes = z_zone.alloc(mapdefs.Node, numnodes, .Level, null);

    const mn = W_CacheLumpNum([*]MapNode, lump, .Static);
    defer z_zone.Z_Free(mn);

    for (nodes, 0..) |*no, i| {
        no.* = .{
            .x = @as(fixed_t, SHORT(mn[i].x)) << FRACBITS,
            .y = @as(fixed_t, SHORT(mn[i].y)) << FRACBITS,
            .dx = @as(fixed_t, SHORT(mn[i].dx)) << FRACBITS,
            .dy = @as(fixed_t, SHORT(mn[i].dy)) << FRACBITS,
            .bbox = .{
                .{
                    .top = @as(fixed_t, SHORT(mn[i].bbox[0][0])) << FRACBITS,
                    .bottom = @as(fixed_t, SHORT(mn[i].bbox[0][1])) << FRACBITS,
                    .left = @as(fixed_t, SHORT(mn[i].bbox[0][2])) << FRACBITS,
                    .right = @as(fixed_t, SHORT(mn[i].bbox[0][3])) << FRACBITS,
                },
                .{
                    .top = @as(fixed_t, SHORT(mn[i].bbox[1][0])) << FRACBITS,
                    .bottom = @as(fixed_t, SHORT(mn[i].bbox[1][1])) << FRACBITS,
                    .left = @as(fixed_t, SHORT(mn[i].bbox[1][2])) << FRACBITS,
                    .right = @as(fixed_t, SHORT(mn[i].bbox[1][3])) << FRACBITS,
                },
            },
            .children = .{
                USHORT(mn[i].children[0]),
                USHORT(mn[i].children[1]),
            },
        };
    }
}


//
// P_LoadThings
//
fn P_LoadThings(lump: c_int) void {
    const numthings = @divTrunc(W_LumpLength(lump), @sizeOf(MapThing));
    const mt = W_CacheLumpNum([*]MapThing, lump, .Static);
    defer z_zone.Z_Free(mt);

    for (0..numthings) |i| {
        // Do not spawn cool, new monsters if !commercial
        const spawn = if (doomstat.gamemode != .Commercial)
            switch (mt[i].type) {
                68, // Arachnotron
                64, // Archvile
	        88, // Boss Brain
	        89, // Boss Shooter
	        69, // Hell Knight
	        67, // Mancubus
	        71, // Pain Elemental
	        65, // Former Human Commando
	        66, // Revenant
	        84, // Wolf SS
                => false,
                else => true,
            }
        else true;

        if (!spawn) {
            // TODO: Was this a bug? Comment below sorta suggests it was
            // meant to ignore Doom 2 monsters but spawn everything else.
            break;
        }

        // Do spawn all other stuff.
        mt[i].x = SHORT(mt[i].x);
        mt[i].y = SHORT(mt[i].y);
        mt[i].angle = SHORT(mt[i].angle);
        mt[i].type = SHORT(mt[i].type);
        mt[i].options = SHORT(mt[i].options);

        P_SpawnMapThing(&mt[i]);
    }
}


//
// P_LoadLineDefs
// Also counts secret lines for intermissions.
//
fn P_LoadLineDefs(lump: c_int) void {
    const numlines = W_LumpLength(lump) / @sizeOf(MapLineDef);
    lines = z_zone.alloc(mapdefs.Line, numlines, .Level, null);

    const mld = W_CacheLumpNum([*]MapLineDef, lump, .Static);
    defer z_zone.Z_Free(mld);

    for (lines, 0..) |*ld, i| {
        const v1 = &vertexes[@intCast(SHORT(mld[i].v1))];
        const v2 = &vertexes[@intCast(SHORT(mld[i].v2))];
        const dx = v2.x -% v1.x;
        const dy = v2.y -% v1.y;
        const frontsidenum = SHORT(mld[i].sidenum[0]);
        const backsidenum = SHORT(mld[i].sidenum[1]);
        const frontside = &sides[@intCast(frontsidenum)];
        const backside = if (backsidenum != -1) &sides[@intCast(backsidenum)] else null;

        ld.* = .{
            .v1 = v1,
            .v2 = v2,
            .dx = dx,
            .dy = dy,
            .flags = SHORT(mld[i].flags),
            .special = SHORT(mld[i].special),
            .tag = SHORT(mld[i].tag),
            .frontside = frontside,
            .backside = backside,
            .bbox = .{
                .left = @min(v1.x, v2.x),
                .right = @max(v1.x, v2.x),
                .bottom = @min(v1.y, v2.y),
                .top = @max(v1.y, v2.y),
            },
            .slopetype =
                if (dx == 0)
                    .vertical
                else if (dy == 0)
                    .horizontal
                else if (FixedDiv(dy, dx) > 0)
                    .positive
                else
                    .negative,
            .frontsector = frontside.sector,
            .backsector = if (backside) |bs| bs.sector else null,
            .validcount = 0,
            .specialdata = null,
        };
    }
}


//
// P_LoadSideDefs
//
fn P_LoadSideDefs(lump: c_int) void {
    const numsides = W_LumpLength(lump) / @sizeOf(MapSideDef);
    sides = z_zone.alloc(mapdefs.Side, numsides, .Level, null);

    const msd = W_CacheLumpNum([*]MapSideDef, lump, .Static);
    defer z_zone.Z_Free(msd);

    for (sides, 0..) |*sd, i| {
        sd.* = .{
            .textureoffset = @as(fixed_t, SHORT(msd[i].textureoffset)) << FRACBITS,
            .rowoffset = @as(fixed_t, SHORT(msd[i].rowoffset)) << FRACBITS,
            .toptexture = @intCast(r_data.R_TextureNumForName(&msd[i].toptexture)),
            .bottomtexture = @intCast(r_data.R_TextureNumForName(&msd[i].bottomtexture)),
            .midtexture = @intCast(r_data.R_TextureNumForName(&msd[i].midtexture)),
            .sector = &sectors[@intCast(SHORT(msd[i].sector))],
        };
    }
}


//
// P_LoadBlockMap
//
fn P_LoadBlockMap(lump: c_int) void {
    blockmaplump = W_CacheLumpNum([*]c_short, lump, .Level);
    blockmap = blockmaplump + 4;
    const count = @divTrunc(W_LumpLength(lump), 2);

    for (0..count) |i| {
        blockmaplump[i] = SHORT(blockmaplump[i]);
    }

    bmaporgx = @as(fixed_t, blockmaplump[0]) << FRACBITS;
    bmaporgy = @as(fixed_t, blockmaplump[1]) << FRACBITS;
    bmapwidth = blockmaplump[2];
    bmapheight = blockmaplump[3];

    // clear out mobj chains
    blocklinks = z_zone.alloc(?*MObj, @intCast(bmapwidth * bmapheight), .Level, null);
    @memset(blocklinks, null);
}



//
// P_GroupLines
// Builds sector line lists and subsector sector numbers.
// Finds block bounding boxes for sectors.
//
fn P_GroupLines() void {
    // look up sector number for each subsector
    for (subsectors) |*ss| {
        ss.sector = ss.segs[0].sidedef.sector;
    }

    // count number of lines in each sector
    var total: usize = 0;
    for (lines) |li| {
        total += 1;

        if (li.backsector != null and li.backsector != li.frontsector) {
            total += 1;
        }
    }

    // build line tables for each sector
    const linebuffer = z_zone.alloc(*mapdefs.Line, total, .Level, null);
    var offset: usize = 0;

    for (sectors) |*sector| {
        const sector_lines = linebuffer[offset..];
        var bbox: BBox = .empty;
        var j: usize = 0;
        for (lines) |*li| {
            if (li.frontsector == sector or li.backsector == sector) {
                sector_lines[j] = li;
                j += 1;
                bbox.add(li.v1.x, li.v1.y);
                bbox.add(li.v2.x, li.v2.y);
            }
        }
        sector.lines = sector_lines[0..j];
        offset += j;

        // set the sound origin to the middle of the bounding box
        // BUG: BBox.add's else-if can leave top or right at .empty's minInt,
        // so the sum overflows (MAP14, MAP18, MAP22, MAP30) and the sound
        // origin lands far off the map. Wrapping matches vanilla.
        sector.soundorg.x = @divTrunc(bbox.right +% bbox.left, 2);
        sector.soundorg.y = @divTrunc(bbox.top +% bbox.bottom, 2);

        // adjust bounding box to map blocks
        // top and right can still be minInt here (see above), which overflows
        // when the blockmap origin is positive. No IWAD map does that, but a
        // PWAD could. Vanilla wraps to a large value that @min clamps to the
        // map edge. bottom and left are always set by the first point.
        const blocktop = (bbox.top -% bmaporgy +% MAXRADIUS) >> MAPBLOCKSHIFT;
        const blockbottom = (bbox.bottom -% bmaporgy -% MAXRADIUS) >> MAPBLOCKSHIFT;
        const blockleft = (bbox.left -% bmaporgx -% MAXRADIUS) >> MAPBLOCKSHIFT;
        const blockright = (bbox.right -% bmaporgx +% MAXRADIUS) >> MAPBLOCKSHIFT;
        sector.blockbox = .{
            .top = @min(blocktop, bmapheight - 1),
            .bottom = @max(blockbottom, 0),
            .left = @max(blockleft, 0),
            .right = @min(blockright, bmapwidth - 1),
        };
    }

    if (offset != total) {
        I_Error("P_GroupLines: miscounted", .{});
    }
}



//
// P_SetupLevel
//
pub fn P_SetupLevel(episode: c_int, map: c_int) void {
    g_game.totalkills = 0;
    g_game.totalitems = 0;
    g_game.totalsecret = 0;
    g_game.wminfo.maxfrags = 0;
    g_game.wminfo.partime = 180;
    for (&g_game.players) |*player| {
        player.killcount = 0;
        player.secretcount = 0;
        player.itemcount = 0;
    }

    // Initial height of PointOfView
    // will be set by player think.
    g_game.players[g_game.consoleplayer].viewz = 1;

    // Make sure all sounds are stopped before Z_FreeTags.
    S_Start();

    const dump_heap = false; // vanilla had this branch under #if 0
    if (dump_heap and d_main.debugfile != null) {
        z_zone.Z_FreeTags(.Level, .Cache);
        z_zone.Z_FileDumpHeap(&d_main.debugfile.?.interface);
    } else {
        z_zone.Z_FreeTags(.Level, .PurgeLevel);
    }

    P_InitThinkers();

    // if working with a development map, reload it
    W_Reload();

    // find map name
    var lumpnamebuf: [9]u8 = @splat(0);
    const lumpname = if (doomstat.gamemode == .Commercial)
        std.fmt.bufPrintSentinel(&lumpnamebuf, "map{d:0>2}", .{@as(c_uint, @intCast(map))}, 0) catch unreachable
    else
        std.fmt.bufPrintSentinel(&lumpnamebuf, "e{}m{}", .{episode, map}, 0) catch unreachable;

    const lumpnum = W_GetNumForName(lumpname);

    p_tick.leveltime = 0;

    // note: most of this ordering is important
    P_LoadBlockMap(lumpnum + doomdata.ML_BLOCKMAP);
    P_LoadVertexes(lumpnum + doomdata.ML_VERTEXES);
    P_LoadSectors(lumpnum + doomdata.ML_SECTORS);
    P_LoadSideDefs(lumpnum + doomdata.ML_SIDEDEFS);

    P_LoadLineDefs(lumpnum + doomdata.ML_LINEDEFS);
    P_LoadSegs(lumpnum + doomdata.ML_SEGS);
    P_LoadSubsectors(lumpnum + doomdata.ML_SSECTORS);
    P_LoadNodes(lumpnum + doomdata.ML_NODES);

    rejectmatrix = W_CacheLumpNum([*]u8, lumpnum + doomdata.ML_REJECT, .Level);
    P_GroupLines();

    g_game.bodyqueslot = 0;
    deathmatch_p = &deathmatchstarts;
    P_LoadThings(lumpnum + doomdata.ML_THINGS);

    // if deatchmatch, randomly spawn the active players
    if (g_game.deathmatch) {
        for (&g_game.players, g_game.playeringame, 0..) |*player, ingame, i| {
            if (ingame) {
                player.mo = null;
                G_DeathMatchSpawnPlayer(i);
            }
        }
    }

    // clear special respawning que
    p_mobj.iquehead = 0;
    p_mobj.iquetail = 0;

    // set up world state
    p_spec.P_SpawnSpecials();

    // preload graphics
    if (g_game.precache) {
        r_data.R_PrecacheLevel();
    }

    if (false) {
        const stdout = i_system.stdout();
        stdout.print("free memory: 0x{x}\n", .{z_zone.Z_FreeMemory()}) catch unreachable;
    }
}



//
// P_Init
//
pub fn P_Init() void {
    p_switch.P_InitSwitchList();
    p_spec.P_InitPicAnims();
    r_things.R_InitSprites(d_info.SpriteNum.names());
}
