const std = @import("std");

const i_system = @import("i_system.zig");
const I_Error = i_system.I_Error;
const m_argv = @import("m_argv.zig");
const sounds = @import("sounds.zig");
const SfxInfo = sounds.SfxInfo;
const Sfx = sounds.Sfx;
const s_sound = @import("s_sound.zig");
const w_wad = @import("w_wad.zig");
const TICRATE = @import("doomdef.zig").TICRATE;

// miniaudio
const SndMixFn = *const fn ([*]i16, u32) callconv(.c) void;
extern fn SND_OpenDevice(mix: SndMixFn) u32; // 0 on failure, else the device's rate
extern fn SND_StartDevice() c_int;
extern fn SND_CloseDevice() void;
extern fn SND_CallbackFrames() u32; // intermediaryBufferCap, for -sndtest and -wavdump
extern fn SND_BackendName() [*:0]const u8;
extern fn SND_DeviceName() [*:0]const u8;

// tinysoundfont
const Tsf = opaque {};
const TSF_STEREO_INTERLEAVED: c_int = 0; // enum TSFOutputMode's first value

extern fn tsf_load_filename(filename: [*:0]const u8) ?*Tsf;
extern fn tsf_close(f: ?*Tsf) void;
extern fn tsf_reset(f: *Tsf) void;
extern fn tsf_set_output(f: *Tsf, outputmode: c_int, samplerate: c_int, global_gain_db: f32) void;
extern fn tsf_set_volume(f: *Tsf, global_gain: f32) void;
extern fn tsf_note_off_all(f: *Tsf) void;
extern fn tsf_render_short(f: *Tsf, buffer: [*]i16, samples: c_int, flag_mixing: c_int) void;
extern fn tsf_channel_set_bank_preset(f: *Tsf, channel: c_int, bank: c_int, preset_number: c_int) c_int;
extern fn tsf_channel_set_pitchwheel(f: *Tsf, channel: c_int, pitch_wheel: c_int) c_int;
extern fn tsf_channel_note_on(f: *Tsf, channel: c_int, key: c_int, vel: f32) c_int;
extern fn tsf_channel_note_off(f: *Tsf, channel: c_int, key: c_int) void;
extern fn tsf_channel_midi_control(f: *Tsf, channel: c_int, controller: c_int, control_value: c_int) c_int;

/// The device runs at its native rate, so sounds are resampled as they mix.
var output_rate: u32 = 0;

/// s_sound sends a moving sound new volume and separation every tic. Jumping
/// straight to the new gain puts a step in the waveform, which clicks. The
/// mixer instead moves each sound's gain a fraction of the way to its target
/// every frame, a one-pole smoother. The fraction gives a time constant of
/// about 5 ms, short enough that the change isn't heard as a fade.
const GAIN_SMOOTHING_MS = 5;
var gain_smoothing: f32 = 0;

const EDGE_FADE_MS = 1;
var edge_fade_frames: u32 = 0;

const PlayingSfx = struct {
    handle: c_int = -1,
    /// target gains, set by game thread
    gain_left: f32 = 0,
    gain_right: f32 = 0,
    /// gains the mixer is applying, moving toward game targets
    mix_gain_left: f32 = 0,
    mix_gain_right: f32 = 0,
    samples: []const u8 = undefined,
    /// source samples played, 32.32 fixed point
    position: u64 = 0,
    /// source samples per output frame, 32.32 fixed point
    step: u64 = 0,
    /// counts up to edge_frade_frames for the fade in
    frames_mixed: u32 = 0,
};

const NUMPLAYINGSOUNDS = 16;

const SOUND_FADING = -2;
const SILENT_GAIN = 1.0 / 32768.0;
var playing_sounds: [NUMPLAYINGSOUNDS]PlayingSfx = @splat(.{});
var next_sound_handle: c_int = 0;

const SpinLock = struct {
    state: std.atomic.Value(u32) = .init(0),

    fn lock(self: *SpinLock) void {
        while (self.state.swap(1, .acquire) != 0) {
            while (self.state.load(.monotonic) != 0)
                std.atomic.spinLoopHint();
        }
    }

    fn unlock(self: *SpinLock) void {
        self.state.store(0, .release);
    }
};

/// Stopping a sound mid-waveform jumps it straight to silence, which clicks.
/// I_StopSound instead ramps the sound's gain to zero through the gain
/// smoother and marks its slot as fading. s_sound sees the handle as stopped
/// at once, and the mixer frees the slot when the sound is inaudible: when
/// even a full-scale sample would round to zero.
var sound_lock: SpinLock = .{};

/// Turns s_sound's volume (0-15) and separation (1-255, 128 centered, low
/// values to the left) into a gain for each channel.
///
/// Perceived loudness follows power, the square of amplitude. A linear split
/// would give a centered sound 0.5 per side, a quarter of the power each, so
/// half the power of a hard panned sound at 1.0 on one side. The sine/cosine
/// split keeps left^2 + right^2 constant, so a sound is equally loud wherever
/// it sits.
///
/// The curve is scaled to give a centered sound 0.5 per side, which keeps
/// sounds at the sides below full gain and takes load off a channel when a
/// crowd stands to one side.
///
/// Chocolate Doom scales sounds by 0.65 to leave headroom for overlapping
/// sounds, at the cost of a quieter game.
fn panVolumeToLR(sep: c_int, vol: c_int) struct { left: f32, right: f32 } {
    const pan = std.math.clamp(@as(f32, @floatFromInt(sep - 1)) / 254.0, 0.0, 1.0);
    const angle = pan * (std.math.pi / 2.0);
    const gain = @as(f32, @floatFromInt(vol)) / 15.0 * 0.65;
    return .{
        .left = gain * @cos(angle) * std.math.sqrt1_2,
        .right = gain * @sin(angle) * std.math.sqrt1_2,
    };
}

