const c = @import("c");
const std = @import("std");

const i_sound = @import("i_sound.zig");

const i_system = @import("i_system.zig");

const doomstat = @import("doomstat.zig");

const g_game = @import("g_game.zig");

const I_Error = @import("i_system.zig").I_Error;

const m_angle = @import("m_angle.zig");
const ANGLETOFINESHIFT = m_angle.ANGLETOFINESHIFT;

const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FixedAbs = m_fixed.FixedAbs;
const FixedMul = m_fixed.FixedMul;
const FRACBITS = m_fixed.FRACBITS;

const M_Random = @import("m_random.zig").M_Random;

const mapdefs = @import("mapdefs.zig");

const p_mobj = @import("p_mobj.zig");
const MObj = p_mobj.MObj;

const r_main = @import("r_main.zig");

const sounds = @import("sounds.zig");
const SfxInfo = sounds.SfxInfo;
const MusicInfo = sounds.MusicInfo;
const Sfx = sounds.Sfx;
const Music = sounds.Music;

const w_wad = @import("w_wad.zig");
const W_CacheLumpNum = w_wad.W_CacheLumpNum;
const W_GetNumForNameFmt = w_wad.W_GetNumForNameFmt;

const z_zone = @import("z_zone.zig");

// when to clip out sounds
// Does not fit the large outdoor areas.
const S_CLIPPING_DIST = 1200 * 0x10000;

// Distance tp origin when sounds should be maxed out.
// This should relate to movement clipping resolution
// (see BLOCKMAP handling).
// Originally: (200*0x10000).
const S_CLOSE_DIST = 160 * 0x10000;


const S_ATTENUATOR = (S_CLIPPING_DIST - S_CLOSE_DIST) >> FRACBITS;

// Adjustable by menu.
const NORM_PITCH = 128;
const NORM_PRIORITY = 64;
const NORM_SEP = 128;

const S_STEREO_SWING = 96 * 0x10000;


/// Sound can originate from either a map object or a sector
const Origin = union(enum) {
    mobj: *MObj,
    sector: *mapdefs.Sector,

    pub fn ofMObj(mo: ?*MObj) ?Origin { return .{ .mobj = mo orelse return null }; }
    pub fn ofSector(sec: ?*mapdefs.Sector) ?Origin { return .{ .sector = sec orelse return null }; }

    fn pos(o: Origin) struct { fixed_t, fixed_t } {
        return switch (o) {
            .mobj => |mo| .{ mo.x, mo.y },
            .sector => |s| .{ s.soundorg.x, s.soundorg.y },
        };
    }
    fn eql(a: ?Origin, b: ?Origin) bool { return std.meta.eql(a, b); }
    fn eqlMObj(a: Origin, b: ?*MObj) bool { return a == .mobj and a.mobj == b; }
};


const Channel = struct {
    sfxinfo: ?*SfxInfo = null,
    origin: ?Origin = null,
    handle: c_int = 0,
};


// the set of channels available
var channels: []Channel = undefined;

// Maximum volume of a sound effect.
// Internal default is max out of 0-15.
pub var snd_SfxVolume: c_int = 15;

// Maximum volume of music. Useless so far.
pub var snd_MusicVolume: c_int = 15;



// whether songs are mus_paused
var mus_paused = false;

// music currently being played
var mus_playing: ?*MusicInfo = null;

// following is set
//  by the defaults code in M_misc:
// number of channels available
pub var num_channels: c_int = undefined;



//
// Initializes sound stuff, including volume
// Sets channels, SFX and music volume,
//  allocates channel buffer.
//
pub fn S_Init(sfxVolume: c_int, musicVolume: c_int) void {
    const stderr = i_system.stderr();
    stderr.print("S_Init: default sfx volume {}\n", .{sfxVolume}) catch {};

    S_SetSfxVolume(sfxVolume);
    S_SetMusicVolume(musicVolume);

    // Allocating the internal channels for mixing
    // (the maximum numer of sounds rendered
    // simultaneously) within zone memory.
    channels = z_zone.alloc(Channel, @intCast(num_channels), .Static, null);

    // Free all channels for use
    @memset(channels, .{});

    // no sounds are playing, and they are not mus_paused
    mus_paused = false;
}



