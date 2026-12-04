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
const FixedAbs = m_fixed.FixedAbs;
const FixedMul = m_fixed.FixedMul;
const FRACBITS = m_fixed.FRACBITS;

const M_Random = @import("m_random.zig").M_Random;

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


const Channel = struct {
    sfxinfo: ?*SfxInfo = null,
    origin: ?*MObj = null,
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
    for (channels) |*ch| {
        if (ch.sfxinfo != null) {
            S_StopChannel(ch);
        }
    }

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



fn S_StartSoundAtVolume(origin: ?*MObj, sfx: Sfx, volume_p: c_int) void {
    if (sfx == .None or sfx == .NUMSFX) {
        I_Error("Bad sfx #: %d", @as(c_int, @backingInt(sfx)));
    }

    const sfx_info = sfx.info();

    // Initialize sound parameters
    var pitch: c_int = NORM_PITCH;
    var priority: c_int = NORM_PRIORITY;
    var volume: c_int = volume_p;

    if (sfx_info.link != null) {
        pitch = sfx_info.pitch;
        priority = sfx_info.priority;
        volume += sfx_info.volume;

        if (volume < 1) {
            return;
        }

        if (volume > snd_SfxVolume) {
            volume = snd_SfxVolume;
        }
    }


    // Check to see if it is audible,
    //  and if not, modify the params
    var sep: c_int = NORM_SEP;

    const listener = g_game.players[g_game.consoleplayer].mo;
    if (origin != null and origin != listener) {
        const rc = S_AdjustSoundParams(
            g_game.players[g_game.consoleplayer].mo.?,
            origin.?,
            &volume,
            &sep,
            &pitch
        );

        if (!rc) {
            return;
        }

        if (origin.?.x == listener.?.x and origin.?.y == listener.?.y) {
            sep = NORM_SEP;
        }
    }

    // hacks to vary the sfx pitches
    if (sfx == .sawup or sfx == .sawidl or sfx == .sawful or sfx == .sawhit) {
        pitch += 8 - @mod(M_Random(), 16);
        pitch = std.math.clamp(pitch, 0, 255);
    } else if (sfx != .itemup and sfx != .tink) {
        pitch += 16 - @mod(M_Random(), 32);
        pitch = std.math.clamp(pitch, 0, 255);
    }

    // kill old sound
    S_StopSound(origin);

    // try to find a channel and give up if none found
    const ch = S_getChannel(origin, sfx_info) orelse return;

    // get lumpnum if necessary
    if (sfx_info.lumpnum < 0) {
        sfx_info.lumpnum = i_sound.I_GetSfxLumpNum(sfx_info);
    }

    // cache data if necessary
    if (sfx_info.data == null) {
        sfx_info.data = W_CacheLumpNum([*]u8, sfx_info.lumpnum, .Music);
    }

    // increase the usefulness
    sfx_info.usefulness += 1;
    if (sfx_info.usefulness < 1) {
        sfx_info.usefulness = 1;
    }

    // Assigns the handle to one of the channels in the
    //  mix/output buffer.
    ch.handle = i_sound.I_StartSound(
        sfx_info,
        volume,
        sep,
        pitch,
        priority
    );
}


pub fn S_StartSound(origin: ?*MObj, sfx: Sfx) void {
    S_StartSoundAtVolume(origin, sfx, snd_SfxVolume);
}



pub fn S_StopSound(origin: ?*MObj) void {
    for (channels) |*ch| {
        if (ch.sfxinfo != null and ch.origin == origin) {
            S_StopChannel(ch);
            break;
        }
    }
}



//
// Stop and resume music, during game PAUSE.
//
pub fn S_PauseSound() void {
    if (mus_playing != null and !mus_paused) {
        i_sound.I_PauseSong(mus_playing.?.handle);
        mus_paused = true;
    }
}

pub fn S_ResumeSound() void {
    if (mus_playing != null and mus_paused) {
        i_sound.I_ResumeSong(mus_playing.?.handle);
        mus_paused = false;
    }
}


//
// Updates music & sounds
//
pub fn S_UpdateSounds(listener: ?*MObj) void {
    for (channels) |*ch| {
        if (ch.sfxinfo != null) {
            const sfx = ch.sfxinfo.?;

            if (i_sound.I_SoundIsPlaying(ch.handle)) {
                // initialize parameters
                var volume: c_int = snd_SfxVolume;
                var pitch: c_int = NORM_PITCH;
                var sep: c_int = NORM_SEP;

                if (sfx.link != null) {
                    pitch = sfx.pitch;
                    volume += sfx.volume;
                    if (volume < 1) {
                        S_StopChannel(ch);
                        continue;
                    } else if (volume > snd_SfxVolume) {
                        volume = snd_SfxVolume;
                    }
                }

                // check non-local sounds for distance clipping
                //  or modify their params
                if (ch.origin != null and listener != ch.origin) {
                    const audible = S_AdjustSoundParams(
                        listener.?,
                        ch.origin.?,
                        &volume,
                        &sep,
                        &pitch);

                    if (!audible) {
                        S_StopChannel(ch);
                    } else {
                        i_sound.I_UpdateSoundParams(ch.handle, volume, sep, pitch);
                    }
                }
            } else {
                // if channel is allocated but sound has stopped,
                //  free it
                S_StopChannel(ch);
            }
        }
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
    if (ch.sfxinfo != null) {
        // stop the sound playing
        if (i_sound.I_SoundIsPlaying(ch.handle)) {
            i_sound.I_StopSound(ch.handle);
        }

        // degrade usefulness of sound data
        ch.sfxinfo.?.usefulness -= 1;

        ch.sfxinfo = null;
    }
}



//
// Changes volume, stereo-separation, and pitch variables
//  from the norm of a sound effect to be played.
// If the sound is not audible, returns false.
// Otherwise, modifies parameters and returns true.
//
fn S_AdjustSoundParams(listener: *MObj, source: *MObj, vol: *c_int, sep: *c_int, pitch: *c_int) bool {
    _ = pitch;
    // calculate the distance to sound origin
    //  and clip it if necessary
    const adx = FixedAbs(listener.x -% source.x);
    const ady = FixedAbs(listener.y -% source.y);

    // From _GG1_ p.428. Appox. eucledian distance fast.
    var approx_dist = adx +% ady -% ((if (adx < ady) adx else ady) >> 1);

    if (g_game.gamemap != 8 and approx_dist > S_CLIPPING_DIST) {
        return false;
    }

    // angle of source to listener
    var angle = r_main.R_PointToAngle2(listener.x,
                            listener.y,
                            source.x,
                            source.y);

    if (angle > listener.angle) {
        angle = angle -% listener.angle;
    } else {
        angle = angle +% (0xffffffff -% listener.angle);
    }

    angle >>= ANGLETOFINESHIFT;

    // stereo separation
    sep.* = 128 - (FixedMul(S_STEREO_SWING, m_angle.finesine[angle]) >> FRACBITS);

    // volume calculation
    if (approx_dist < S_CLOSE_DIST) {
        vol.* = snd_SfxVolume;
    } else if (g_game.gamemap == 8) {
        if (approx_dist > S_CLIPPING_DIST) {
            approx_dist = S_CLIPPING_DIST;
        }

        vol.* =
            15 + @divTrunc(
                (snd_SfxVolume - 15) * ((S_CLIPPING_DIST - approx_dist) >> FRACBITS),
                S_ATTENUATOR);
    } else {
        // distance effect
        vol.* = @divTrunc(
            snd_SfxVolume * ((S_CLIPPING_DIST - approx_dist) >> FRACBITS),
            S_ATTENUATOR);
    }

    return vol.* > 0;
}




//
// S_getChannel :
//   If none available, return null.  Otherwise channel.
//
fn S_getChannel(origin: ?*MObj, sfxinfo: *SfxInfo) ?*Channel {
    // Find an open channel
    const ch = for (channels) |*ch| {
        if (ch.sfxinfo == null or origin != null and ch.origin == origin) {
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

    if (ch.sfxinfo != null) {
        S_StopChannel(ch);
    }

    // channel is decided to be ch.
    ch.sfxinfo = sfxinfo;
    ch.origin = origin;

    return ch;
}