/// Frames mixed at a time, sizing the mix buffer.
const MIXFRAMES = 1024;

/// The limiter keeps the final mix within int16 by turning the whole mix down
/// when it would go over, instead of clipping the peaks. When a frame's peak
/// times the current gain would pass LIMITER_CEILING, the gain drops at once
/// to just fit it. The gain then recovers toward 1 with a time constant of
/// LIMITER_RELEASE_MS, slow enough that the mix doesn't pump up and down
/// within each cycle of a waveform. Both channels share the gain, so a loud
/// sound on one side doesn't shift everything else toward the other.
///
/// The first peak over the ceiling is flattened over a frame or two while the
/// gain drops. A lookahead limiter would avoid that by delaying the output
/// and lowering the gain before the peak arrives.
///
/// The limiter tracks how far its gain is below 1 and shrinks that each frame.
/// Tracking the gain itself and moving it toward 1 stalls just short of 1,
/// where the step rounds away in float, and the mix never quite recovers.
const LIMITER_CEILING = 32_000;
const LIMITER_RELEASE_MS = 200;
var limiter_release: f32 = 0;
var limiter_cut: f32 = 0;

// For -sndtest and -wavdump statistics: frames turned down by over 0.1 dB.
var limiter_frames_active: u32 = 0;
var limiter_min_gain: f32 = 1;

pub fn I_InitSound() void {
    const stderr = i_system.stderr();
    stderr.print("I_InitSound\n", .{}) catch {};

    output_rate = SND_OpenDevice(&I_AudioCallback);
    if (output_rate == 0) {
        I_Error("I_InitSound: Failed to open playback device.\n");
    }

    gain_smoothing = 1.0 - @exp(-1000.0 / @as(f32, @floatFromInt(GAIN_SMOOTHING_MS * output_rate)));
    edge_fade_frames = output_rate * EDGE_FADE_MS / 1000;
    limiter_release = @exp(-1000.0 / @as(f32, @floatFromInt(LIMITER_RELEASE_MS * output_rate)));

    stderr.print("I_InitSound: {s} backend, device '{s}' at {d} Hz\n", .{
        SND_BackendName(),
        SND_DeviceName(),
        output_rate,
    }) catch {};

    I_InitMusic();
    I_SoundDebugInit();

    if (SND_StartDevice() == 0) {
        SND_CloseDevice();
        I_Error("I_InitSound: Failed to start playback device.\n");
    }
}

pub fn I_ShutdownSound() void {
    SND_CloseDevice();

    // The audio thread is stopped now, so the recording is safe to read.
    if (wav_record) |wr| {
        I_PrintSoundStats(wav_record_path, wr, wav_record_frames, output_rate);
        I_WriteWav(wav_record_path, wr, wav_record_frames, output_rate);
    }
}

/// Finds the slot with this handle, including -1 for a free slot and
/// SOUND_FADING for one that is fading out.
fn I_FindSoundSlot(handle: c_int) ?*PlayingSfx {
    for (&playing_sounds) |*ps| if (ps.handle == handle) {
        return ps;
    };
    return null;
}

/// Finds the slot playing a handle s_sound holds. Free and fading slots have
/// negative handles, and s_sound keeps the -1 a failed I_StartSound returns,
/// so a negative handle never matches.
fn I_FindPlayingSoundSlot(handle: c_int) ?*PlayingSfx {
    return if (handle < 0) null else I_FindSoundSlot(handle);
}

pub fn I_StartSound(sfx_info: *const SfxInfo, vol: c_int, sep: c_int, _: c_int, _: c_int) c_int {
    var handle: c_int = -1;

    {
        sound_lock.lock();
        defer sound_lock.unlock();

        // Look for an available slot. If every slot is busy, take one that is
        // fading out, which cuts the rest of its fade short.
        if (I_FindSoundSlot(-1) orelse I_FindSoundSlot(SOUND_FADING)) |ps| {
            // A DMX sound lump: format (always 3), sample rate, sample count, then
            // 8-bit unsigned samples. The rate is 11025 except for the super shotgun
            // and item respawn sounds, which are 22050. The samples include 16
            // padding bytes before and after the sound.
            const lump = sfx_info.data.?;
            const rate = std.mem.readInt(u16, lump[2..4], .little);
            const count = std.mem.readInt(u32, lump[4..8], .little);
            ps.samples = lump[8..][0..count];
            ps.step = (@as(u64, rate) << 32) / output_rate;
            ps.position = 0;
            ps.frames_mixed = 0;
            const gains = panVolumeToLR(sep, vol);
            ps.gain_left = gains.left;
            ps.gain_right = gains.right;
            // no ramp at the start
            ps.mix_gain_left = gains.left;
            ps.mix_gain_right = gains.right;
            // priority is ignored here; it is used in s_sound.zig
            handle = next_sound_handle;
            ps.handle = handle;
            next_sound_handle += 1;
        }
    }

    // Failed to find an available slot. Sound is dropped.
    if (handle == -1) {
        i_system.stderr().print("I_StartSound: Failed to get playing_sounds slot\n", .{}) catch {};
    }
    return handle;
}

