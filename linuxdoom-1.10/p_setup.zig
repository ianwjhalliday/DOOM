pub const c = @import("c");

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
const m_angle = @import("m_angle.zig");
const angle_t = m_angle.angle_t;
const m_bbox = @import("m_bbox.zig");
const BBox = m_bbox.BBox;
const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FixedDiv = m_fixed.FixedDiv;
const FRACBITS = m_fixed.FRACBITS;
const g_game = @import("g_game.zig");
const G_DeathMatchSpawnPlayer = g_game.G_DeathMatchSpawnPlayer;
const i_system = @import("i_system.zig");
const I_Error = i_system.I_Error;
const m_swap = @import("m_swap.zig");
const SHORT = m_swap.SHORT;
const USHORT = m_swap.USHORT;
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



//
// MAP related Lookup tables.
// Store VERTEXES, LINEDEFS, SIDEDEFS, etc.
//
pub var vertexes: []c.vertex_t = undefined;

// TODO: Switch all zig uses to the slices

var segs_slice: []c.seg_t = undefined;
pub export var segs: [*]c.seg_t = undefined;

pub export var numsectors: c_int = undefined;
pub export var sectors: [*]c.sector_t = undefined;
pub var sectors_slice: []c.sector_t = undefined;

export var numsubsectors: c_int = undefined;
pub export var subsectors: [*]c.subsector_t = undefined;
var subsectors_slice: []c.subsector_t = undefined;

pub export var numnodes: c_int = undefined;
pub export var nodes: [*]c.node_t = undefined;
var nodes_slice: []c.node_t = undefined;

export var numlines: c_int = undefined;
pub export var lines: [*]c.line_t = undefined;
pub var lines_slice: []c.line_t = undefined;

export var numsides: c_int = undefined;
pub export var sides: [*]c.side_t = undefined;
pub var sides_slice: []c.side_t = undefined;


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



//
// P_LoadVertexes
//
fn P_LoadVertexes(lump: c_int) void {
    // Determine number of lumps:
    //  total lump length / vertex record length.
    const numvertexes = @divTrunc(W_LumpLength(lump), @sizeOf(MapVertex));

    // Allocate zone memory for buffer.
    vertexes = z_zone.alloc(c.vertex_t, numvertexes, .Level, null);

    // Load data into cache.
    const ml = W_CacheLumpNum([*]MapVertex, lump, .Static);
    defer z_zone.Z_Free(ml);

    // Copy and convert vertex coordinates,
    // internal representation as fixed.
    for (vertexes, 0..) |*li, i| {
        li.*.x = @as(fixed_t, SHORT(ml[i].x)) << FRACBITS;
        li.*.y = @as(fixed_t, SHORT(ml[i].y)) << FRACBITS;
    }
}


//
// P_LoadSegs
//
fn P_LoadSegs(lump: c_int) void {
    const numsegs = @divTrunc(W_LumpLength(lump), @sizeOf(MapSeg));

    segs_slice = z_zone.alloc(c.seg_t, numsegs, .Level, null);
    @memset(segs_slice, std.mem.zeroes(c.seg_t));
    segs = segs_slice.ptr;

    const ml = W_CacheLumpNum([*]MapSeg, lump, .Static);
    defer z_zone.Z_Free(ml);

    for (segs_slice, 0..) |*li, i| {
        li.*.v1 = &vertexes[@intCast(SHORT(ml[i].v1))];
        li.*.v2 = &vertexes[@intCast(SHORT(ml[i].v2))];

        li.*.angle = @as(angle_t, @as(c_ushort, @bitCast(SHORT(ml[i].angle)))) << 16;
        li.*.offset = @as(fixed_t, SHORT(ml[i].offset)) << 16;

        const linedef = SHORT(ml[i].linedef);
        const ldef = &lines_slice[@intCast(linedef)];
        const side = SHORT(ml[i].side);
        li.*.linedef = ldef;
        li.*.sidedef = &sides[@intCast(ldef.sidenum[@intCast(side)])];
        li.*.frontsector = sides[@intCast(ldef.sidenum[@intCast(side)])].sector;

        if (ldef.flags & doomdata.ML_TWOSIDED != 0) {
            li.*.backsector = sides[@intCast(ldef.sidenum[@intCast(side ^ 1)])].sector;
        } else {
            li.*.backsector = 0;
        }
    }
}