//
// Per level startup code.
// Kills playing sounds at start of level,
//  determines music if any, changes music.
//
pub fn S_Start() void {
    // kill all playing sounds at start of level
    //  (trust me - a good idea)
    for (channels) |*ch| S_StopChannel(ch);

    // start new music for the level
    mus_paused = false;

    const music =
        if (doomstat.gamemode == .Commercial)
            Music.runnin.offset(g_game.gamemap - 1)
        else if (g_game.gameepisode < 4)
            Music.e1m1.offset((g_game.gameepisode-1)*9 + g_game.gamemap-1)
        else switch (g_game.gamemap - 1) {
            // Song - Who? - Where?
            0 => Music.e3m4,    // American     e4m1
            1 => Music.e3m2,    // Romero       e4m2
            2 => Music.e3m3,    // Shawn        e4m3
            3 => Music.e1m5,    // American     e4m4
            4 => Music.e2m7,    // Tim  e4m5
            5 => Music.e2m4,    // Romero       e4m6
            6 => Music.e2m6,    // J.Anderson   e4m7 CHIRON.WAD
            7 => Music.e2m5,    // Shawn        e4m8
            8 => Music.e1m9,    // Tim          e4m9
            else => unreachable,
        };

    S_ChangeMusic(music, true);
}



pub fn S_StartSound(opt_origin: ?Origin, sfx: Sfx) void {
    if (sfx == .None or sfx == .NUMSFX) {
        I_Error("Bad sfx #: %d", @as(c_int, @backingInt(sfx)));
    }

    const sfx_info = sfx.info();

    // Initialize sound parameters
    var pitch: c_int = NORM_PITCH;
    var priority: c_int = NORM_PRIORITY;
    var volume = snd_SfxVolume;

    if (sfx_info.link != null) {
        pitch = sfx_info.pitch;
        priority = sfx_info.priority;
        volume += sfx_info.volume;

        if (volume < 1) return;

        volume = @min(volume, snd_SfxVolume);
    }


    // Check to see if it is audible,
    //  and if not, modify the params
    var sep: c_int = NORM_SEP;

    const listener = g_game.players[g_game.consoleplayer].mo;
    if (opt_origin) |origin| if (!origin.eqlMObj(listener)) {
        volume, sep = S_AdjustSoundParams(listener.?, origin);
        if (volume < 1) return; // inaudible

        const sx, const sy = origin.pos();
        if (sx == listener.?.x and sy == listener.?.y) {
            sep = NORM_SEP;
        }
    };

    // hacks to vary the sfx pitches
    const spread: c_int = switch (sfx) {
        .sawup, .sawidl, .sawful, .sawhit => 8,
        .itemup, .tink => 0,
        else => 16,
    };
    if (spread != 0) pitch = std.math.clamp(pitch + spread - @mod(M_Random(), 2 * spread), 0, 255);

    // kill old sound
    S_StopSound(opt_origin);

    // try to find a channel and give up if none found
    const ch = S_getChannel(opt_origin, sfx_info) orelse return;

    // get lumpnum if necessary
    if (sfx_info.lumpnum < 0) {
        sfx_info.lumpnum = i_sound.I_GetSfxLumpNum(sfx_info);
    }

    // cache data if necessary
    if (sfx_info.data == null) {
        sfx_info.data = W_CacheLumpNum([*]u8, sfx_info.lumpnum, .Music);
    }

    // increase the usefulness
    sfx_info.usefulness = @max(sfx_info.usefulness + 1, 1);

    // Assigns the handle to one of the channels in the
    //  mix/output buffer.
    ch.handle = i_sound.I_StartSound(sfx_info, volume, sep, pitch, priority);
}


pub fn S_StopSound(origin: ?Origin) void {
    for (channels) |*ch| {
        if (ch.sfxinfo != null and Origin.eql(ch.origin, origin)) {
            S_StopChannel(ch);
            break;
        }
    }
}



//
// Stop and resume music, during game PAUSE.
//
pub fn S_PauseSound() void {
    if (mus_playing) |mus| if (!mus_paused) {
        i_sound.I_PauseSong(mus.handle);
        mus_paused = true;
    };
}

pub fn S_ResumeSound() void {
    if (mus_playing) |mus| if (mus_paused) {
        i_sound.I_ResumeSong(mus.handle);
        mus_paused = false;
    };
}


//
// Updates music & sounds
//
pub fn S_UpdateSounds(listener: ?*MObj) void {
    for (channels) |*ch| {
        if (ch.sfxinfo == null) continue;

        if (!i_sound.I_SoundIsPlaying(ch.handle)) {
            // if channel is allocated but sound has stopped, free it
            S_StopChannel(ch);
            continue;
        }

        // check non-local sounds for distance clipping
        //  or modify their params
        if (ch.origin) |origin| if (!origin.eqlMObj(listener)) {
            const volume, const sep = S_AdjustSoundParams(listener.?, origin);

            if (volume < 1) {
                // inaudible
                S_StopChannel(ch);
            } else {
                i_sound.I_UpdateSoundParams(ch.handle, volume, sep, NORM_PITCH);
            }
        };
    }
}


pub fn S_SetMusicVolume(volume: c_int) void {
    if (volume < 0 or volume > 127) {
        I_Error("Attempt to set music volume at %d", volume);
    }

    i_sound.I_SetMusicVolume(volume);
    snd_MusicVolume = volume;
}