pub fn I_StopSound(handle: c_int) void {
    sound_lock.lock();
    defer sound_lock.unlock();

    if (I_FindPlayingSoundSlot(handle)) |ps| {
        ps.gain_left = 0;
        ps.gain_right = 0;
        ps.handle = SOUND_FADING;
    }
}

pub fn I_SoundIsPlaying(handle: c_int) bool {
    sound_lock.lock();
    defer sound_lock.unlock();

    return I_FindPlayingSoundSlot(handle) != null;
}

pub fn I_UpdateSoundParams(handle: c_int, vol: c_int, sep: c_int, _: c_int) void {
    sound_lock.lock();
    defer sound_lock.unlock();

    if (I_FindPlayingSoundSlot(handle)) |ps| {
        const gains = panVolumeToLR(sep, vol);
        ps.gain_left = gains.left;
        ps.gain_right = gains.right;
    }
}

/// Gets the sound lump for digital sounds.
///
/// The reason this is I_ code is because there are alternatively PC Speaker
/// sound lumps that were for the PC Speaker sound option.
///
/// The "ds" prefix denotes digital sound lumps. "dp" prefix is PC Speaker.
pub fn I_GetSfxLumpNum(sfx_info: *const SfxInfo) c_int {
    const named: *const SfxInfo = if (sfx_info.link) |link| link.info() else sfx_info;
    return w_wad.W_GetNumForNameFmt("ds{s}", .{named.name});
}

/// miniaudio calls this on its audio thread for each buffer the device needs.
/// It renders the music into the buffer, then mixes the sounds over it in
/// pieces of at most MIXFRAMES, the size of the mix buffer. For -sndtest it
/// plays the prerendered scenario instead.
fn I_AudioCallback(output_ptr: [*]i16, frame_count: u32) callconv(.c) void {
    const output = output_ptr[0 .. frame_count * 2];

    if (test_playback) |tp| {
        const n = @min(output.len, tp.len - test_playback_pos);
        @memcpy(output[0..n], tp[test_playback_pos..][0..n]);
        test_playback_pos += n;
        return;
    }

    {
        sound_lock.lock();
        defer sound_lock.unlock();

        MUS_RenderSongSamples(output);

        var done: usize = 0;
        while (done < output.len) : (done += MIXFRAMES * 2) {
            I_MixSounds(output[done..][0..@min(MIXFRAMES * 2, output.len - done)]);
        }
    }

    if (wav_record) |wr| {
        I_RecordOutput(wr, output);
    }
}

/// Adds the playing sounds to the music already in output. Sounds sum into an
/// int32 buffer, which the limiter brings back within int16. Summing straight
/// into int16 would wrap on overflow, jumping a loud peak to the opposite
/// extreme, which cracks.
fn I_MixSounds(output: []i16) void {
    std.debug.assert(output.len <= MIXFRAMES * 2);

    var mix_buf: [MIXFRAMES * 2]i32 = undefined;
    const mix = mix_buf[0..output.len];
    for (mix, output) |*m, o| m.* = o;

    for (&playing_sounds) |*ps| {
        if (ps.handle == -1) continue;

        const samples = ps.samples;
        var position = ps.position;
        const step = ps.step;
        const end = @as(u64, ps.samples.len) << 32;

        const gain_left = ps.gain_left;
        const gain_right = ps.gain_right;
        var mix_gain_left = ps.mix_gain_left;
        var mix_gain_right = ps.mix_gain_right;
        var frames_mixed = ps.frames_mixed;
        const fade_span = step * edge_fade_frames;
        const fade_out_start = if (end > fade_span) end - fade_span else 0;

        const fade_frames: i32 = @intCast(edge_fade_frames);

        for (0..mix.len / 2) |frame| {
            if (position >= end) break;

            // Interpolate linearly between the source samples either side of
            // the position, which smooths the steps between the 11025 Hz
            // samples without the cost of a longer resampling filter.
            const index: usize = position >> 32;
            const frac: i32 = @as(u16, @truncate(position >> 16));
            const s0 = @as(i32, samples[index]) - 128;
            const s1 = @as(i32, if (index + 1 < samples.len) samples[index + 1] else 128) - 128;
            var sample16 = s0 * 256 + @divTrunc((s1 - s0) * frac, 256);

            if (frames_mixed < edge_fade_frames) {
                frames_mixed += 1;
                sample16 = @divTrunc(sample16 * @as(i32, @intCast(frames_mixed)), fade_frames);
            }

            if (position > fade_out_start) {
                const frames_left: i32 = @intCast((end - position) / step);
                sample16 = @divTrunc(sample16 * frames_left, fade_frames);
            }

            mix_gain_left = @mulAdd(f32, gain_left - mix_gain_left, gain_smoothing, mix_gain_left);
            mix_gain_right = @mulAdd(f32, gain_right - mix_gain_right, gain_smoothing, mix_gain_right);
            const sample: f32 = @floatFromInt(sample16);
            mix[frame * 2] += @intFromFloat(sample * mix_gain_left);
            mix[frame * 2 + 1] += @intFromFloat(sample * mix_gain_right);

            position += step;
        }

        const faded = ps.handle == SOUND_FADING and
            mix_gain_left < SILENT_GAIN and mix_gain_right < SILENT_GAIN;

        if (position >= end or faded) {
            ps.handle = -1; // Sound finished playing, free the slot
        } else {
            // Otherwise update the slot
            ps.position = position;
            ps.mix_gain_left = mix_gain_left;
            ps.mix_gain_right = mix_gain_right;
            ps.frames_mixed = frames_mixed;
        }
    }

    I_LimitMix(output, mix);
}