//
// P_LoadSubsectors
//
fn P_LoadSubsectors(lump: c_int) void {
    numsubsectors = @intCast(@divTrunc(W_LumpLength(lump), @sizeOf(MapSubSector)));

    subsectors_slice = z_zone.alloc(c.subsector_t, @intCast(numsubsectors), .Level, null);
    @memset(subsectors_slice, std.mem.zeroes(c.subsector_t));
    subsectors = subsectors_slice.ptr;

    const ms = W_CacheLumpNum([*]MapSubSector, lump, .Static);
    defer z_zone.Z_Free(ms);

    for (subsectors_slice, 0..) |*ss, i| {
        ss.numlines = SHORT(ms[i].numsegs);
        ss.firstline = SHORT(ms[i].firstseg);
    }
}


//
// P_LoadSectors
//
fn P_LoadSectors(lump: c_int) void {
    numsectors = @intCast(@divTrunc(W_LumpLength(lump), @sizeOf(MapSector)));

    sectors_slice = z_zone.alloc(c.sector_t, @intCast(numsectors), .Level, null);
    @memset(sectors_slice, std.mem.zeroes(c.sector_t));
    sectors = sectors_slice.ptr;

    const ms = W_CacheLumpNum([*]MapSector, lump, .Static);
    defer z_zone.Z_Free(ms);

    for (sectors_slice, 0..) |*ss, i| {
        ss.floorheight = @as(fixed_t, SHORT(ms[i].floorheight)) << FRACBITS;
        ss.ceilingheight = @as(fixed_t, SHORT(ms[i].ceilingheight)) << FRACBITS;
        ss.floorpic = @intCast(r_data.R_FlatNumForName(&ms[i].floorpic));
        ss.ceilingpic = @intCast(r_data.R_FlatNumForName(&ms[i].ceilingpic));
        ss.lightlevel = SHORT(ms[i].lightlevel);
        ss.special = SHORT(ms[i].special);
        ss.tag = SHORT(ms[i].tag);
        ss.thinglist = null;
    }
}