pub fn S_SetSfxVolume(volume: c_int) void {
    if (volume < 0 or volume > 127) {
        I_Error("Attempt to set sfx volume at %d", volume);
    }

    snd_SfxVolume = volume;
}

//
// Starts some music with the music id found in sounds.zig.
//
pub fn S_StartMusic(music: Music) void {
    S_ChangeMusic(music, false);
}

pub fn S_ChangeMusic(music: Music, looping: bool) void {
    const info = music.info();

    if (mus_playing == info) {
        return;
    }

    // shutdown old music
    S_StopMusic();

    // get lumpnum if neccessary
    if (info.lumpnum == 0) {
        info.lumpnum = W_GetNumForNameFmt("d_{s}", .{info.name});
    }

    // load & register it
    info.data = W_CacheLumpNum([*]u8, info.lumpnum, .Music);
    info.handle = i_sound.I_RegisterSong(info.data.?);

    // play it
    i_sound.I_PlaySong(info.handle, looping);

    mus_playing = info;
}


fn S_StopMusic() void {
    if (mus_playing) |mus| {
        if (mus_paused) {
            i_sound.I_ResumeSong(mus.handle);
        }

        i_sound.I_StopSong(mus.handle);
        i_sound.I_UnRegisterSong(mus.handle);
        z_zone.Z_ChangeTag(@ptrCast(@constCast(mus.data)), .Cache);

        mus.data = null;
        mus_playing = null;
    }
}



fn S_StopChannel(ch: *Channel) void {
    if (ch.sfxinfo == null) return;
    if (i_sound.I_SoundIsPlaying(ch.handle)) i_sound.I_StopSound(ch.handle);
    // degrade usefulness of sound data
    ch.sfxinfo.?.usefulness -= 1;
    ch.sfxinfo = null;
}



/// Calculates and returns volume and stereo separation. Volume will be 0
/// when sound is out of range.
fn S_AdjustSoundParams(listener: *MObj, source: Origin) struct { c_int, c_int } {
    // calculate the distance to sound origin and clip it if necessary
    const sx, const sy = source.pos();
    const adx = FixedAbs(listener.x -% sx);
    const ady = FixedAbs(listener.y -% sy);

    // From _GG1_ p.428. Appox. eucledian distance fast.
    var approx_dist = adx +% ady -% (@min(adx, ady) >> 1);

    if (approx_dist > S_CLIPPING_DIST) {
        if (g_game.gamemap != 8) return .{ 0, NORM_SEP };
        approx_dist = S_CLIPPING_DIST;
    }

    // angle of source to listener
    var angle = r_main.R_PointToAngle2(listener.x, listener.y, sx, sy);

    // BUG: Vanilla's else branch subtracts one extra, since 0xffffffff - a is
    // -a - 1 and the correct difference is -a. After the shift to a fine angle
    // this only shows when the difference is an exact multiple of a fine angle
    // step, and then lands one step lower.
    angle = if (angle > listener.angle)
        angle -% listener.angle
    else
        angle +% (0xffffffff -% listener.angle);

    angle >>= ANGLETOFINESHIFT;

    // stereo separation
    const sep = NORM_SEP - (FixedMul(S_STEREO_SWING, m_angle.finesine[angle]) >> FRACBITS);

    // volume calculation
    const vol = if (approx_dist < S_CLOSE_DIST)
        snd_SfxVolume
    else if (g_game.gamemap == 8)
        15 + @divTrunc((snd_SfxVolume - 15) * ((S_CLIPPING_DIST - approx_dist) >> FRACBITS), S_ATTENUATOR)
    else
        // distance effect
        @divTrunc(snd_SfxVolume * ((S_CLIPPING_DIST - approx_dist) >> FRACBITS), S_ATTENUATOR);

    // TODO: Consider adding pitch adjustment back into the sound system
    return .{ vol, sep };
}




//
// S_getChannel :
//   If none available, return null.  Otherwise channel.
//
fn S_getChannel(origin: ?Origin, sfxinfo: *SfxInfo) ?*Channel {
    // Find an open channel
    const ch = for (channels) |*ch| {
        if (ch.sfxinfo == null or origin != null and Origin.eql(ch.origin, origin)) {
            break ch;
        }
    } else for (channels) |*ch| {
        // None available. Look for lower priority.
        if (ch.sfxinfo.?.priority >= sfxinfo.priority) {
            // Kick out lower priority.
            break ch;
        }
    } else {
        // No lower priority
        return null;
    };

    S_StopChannel(ch);

    // channel is decided to be ch.
    ch.sfxinfo = sfxinfo;
    ch.origin = origin;

    return ch;
}