fn I_LimitMix(output: []i16, mix: []const i32) void {
    for (0..mix.len / 2) |frame| {
        const left = mix[frame * 2];
        const right = mix[frame * 2 + 1];
        const peak: f32 = @floatFromInt(@max(@abs(left), @abs(right)));

        limiter_cut *= limiter_release;
        var gain = 1 - limiter_cut;
        if (peak * gain > LIMITER_CEILING) {
            gain = LIMITER_CEILING / peak;
            limiter_cut = 1 - gain;
        }

        if (gain < 0.9886) { // -0.1 dB
            limiter_frames_active += 1;
            if (gain < limiter_min_gain) {
                limiter_min_gain = gain;
            }
        }

        // The gain keeps the peak within the ceiling, so the clamp only
        // catches float rounding.
        const l: i32 = @intFromFloat(@as(f32, @floatFromInt(left)) * gain);
        const r: i32 = @intFromFloat(@as(f32, @floatFromInt(right)) * gain);
        output[frame * 2] = @intCast(std.math.clamp(l, -32768, 32767));
        output[frame * 2 + 1] = @intCast(std.math.clamp(r, -32768, 32767));
    }
}

var sound_font: ?*Tsf = null;

fn I_InitMusic() void {
    const sf_file = "soundfont/Roland SC-55 Presets.sf2";
    // const sf_file = "soundfont/Yamaha DB50XG Presets.sf2";
    // const sf_file = "soundfont/AWE64 Gold Presets.sf2";

    const stderr = i_system.stderr();
    stderr.print("I_InitMusic\n", .{}) catch {};

    const sf = tsf_load_filename(sf_file) orelse {
        stderr.print("I_InitMusic: Failed to load soundfont '{s}'. Music will not play.\n", .{sf_file}) catch {};
        return;
    };

    sound_font = sf;

    // Volume start at zero but it will be immediately updated by I_SetMusicVolume via S_Init
    tsf_set_output(sf, TSF_STEREO_INTERLEAVED, @intCast(output_rate), 0);
}

pub fn I_ShutdownMusic() void {
    tsf_close(sound_font);
}

pub fn I_SetMusicVolume(volume: c_int) void {
    const sf = sound_font orelse return;

    sound_lock.lock();
    defer sound_lock.unlock();

    tsf_set_volume(sf, @floatCast(@as(f64, @floatFromInt(volume)) / 15.0 * 0.65));
}

const Song = struct {
    handle: c_int = -1,
    score: []const u8 = &.{},
    pos: usize = 0,
    num_channels: c_int = 0, // primary + secondary, sent with the MUS mono event
    loop: bool = false,
    playing: bool = false,
    delay_frames: usize = 0,
    // Leftover of the last delay converted to frames, in 1/140ths of a
    // frame. Carrying it keeps the tempo exact, where truncating each delay
    // lost up to a frame per event and ran the song fast.
    delay_remainder: u32 = 0,
};

var next_song_handle: c_int = 0;
var current_song: Song = .{};

const NUM_MUSIC_CHANNELS = 16;
/// Each channel's last note volume, by MIDI channel. MUS sends a volume only
/// when it changes, so we keep track of it.
var channel_vol: [NUM_MUSIC_CHANNELS]c_int = @splat(0);

// Map MUS channel to MIDI adjusting for percussion channel
fn MUS_MapChannel(channel: u4) u4 {
    if (channel == 15) return 9;
    if (channel >= 9) return channel + 1;
    return channel;
}

fn MUS_ReadByte(song: *Song) u8 {
    defer song.pos += 1;
    return song.score[song.pos];
}

const MusEventType = enum(u3) {
    release_note,
    play_note,
    pitch_wheel,
    system,
    controller,
    measure_end,
    score_end,
    unused,
};

const MidiAction = union(enum) {
    note_off: u8, // note
    note_on: struct { note: u8, volume: ?u8 },
    pitch_bend: c_int,
    control: struct { controller: c_int, value: c_int },
    program: struct { bank: c_int, preset: c_int },
    none,
    score_end,
};

const MidiEvent = struct {
    channel: u4,
    delay_ticks: u32, // 140 Hz ticks until the next event
    action: MidiAction,
};

const controller_map = [_]u8{
    // MUS Change controller events (0-9)
    0, // Instrument (patch, program) number
    0, // (or 32?)    Bank select: 0 by default
    1, // Modulation pot (frequency vibrato depth)
    7, // Volume: 0-silent, ~100-normal, 127-loud
    10, // Pan (balance) pot: 0-left, 64-center (default), 127-right
    11, // Expression pot
    91, // Reverb depth
    93, // Chorus depth
    64, // Sustain pedal (hold)
    67, // Soft pedal
    // MUS System Events (10-14)
    120, // All sounds off
    123, // All notes off
    126, // Mono
    127, // Poly
    121, // Reset all controllers
};