//
// P_LoadNodes
//
fn P_LoadNodes(lump: c_int) void {
    numnodes = @intCast(@divTrunc(W_LumpLength(lump), @sizeOf(MapNode)));

    nodes_slice = z_zone.alloc(c.node_t, @intCast(numnodes), .Level, null);
    nodes = nodes_slice.ptr;

    const mn = W_CacheLumpNum([*]MapNode, lump, .Static);
    defer z_zone.Z_Free(mn);

    for (nodes_slice, 0..) |*no, i| {
        no.x = @as(fixed_t, SHORT(mn[i].x)) << FRACBITS;
        no.y = @as(fixed_t, SHORT(mn[i].y)) << FRACBITS;
        no.dx = @as(fixed_t, SHORT(mn[i].dx)) << FRACBITS;
        no.dy = @as(fixed_t, SHORT(mn[i].dy)) << FRACBITS;
        for (0..2) |j| {
            no.children[j] = USHORT(mn[i].children[j]);
            for (0..4) |k| {
                no.bbox[j][k] = @as(fixed_t, SHORT(mn[i].bbox[j][k])) << FRACBITS;
            }
        }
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
    numlines = @intCast(@divTrunc(W_LumpLength(lump), @sizeOf(MapLineDef)));
    lines_slice = z_zone.alloc(c.line_t, @intCast(numlines), .Level, null);
    @memset(lines_slice, std.mem.zeroes(c.line_t));
    lines = lines_slice.ptr;

    const mld = W_CacheLumpNum([*]MapLineDef, lump, .Static);
    defer z_zone.Z_Free(mld);

    for (lines_slice, 0..) |*ld, i| {
        ld.*.flags = SHORT(mld[i].flags);
        ld.*.special = SHORT(mld[i].special);
        ld.*.tag = SHORT(mld[i].tag);
        ld.*.v1 = &vertexes[@intCast(SHORT(mld[i].v1))];
        ld.*.v2 = &vertexes[@intCast(SHORT(mld[i].v2))];
        const v1 = ld.*.v1;
        const v2 = ld.*.v2;
        ld.*.dx = v2.*.x -% v1.*.x;
        ld.*.dy = v2.*.y -% v1.*.y;

        if (ld.*.dx == 0) {
            ld.*.slopetype = c.ST_VERTICAL;
        } else if (ld.*.dy == 0) {
            ld.*.slopetype = c.ST_HORIZONTAL;
        } else if (FixedDiv(ld.*.dy, ld.*.dx) > 0) {
            ld.*.slopetype = c.ST_POSITIVE;
        } else {
            ld.*.slopetype = c.ST_NEGATIVE;
        }

        if (v1.*.x < v2.*.x) {
            ld.*.bbox[c.BOXLEFT] = v1.*.x;
            ld.*.bbox[c.BOXRIGHT] = v2.*.x;
        } else {
            ld.*.bbox[c.BOXLEFT] = v2.*.x;
            ld.*.bbox[c.BOXRIGHT] = v1.*.x;
        }

        if (v1.*.y < v2.*.y) {
            ld.*.bbox[c.BOXBOTTOM] = v1.*.y;
            ld.*.bbox[c.BOXTOP] = v2.*.y;
        } else {
            ld.*.bbox[c.BOXBOTTOM] = v2.*.y;
            ld.*.bbox[c.BOXTOP] = v1.*.y;
        }

        ld.*.sidenum[0] = SHORT(mld[i].sidenum[0]);
        ld.*.sidenum[1] = SHORT(mld[i].sidenum[1]);

        ld.*.frontsector = if (ld.*.sidenum[0] != -1)
            sides_slice[@intCast(ld.*.sidenum[0])].sector
        else
            0;

        ld.*.backsector = if (ld.*.sidenum[1] != -1)
            sides_slice[@intCast(ld.*.sidenum[1])].sector
        else
            0;
    }
}


//
// P_LoadSideDefs
//
fn P_LoadSideDefs(lump: c_int) void {
    numsides = @intCast(@divTrunc(W_LumpLength(lump), @sizeOf(MapSideDef)));
    sides_slice = z_zone.alloc(c.side_t, @intCast(numsides), .Level, null);
    @memset(sides_slice, std.mem.zeroes(c.side_t));
    sides = sides_slice.ptr;

    const msd = W_CacheLumpNum([*]MapSideDef, lump, .Static);
    defer z_zone.Z_Free(msd);

    for (sides_slice, 0..) |*sd, i| {
        sd.*.textureoffset = @as(fixed_t, SHORT(msd[i].textureoffset)) << FRACBITS;
        sd.*.rowoffset = @as(fixed_t, SHORT(msd[i].rowoffset)) << FRACBITS;
        sd.*.toptexture = @intCast(r_data.R_TextureNumForName(&msd[i].toptexture));
        sd.*.bottomtexture = @intCast(r_data.R_TextureNumForName(&msd[i].bottomtexture));
        sd.*.midtexture = @intCast(r_data.R_TextureNumForName(&msd[i].midtexture));
        sd.*.sector = &sectors[@intCast(SHORT(msd[i].sector))];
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
    for (subsectors_slice) |*ss| {
        const seg = &segs_slice[@intCast(ss.*.firstline)];
        ss.*.sector = seg.*.sidedef[0].sector;
    }

    // count number of lines in each sector
    var total: usize = 0;
    for (lines_slice) |li| {
        total += 1;
        li.frontsector[0].linecount += 1;

        if (li.backsector != 0 and li.backsector != li.frontsector) {
            total += 1;
            li.backsector[0].linecount += 1;
        }
    }

    // build line tables for each sector
    const linebuffer_slice = z_zone.alloc([*c]c.line_t, total, .Level, null);
    var linebuffer = linebuffer_slice.ptr;

    for (sectors_slice) |*sector| {
        var bbox: BBox = .empty;
        sector.lines = linebuffer;

        var j: usize = 0;
        for (lines_slice) |*li| {
            if (li.frontsector == sector or li.backsector == sector) {
                linebuffer[j] = li;
                j += 1;
                bbox.add(li.v1.*.x, li.v1.*.y);
                bbox.add(li.v2.*.x, li.v2.*.y);
            }
        }
        if (j != sector.*.linecount) {
            I_Error("P_GroupLines: miscounted");
        }
        linebuffer += j;

        // set the degenmobj_t to the middle of the bounding box
        // BUG: BBox.add's else-if can leave top or right at .empty's minInt,
        // so the sum overflows (MAP14, MAP18, MAP22, MAP30) and the sound
        // origin lands far off the map. Wrapping matches vanilla.
        sector.*.soundorg.x = @divTrunc(bbox.right +% bbox.left, 2);
        sector.*.soundorg.y = @divTrunc(bbox.top +% bbox.bottom, 2);

        // adjust bounding box to map blocks
        // top and right can still be minInt here (see above), which overflows
        // when the blockmap origin is positive. No IWAD map does that, but a
        // PWAD could. Vanilla wraps to a large value that @min clamps to the
        // map edge. bottom and left are always set by the first point.
        const blocktop = (bbox.top -% bmaporgy +% c.MAXRADIUS) >> c.MAPBLOCKSHIFT;
        sector.*.blockbox[c.BOXTOP] = @min(blocktop, bmapheight - 1);

        const blockbottom = (bbox.bottom -% bmaporgy -% c.MAXRADIUS) >> c.MAPBLOCKSHIFT;
        sector.*.blockbox[c.BOXBOTTOM] = @max(blockbottom, 0);

        const blockright = (bbox.right -% bmaporgx +% c.MAXRADIUS) >> c.MAPBLOCKSHIFT;
        sector.*.blockbox[c.BOXRIGHT] = @min(blockright, bmapwidth - 1);

        const blockleft = (bbox.left -% bmaporgx -% c.MAXRADIUS) >> c.MAPBLOCKSHIFT;
        sector.*.blockbox[c.BOXLEFT] = @max(blockleft, 0);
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
        player.*.killcount = 0;
        player.*.secretcount = 0;
        player.*.itemcount = 0;
    }

    // Initial height of PointOfView
    // will be set by player think.
    g_game.players[g_game.consoleplayer].viewz = 1;

    // Make sure all sounds are stopped before Z_FreeTags.
    S_Start();

    if (false and d_main.debugfile != null) {
        z_zone.Z_FreeTags(.Level, .Cache);
        z_zone.Z_FileDumpHeap(d_main.debugfile);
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
    P_LoadSubsectors(lumpnum + doomdata.ML_SSECTORS);
    P_LoadNodes(lumpnum + doomdata.ML_NODES);
    P_LoadSegs(lumpnum + doomdata.ML_SEGS);

    rejectmatrix = W_CacheLumpNum([*]u8, lumpnum + doomdata.ML_REJECT, .Level);
    P_GroupLines();

    g_game.bodyqueslot = 0;
    deathmatch_p = &deathmatchstarts;
    P_LoadThings(lumpnum + doomdata.ML_THINGS);

    // if deatchmatch, randomly spawn the active players
    if (g_game.deathmatch != 0) {
        for (&g_game.players, g_game.playeringame, 0..) |*player, ingame, i| {
            if (ingame != 0) {
                player.*.mo = null;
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