fn MUS_ParseEvent(song: *Song) MidiEvent {
    const b = MUS_ReadByte(song);
    const channel = MUS_MapChannel(@truncate(b));
    const mus_event_type: MusEventType = @fromBackingInt(@as(u3, @truncate(b >> 4)));

    const action: MidiAction = switch (mus_event_type) {
        .release_note => .{
            .note_off = MUS_ReadByte(song),
        },
        .play_note => blk: {
            const note = MUS_ReadByte(song);
            const volume: ?u8 = if (note & 0x80 != 0) MUS_ReadByte(song) else null;
            break :blk .{
                .note_on = .{
                    .note = note & 0x7f,
                    .volume = volume,
                },
            };
        },
        .pitch_wheel => .{
            .pitch_bend = @as(c_int, MUS_ReadByte(song)) * 64,
        },
        .system => blk: {
            const number = MUS_ReadByte(song);
            if (number < 10 or number > 14) break :blk .none;
            break :blk .{
                .control = .{
                    .controller = controller_map[number],
                    .value = if (number == 12) song.num_channels else 0,
                },
            };
        },
        .controller => blk: {
            const number = MUS_ReadByte(song);
            const value = MUS_ReadByte(song);
            if (number == 0) break :blk .{
                .program = .{
                    .bank = if (channel == 9) 128 else 0,
                    .preset = value,
                },
            };
            if (number <= 9) break :blk .{
                .control = .{
                    .controller = controller_map[number],
                    .value = value,
                },
            };
            break :blk .none;
        },
        .measure_end => .none,
        .score_end => .score_end,
        .unused => .none,
    };

    // The last event at a time is followed by the delay until the next
    // one, 7 bits per byte, high bit set on all but the last byte.
    var last = b;
    var delay_ticks: u32 = 0;
    while (last & 0x80 != 0) {
        last = MUS_ReadByte(song);
        delay_ticks = (delay_ticks << 7) | (last & 0x7f);
    }

    return .{
        .channel = channel,
        .delay_ticks = delay_ticks,
        .action = action,
    };
}

fn MUS_RenderSongSamples(output: []i16) void {
    // No music if sound font failed to load or if no song
    // is set or if the current song is paused or stopped.
    const sf = sound_font orelse return;
    if (current_song.handle == -1 or !current_song.playing) return;

    const song = &current_song;
    var out = output;
    while (song.playing and out.len > 0) {
        // Process events until one has a non-zero time delay
        while (song.delay_frames == 0) {
            const event = MUS_ParseEvent(song);
            const channel = event.channel;

            switch (event.action) {
                .note_off => |note| tsf_channel_note_off(sf, channel, note),
                .note_on => |n| {
                    if (n.volume) |v| channel_vol[channel] = v;
                    const velocity: f32 = @floatCast(@as(f64, @floatFromInt(channel_vol[channel])) / 127.0);
                    _ = tsf_channel_note_on(sf, channel, n.note, velocity);
                },
                .pitch_bend => |bend| _ = tsf_channel_set_pitchwheel(sf, channel, bend),
                .control => |c| _ = tsf_channel_midi_control(sf, channel, c.controller, c.value),
                .program => |p| _ = tsf_channel_set_bank_preset(sf, channel, p.bank, p.preset),
                .none, .score_end => {},
            }

            const delay = @as(u64, event.delay_ticks) * output_rate + song.delay_remainder;
            song.delay_frames = @intCast(delay / 140);
            song.delay_remainder = @intCast(delay % 140);

            if (event.action == .score_end) {
                // Some songs end with notes still held, e.g. D_THE_DA and
                // D_DDTBL2. Release them so they don't hang into the next
                // pass.
                if (song.loop) {
                    tsf_note_off_all(sf);
                    song.pos = 0;
                } else {
                    song.playing = false;
                }
                break;
            }
        }

        // Render out current state until delay_ticks worth of frames is
        // rendered or output is full.
        const render_count = @min(song.delay_frames, out.len / 2);
        tsf_render_short(sf, out.ptr, @intCast(render_count), 0);
        song.delay_frames -= render_count;
        out = out[render_count * 2 ..];
    }
}

pub fn I_PlaySong(_: c_int, looping: bool) void {
    sound_lock.lock();
    defer sound_lock.unlock();

    if (current_song.handle == -1) return;

    // Start from fresh channels, so the previous song's notes,
    // instruments, pitch bends and controllers don't carry over.
    if (sound_font) |sf| {
        tsf_reset(sf);
    }

    channel_vol = @splat(127); // start channels at max volume

    current_song.pos = 0;
    current_song.loop = looping;
    current_song.delay_frames = 0;
    current_song.delay_remainder = 0;
    current_song.playing = true;
}

fn I_SetSongPlaying(playing: bool) void {
    sound_lock.lock();
    defer sound_lock.unlock();

    if (current_song.handle != -1) {
        current_song.playing = playing;
    }
}

pub fn I_PauseSong(_: c_int) void {
    I_SetSongPlaying(false);
}

pub fn I_ResumeSong(_: c_int) void {
    I_SetSongPlaying(true);
}

pub fn I_StopSong(_: c_int) void {
    I_SetSongPlaying(false);
}

pub fn I_UnRegisterSong(handle: c_int) void {
    sound_lock.lock();
    defer sound_lock.unlock();

    if (current_song.handle == handle) {
        current_song = .{};
    }
}

pub fn I_RegisterSong(data: [*]const u8) c_int {
    if (!std.mem.eql(u8, data[0..4], "MUS\x1a")) return -1;

    const score_length = std.mem.readInt(u16, data[4..6], .little);
    const score_start = std.mem.readInt(u16, data[6..8], .little);
    const num_channels = std.mem.readInt(u16, data[8..10], .little) + // primary channels +
        std.mem.readInt(u16, data[10..12], .little); // secondary channels

    sound_lock.lock();
    defer sound_lock.unlock();

    const handle = next_song_handle;
    next_song_handle += 1;

    current_song = .{
        .handle = handle,
        .score = data[score_start..][0..score_length],
        .pos = 0,
        .num_channels = num_channels,
    };

    return handle;
}

//
// SOUND DEBUGGING
//
// -wavdump <file>
//   Records everything the device plays during a game and writes it to a WAV
//   file on quit. Pair it with -playdemo, which quits when the demo ends.
//
// -sndtest <scenario>
//   Renders a scripted scenario through the mixer, prints statistics about the
//   output and plays it, then exits. With -wavdump <file> it writes the WAV
//   instead of playing it. Run without a scenario name to list them.
//   It uses the configured volumes, which -sfxvol <0-15> and -musicvol <0-15>
//   override. Scenarios with music play the first level's song, or the one
//   -song <lump> names, e.g. -song D_DOOM.
//
// Scenarios render offline in chunks the size of the device callback, with
// game tics mapped onto the output frames. A build renders the same samples on
// every run, so two builds' WAVs can be compared sample for sample.
//

var wav_record: ?[]i16 = null; // -wavdump during play: everything the device played
var wav_record_frames: u32 = 0;
var wav_record_path: [:0]const u8 = "";
var test_playback: ?[]const i16 = null; // -sndtest: a prerendered scenario to play instead of mixing
var test_playback_pos: usize = 0; // samples played

fn I_SoundDebugInit() void {
    if (m_argv.M_CheckParm("-sndtest") != 0) {
        I_RunSoundTest(I_ParmValue("-sndtest"));
    }

    if (I_ParmValue("-wavdump")) |path| {
        wav_record_path = path;

        const cap = @as(usize, output_rate) * 60 * 10; // ten minutes
        wav_record = std.heap.c_allocator.alloc(i16, cap * 2) catch
            I_Error("-wavdump: can't allocate the recording buffer\n");

        i_system.stderr().print(
            "-wavdump: recording up to ten minutes at {d} Hz in {d} frame callbacks to {s}\n",
            .{ output_rate, SND_CallbackFrames(), wav_record_path },
        ) catch {};
    }
}

/// The argument following a command line parameter, if both are present.
fn I_ParmValue(parm: [*:0]const u8) ?[:0]const u8 {
    const p = m_argv.M_CheckParm(parm);
    if (p == 0 or p >= m_argv.myargc - 1) return null;
    return std.mem.span(m_argv.myargv[@intCast(p + 1)]);
}

/// A number following a command line parameter, if both are present.
fn I_ParmNumber(parm: [*:0]const u8) ?c_int {
    const value = I_ParmValue(parm) orelse return null;
    return std.fmt.parseInt(c_int, value, 10) catch
        I_Error("%s expects a number, not %s\n", parm, value.ptr);
}

const SND_NUMVOICES = 8;
const NORM_PITCH = 128; // s_sound passes this; the mixer ignores pitch

/// Each voice behaves like one sound origin in s_sound: starting a new sound
/// on a voice stops the one it was playing.
var voices: [SND_NUMVOICES]c_int = @splat(-1);

/// Scenarios give volumes out of 15 for a sound at the listener. s_sound
/// scales those to the sfx volume setting, as this does.
fn Snd_Volume(vol: c_int) c_int {
    return @divTrunc(vol * s_sound.snd_SfxVolume, 15);
}

fn Snd_Play(voice: usize, sfx: Sfx, vol: c_int, sep: c_int) void {
    const info = sfx.info();
    const named: *const SfxInfo = if (info.link) |link| link.info() else info;

    var namebuf: [9]u8 = undefined;
    const lumpname = std.fmt.bufPrintSentinel(&namebuf, "ds{s}", .{named.name}, 0) catch unreachable;
    if (w_wad.W_CheckNumForName(lumpname.ptr) == -1)
        I_Error("-sndtest: this WAD has no %s lump\n", lumpname.ptr);

    if (info.data == null)
        info.data = w_wad.W_CacheLumpNumZig([*]const u8, I_GetSfxLumpNum(info), .Static);

    if (voices[voice] != -1)
        I_StopSound(voices[voice]);
    voices[voice] = I_StartSound(info, Snd_Volume(vol), sep, NORM_PITCH, 0);
}

/// Super shotgun firing three times. The reload sounds (dsdbopn, dsdbload,
/// dsdbcls) are 22050 Hz and fall at their tics in the DSGUN states. Each one
/// cuts off the sound before it, as sounds from one origin do in s_sound.
fn Snd_ScenarioSSG(tic: u32) void {
    if (tic >= 3 * 62) return;
    switch (tic % 62) { // DSGUN1 through DSGUN10 take 62 tics
        0 => Snd_Play(0, .dshtgn, 15, 128),
        21 => Snd_Play(0, .dbopn, 15, 128),
        35 => Snd_Play(0, .dbload, 15, 128),
        48 => Snd_Play(0, .dbcls, 15, 128),
        else => {},
    }
}

/// Item respawn twice. dsitmbk is the other 22050 Hz sound.
fn Snd_ScenarioRespawn(tic: u32) void {
    if (tic == 0 or tic == 70)
        Snd_Play(0, .itmbk, 15, 128);
}

/// A room of demons and cacodemons growling at once over music.
/// Each burst starts eight loud sounds four tics apart, panned around.
fn Snd_ScenarioCrowd(tic: u32) void {
    const sfx = [SND_NUMVOICES]Sfx{ .sgtsit, .cacsit, .dmact, .sgtatk, .cacsit, .sgtsit, .dmact, .dmpain };
    const sep = [SND_NUMVOICES]c_int{ 128, 64, 192, 96, 160, 40, 216, 128 };
    const t = tic % 50;

    if (tic < 4 * 50 and t % 4 == 0 and t / 4 < SND_NUMVOICES)
        Snd_Play(t / 4, sfx[t / 4], 15, sep[t / 4]);
}

/// One demon growling while it circles the listener and walks toward and away
/// from it. s_sound updates the volume and separation every tic, as here.
fn Snd_ScenarioMoving(tic: u32) void {
    const phase: c_int = @intCast(tic % 70);
    const vol = 1 + @divTrunc(14 * (if (phase < 35) phase else 70 - phase), 35);
    const angle = @as(f64, @floatFromInt(tic * 2)) * 3.14159265 / 105.0;
    const sep = 128 + @as(c_int, @intFromFloat(96.0 * @sin(angle)));

    if (tic >= 6 * TICRATE) return;
    if (voices[0] == -1 or !I_SoundIsPlaying(voices[0])) {
        Snd_Play(0, .dmact, vol, sep);
    } else {
        I_UpdateSoundParams(voices[0], Snd_Volume(vol), sep, NORM_PITCH);
    }
}

/// One demon that keeps restarting its growl. s_sound stops an origin's
/// playing sound when it starts a new one, so each restart cuts the last one.
fn Snd_ScenarioCutoff(tic: u32) void {
    if (tic < 3 * TICRATE and tic % 9 == 0)
        Snd_Play(0, .dmact, 15, 128);
}

/// Pinkies waking together. Each group plays the demon sight sound on n
/// voices in the same tic, so the copies add up sample for sample. 50 tics
/// later it plays the group again with the starts one tic apart. Groups of 2,
/// 3, 4, 6 and 8 start 100 tics apart.
fn Snd_ScenarioPinkies(tic: u32) void {
    const counts = [_]usize{ 2, 3, 4, 6, 8 };
    const sep = [SND_NUMVOICES]c_int{ 128, 112, 144, 100, 156, 120, 136, 128 };
    const group = tic / 100;
    const t = tic % 100;

    if (group >= counts.len) return;
    for (0..counts[group]) |v| {
        if (t == 0 or t == 50 + v)
            Snd_Play(v, .sgtsit, 15, sep[v]);
    }
}

fn Snd_ScenarioMusic(_: u32) void {}

const SndScenario = struct {
    name: []const u8,
    about: []const u8,
    tics: u32,
    music: bool,
    tic: *const fn (tic: u32) void,
};

const scenarios = [_]SndScenario{
    .{ .name = "ssg", .about = "super shotgun fired three times (doom2)", .tics = 3 * 62 + TICRATE, .music = false, .tic = &Snd_ScenarioSSG },
    .{ .name = "respawn", .about = "item respawn sound twice", .tics = 4 * TICRATE, .music = false, .tic = &Snd_ScenarioRespawn },
    .{ .name = "crowd", .about = "eight demons growling at once, over music", .tics = 8 * TICRATE, .music = true, .tic = &Snd_ScenarioCrowd },
    .{ .name = "moving", .about = "a growl moving around the listener", .tics = 7 * TICRATE, .music = false, .tic = &Snd_ScenarioMoving },
    .{ .name = "cutoff", .about = "a growl that keeps restarting", .tics = 4 * TICRATE, .music = false, .tic = &Snd_ScenarioCutoff },
    .{ .name = "pinkies", .about = "2, 3, 4, 6, 8 demon sight sounds in phase, then a tic apart", .tics = 15 * TICRATE, .music = false, .tic = &Snd_ScenarioPinkies },
    .{ .name = "music", .about = "30 seconds of the first level's music", .tics = 30 * TICRATE, .music = true, .tic = &Snd_ScenarioMusic },
};

fn I_StartTestMusic() void {
    const name: [:0]const u8 = I_ParmValue("-song") orelse for ([_][:0]const u8{ "D_E1M1", "D_RUNNIN" }) |n| {
        if (w_wad.W_CheckNumForName(n.ptr) != -1) break n;
    } else I_Error("-sndtest: no song D_E1M1 or D_RUNNIN in this WAD\n");

    if (w_wad.W_CheckNumForName(name.ptr) == -1)
        I_Error("-sndtest: no song %s in this WAD\n", name.ptr);

    i_system.stderr().print("-sndtest: playing {s}\n", .{name}) catch {};
    I_SetMusicVolume(s_sound.snd_MusicVolume);
    I_PlaySong(I_RegisterSong(w_wad.W_CacheLumpNameZig([*]const u8, name, .Static)), true);
}

fn I_RunSoundTest(name: ?[]const u8) noreturn {
    const stderr = i_system.stderr();

    const sc = for (&scenarios) |*s| {
        if (name != null and std.mem.eql(u8, name.?, s.name)) break s;
    } else {
        stderr.print("-sndtest scenarios:\n", .{}) catch {};
        for (scenarios) |s|
            stderr.print("  {s:<8} {s}\n", .{ s.name, s.about }) catch {};
        std.process.exit(1);
    };

    if (I_ParmNumber("-sfxvol")) |vol| s_sound.snd_SfxVolume = vol;
    if (I_ParmNumber("-musicvol")) |vol| s_sound.snd_MusicVolume = vol;

    if (sc.music) I_StartTestMusic();

    const rate = output_rate;
    const chunk = SND_CallbackFrames();
    const frames: u32 = @intCast(@as(u64, sc.tics) * rate / TICRATE);
    const out = std.heap.c_allocator.alloc(i16, @as(usize, frames) * 2) catch
        I_Error("-sndtest: can't allocate the render buffer\n");
    @memset(out, 0);

    stderr.print("-sndtest {s}: sfx volume {d}, music volume {d}, rendering at {d} Hz in {d} frame chunks\n", .{
        sc.name, s_sound.snd_SfxVolume, s_sound.snd_MusicVolume, rate, chunk,
    }) catch {};

    // Mix chunk by chunk, as the device would, running each tic's script
    // before the chunk that its time falls in.
    var tic: u32 = 0;
    var done: u32 = 0;
    while (done < frames) {
        const n = @min(chunk, frames - done);

        while (tic < sc.tics and @as(u64, tic) * rate / TICRATE <= done) : (tic += 1)
            sc.tic(tic);

        I_AudioCallback(out[done * 2 ..].ptr, n);
        done += n;
    }

    I_PrintSoundStats(sc.name, out, frames, rate);

    if (I_ParmValue("-wavdump")) |path| {
        I_WriteWav(path, out, frames, rate);
    } else {
        test_playback = out;
        if (SND_StartDevice() == 0)
            I_Error("-sndtest: failed to start playback device\n");
        const play_us = @as(u64, frames) * 1_000_000 / rate + 250_000;
        i_system.io.sleep(.fromMicroseconds(@intCast(play_us)), .awake) catch {};
    }

    SND_CloseDevice();
    std.process.exit(0);
}

/// A wraparound shows up as a jump of more than half the full range between
/// neighbouring samples on one channel, which real audio doesn't do.
fn I_PrintSoundStats(label: []const u8, samples: []const i16, frames: u32, rate: u32) void {
    var peak: u32 = 0;
    var at_full_scale: u32 = 0;
    var wraps: u32 = 0;

    for (samples[0 .. frames * 2], 0..) |v, i| {
        peak = @max(peak, @abs(v));
        if (v >= 32767 or v <= -32767) at_full_scale += 1;
        if (i >= 2 and @abs(@as(i32, v) - samples[i - 2]) > 32768) wraps += 1;
    }

    const stderr = i_system.stderr();
    stderr.print("{s}: {d:.2} s at {d} Hz, peak {d}, {d} samples at full scale, {d} wraparounds\n", .{
        label, @as(f64, @floatFromInt(frames)) / @as(f64, @floatFromInt(rate)), rate, peak, at_full_scale, wraps,
    }) catch {};
    stderr.print("{s}: limiter turned the mix down for {d:.0} ms, at most by {d:.1} dB\n", .{
        label,
        @as(f64, @floatFromInt(limiter_frames_active)) * 1000.0 / @as(f64, @floatFromInt(rate)),
        20 * std.math.log10(@as(f64, limiter_min_gain)),
    }) catch {};
}

const WavHeader = extern struct {
    riff: [4]u8,
    riff_size: u32,
    wave: [4]u8,
    fmt: [4]u8,
    fmt_size: u32,
    format: u16,
    channels: u16,
    sample_rate: u32,
    byte_rate: u32,
    block_align: u16,
    bits_per_sample: u16,
    data: [4]u8,
    data_size: u32,
};
comptime {
    std.debug.assert(@sizeOf(WavHeader) == 44);
}

// Runs on the audio thread. The buffer is allocated up front because
// allocating or writing files here could stall the device.
fn I_RecordOutput(rec: []i16, output: []const i16) void {
    const n = @min(output.len, rec.len - wav_record_frames * 2);
    @memcpy(rec[wav_record_frames * 2 ..][0..n], output[0..n]);
    wav_record_frames += @intCast(n / 2);
}

fn I_WriteWav(path: [:0]const u8, samples: []const i16, frames: u32, rate: u32) void {
    // A canonical 44 byte header for 16-bit stereo PCM. WAV is little-endian,
    // like every host this builds for, so the fields are written as they are.
    const header = WavHeader{
        .riff = "RIFF".*,
        .riff_size = 36 + frames * 4,
        .wave = "WAVE".*,
        .fmt = "fmt ".*,
        .fmt_size = 16,
        .format = 1,
        .channels = 2,
        .sample_rate = rate,
        .byte_rate = rate * 4,
        .block_align = 4,
        .bits_per_sample = 16,
        .data = "data".*,
        .data_size = frames * 4,
    };

    const file = std.Io.Dir.cwd().createFile(i_system.io, path, .{}) catch
        I_Error("I_WriteWav: can't create or open %s\n", path.ptr);
    defer file.close(i_system.io);

    file.writeStreamingAll(i_system.io, std.mem.asBytes(&header)) catch
        I_Error("I_WriteWav: can't write %s\n", path.ptr);
    file.writeStreamingAll(i_system.io, std.mem.sliceAsBytes(samples[0 .. frames * 2])) catch
        I_Error("I_WriteWav: can't write %s\n", path.ptr);

    i_system.stderr().print("Wrote {s}\n", .{path}) catch {};
}
