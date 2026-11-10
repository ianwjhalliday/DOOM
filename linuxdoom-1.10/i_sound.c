// Emacs style mode select   -*- C++ -*- 
//-----------------------------------------------------------------------------
//
// $Id:$
//
// Copyright (C) 1993-1996 by id Software, Inc.
//
// This source is available for distribution and/or modification
// only under the terms of the DOOM Source Code License as
// published by id Software. All rights reserved.
//
// The source is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// FITNESS FOR A PARTICULAR PURPOSE. See the DOOM Source Code License
// for more details.
//
// $Log:$
//
// DESCRIPTION:
//	System interface for sound.
//
//-----------------------------------------------------------------------------

// static const char
// rcsid[] = "$Id: i_unix.c,v 1.5 1997/02/03 22:45:10 b1 Exp $";

#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <math.h>

#include "i_system.h"
#include "sounds.h"
#include "w_wad.h"
#include "doomstat.h"
#include "m_argv.h"
#include "z_zone.h"

#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

#define TSF_IMPLEMENTATION
#include "tsf.h"

// The device runs at its native rate, so sounds are resampled as they mix.
static uint32_t outputRate;

// s_sound sends a moving sound new volume and separation every tic. Jumping
// straight to the new gain puts a step in the waveform, which clicks. The
// mixer instead moves each sound's gain a fraction of the way to its target
// every frame, a one-pole smoother. The fraction gives a time constant of
// about 5 ms, short enough that the change isn't heard as a fade.
#define GAIN_SMOOTHING_MS 5
static float gainSmoothing;

// Some sounds start or end well away from silence (128): the rocket
// explosion starts a third of full scale out. Starting or ending one jumps
// the waveform, which clicks. The mixer fades each sound in over its first
// millisecond and out over its last, too short to soften its attack.
#define EDGE_FADE_MS 1
static uint32_t edgeFadeFrames;

typedef struct {
    int handle;
    float gainL;    // target gains, set by the game thread
    float gainR;
    float mixGainL; // gains the mixer is applying, moving toward the targets
    float mixGainR;
    uint8_t* samples;
    uint16_t sampleRate;
    uint32_t sampleCount;
    uint64_t position; // source samples played, 32.32 fixed point
    uint64_t step;     // source samples per output frame, 32.32 fixed point
    uint32_t framesMixed; // counts up to edgeFadeFrames for the fade in
} playingsfx_t;

#define NUMPLAYINGSOUNDS 16

// Stopping a sound mid-waveform jumps it straight to silence, which clicks.
// I_StopSound instead ramps the sound's gain to zero through the gain
// smoother and marks its slot as fading. s_sound sees the handle as stopped
// at once, and the mixer frees the slot when the sound is inaudible: when
// even a full-scale sample would round to zero.
#define SOUND_FADING -2
#define SILENT_GAIN (1.0f / 32768)
static playingsfx_t playingSounds[NUMPLAYINGSOUNDS];
static int nextSoundHandle = 0;

static ma_device device;

// The audio callback runs on its own thread. It holds this lock while it
// mixes, and every function the game thread calls to change sounds or music
// holds it while it does, so neither side sees the other's changes half made.
// The game thread holds it for a few field writes, and the callback for one
// buffer's mixing, so a spinlock waits less than a mutex would to sleep and
// wake.
static volatile ma_spinlock soundLock;

// Sound debugging state, see I_SoundDebugInit at the end of the file.
static int16_t* wavRecord;          // -wavdump during play: everything the device played
static uint32_t wavRecordFrames;
static uint32_t wavRecordCap;
static const char* wavRecordPath;
static const int16_t* testPlayback; // -sndtest: a prerendered scenario to play instead of mixing
static uint32_t testPlaybackFrames;
static uint32_t testPlaybackPos;
static void I_SoundDebugInit(void);

void sfx_data(void* data, uint16_t* sampleRate, uint32_t* sampleCount, uint8_t** samples)
{
    // *formatNum = ((uint16*)data)[0]; // always 3, not needed
    *sampleRate = ((uint16_t*)data)[1]; // always 11025 except for super shotgun and item respawn which are 22050
    *sampleCount = ((uint32_t*)data)[1];
    *samples = ((uint8_t*)data) + 8; // This includes 16 padding bytes before and after the sound
}

uint32_t min(uint32_t a, uint32_t b)
{
    return a < b ? a : b;
}

// Turns s_sound's volume (0-15) and separation (1-255, 128 centered, low
// values to the left) into a gain for each channel.
//
// Perceived loudness follows power, the square of amplitude. A linear split
// would give a centered sound 0.5 per side, a quarter of the power each, so
// half the power of a hard panned sound at 1.0 on one side. The sine/cosine
// split keeps left^2 + right^2 constant, so a sound is equally loud wherever
// it sits.
//
// The curve is scaled to give a centered sound 0.5 per side, which keeps
// sounds at the sides below full gain and takes load off a channel when a
// crowd stands to one side.
//
// Chocolate Doom scales sounds by 0.65 to leave headroom for overlapping
// sounds, at the cost of a quieter game.
void panVolumeToLR(int sep, int vol, float* gainL, float* gainR)
{
    float pan = (sep - 1) / 254.0f;
    if (pan < 0)
        pan = 0;
    if (pan > 1)
        pan = 1;

    float angle = pan * (float)M_PI_2;
    float gain = vol / 15.0f * 0.65f;
    *gainL = gain * cosf(angle) * (float)M_SQRT1_2;
    *gainR = gain * sinf(angle) * (float)M_SQRT1_2;
}

void MUS_RenderSongSamples(int16_t* output, ma_uint32 frameCount);

static void I_RecordOutput(const int16_t* output, ma_uint32 frameCount);

// Frames mixed at a time, which sizes the mix buffer.
#define MIXFRAMES 1024

// The limiter keeps the final mix within int16 by turning the whole mix down
// when it would go over, instead of clipping the peaks. When a frame's peak
// times the current gain would pass LIMITER_CEILING, the gain drops at once
// to just fit it. The gain then recovers toward 1 with a time constant of
// LIMITER_RELEASE_MS, slow enough that the mix doesn't pump up and down
// within each cycle of a waveform. Both channels share the gain, so a loud
// sound on one side doesn't shift everything else toward the other.
//
// The first peak over the ceiling is flattened over a frame or two while the
// gain drops. A lookahead limiter would avoid that by delaying the output
// and lowering the gain before the peak arrives.
//
// The limiter tracks how far its gain is below 1 and shrinks that each frame.
// Tracking the gain itself and moving it toward 1 stalls just short of 1,
// where the step rounds away in float, and the mix never quite recovers.
#define LIMITER_CEILING 32000
#define LIMITER_RELEASE_MS 200
static float limiterRelease;
static float limiterCut;

// For -sndtest and -wavdump statistics: frames turned down by over 0.1 dB.
static uint32_t limiterFramesActive;
static float limiterMinGain = 1;

static void I_LimitMix(int16_t* output, const int32_t* mix, uint32_t frameCount)
{
    for (uint32_t frame = 0; frame < frameCount; frame += 1)
    {
        int32_t left = mix[frame * 2];
        int32_t right = mix[frame * 2 + 1];
        int32_t peak = abs(left) > abs(right) ? abs(left) : abs(right);

        limiterCut *= limiterRelease;
        float gain = 1 - limiterCut;
        if (peak * gain > LIMITER_CEILING)
        {
            gain = (float)LIMITER_CEILING / peak;
            limiterCut = 1 - gain;
        }

        if (gain < 0.9886f) // -0.1 dB
        {
            limiterFramesActive += 1;
            if (gain < limiterMinGain)
                limiterMinGain = gain;
        }

        // The gain keeps the peak within the ceiling, so the clamp only
        // catches float rounding.
        int32_t l = (int32_t)(left * gain);
        int32_t r = (int32_t)(right * gain);
        output[frame * 2] = l < -32768 ? -32768 : l > 32767 ? 32767 : l;
        output[frame * 2 + 1] = r < -32768 ? -32768 : r > 32767 ? 32767 : r;
    }
}

// Adds the playing sounds to the music already in output. Sounds sum into an
// int32 buffer, which the limiter brings back within int16. Summing straight
// into int16 would wrap on overflow, jumping a loud peak to the opposite
// extreme, which cracks.
static void I_MixSounds(int16_t* output, uint32_t frameCount)
{
    int32_t mix[MIXFRAMES * 2];

    for (uint32_t i = 0; i < frameCount * 2; i += 1)
        mix[i] = output[i];

    for (uint32_t i = 0; i < NUMPLAYINGSOUNDS; i += 1)
    {
        playingsfx_t* playingSound = &playingSounds[i];
        if (playingSound->handle == -1)
            continue;

        int32_t* out = mix;
        uint8_t* samples = playingSound->samples;
        uint32_t sampleCount = playingSound->sampleCount;
        uint64_t position = playingSound->position;
        uint64_t step = playingSound->step;
        uint64_t end = (uint64_t)sampleCount << 32;

        float gainL = playingSound->gainL;
        float gainR = playingSound->gainR;
        float mixGainL = playingSound->mixGainL;
        float mixGainR = playingSound->mixGainR;
        uint32_t framesMixed = playingSound->framesMixed;
        uint64_t fadeSpan = step * edgeFadeFrames;
        uint64_t fadeOutStart = end > fadeSpan ? end - fadeSpan : 0;

        for (uint32_t frame = 0; frame < frameCount && position < end; frame += 1)
        {
            // Interpolate linearly between the source samples either side of
            // the position, which smooths the steps between the 11025 Hz
            // samples without the cost of a longer resampling filter.
            uint32_t index = position >> 32;
            int frac = (position >> 16) & 0xffff;
            int s0 = samples[index] - 128;
            int s1 = (index + 1 < sampleCount ? samples[index + 1] : 128) - 128;
            int sample16 = s0 * 256 + (s1 - s0) * frac / 256;

            if (framesMixed < edgeFadeFrames)
            {
                framesMixed += 1;
                sample16 = sample16 * (int)framesMixed / (int)edgeFadeFrames;
            }
            if (position > fadeOutStart)
                sample16 = sample16 * (int)((end - position) / step) / (int)edgeFadeFrames;

            mixGainL += (gainL - mixGainL) * gainSmoothing;
            mixGainR += (gainR - mixGainR) * gainSmoothing;
            *out++ += (int32_t)(sample16 * mixGainL);
            *out++ += (int32_t)(sample16 * mixGainR);

            position += step;
        }

        boolean faded = playingSound->handle == SOUND_FADING &&
            mixGainL < SILENT_GAIN && mixGainR < SILENT_GAIN;

        if (position >= end || faded)
            playingSound->handle = -1; // Sound finished playing, free the slot
        else
        {
            // Else update the slot
            playingSound->position = position;
            playingSound->mixGainL = mixGainL;
            playingSound->framesMixed = framesMixed;
            playingSound->mixGainR = mixGainR;
        }
    }

    I_LimitMix(output, mix, frameCount);
}

void I_MADataCallback(ma_device* device, void* output, const void* input, ma_uint32 frameCount)
{
    if (testPlayback)
    {
        uint32_t n = min(frameCount, testPlaybackFrames - testPlaybackPos);
        memcpy(output, testPlayback + testPlaybackPos * 2, n * 4);
        testPlaybackPos += n;
        return;
    }

    ma_spinlock_lock(&soundLock);

    MUS_RenderSongSamples(output, frameCount);

    for (uint32_t done = 0; done < frameCount; done += MIXFRAMES)
        I_MixSounds((int16_t*)output + done * 2, min(MIXFRAMES, frameCount - done));

    ma_spinlock_unlock(&soundLock);

    if (wavRecord)
        I_RecordOutput(output, frameCount);
}

void I_InitMusic(void);
void I_InitSound(void)
{
    ma_device_config deviceConfig;

    fprintf(stderr, "I_InitSound\n");

    for (uint32_t i = 0; i < NUMPLAYINGSOUNDS; i += 1)
        playingSounds[i].handle = -1;

    deviceConfig = ma_device_config_init(ma_device_type_playback);
    deviceConfig.playback.format   = ma_format_s16;
    deviceConfig.playback.channels = 2;
    deviceConfig.sampleRate        = 0; // the device's native rate
    deviceConfig.dataCallback      = I_MADataCallback;

    if (ma_device_init(NULL, &deviceConfig, &device) != MA_SUCCESS) {
        I_Error("I_InitSound: Failed to open playback device.\n");
    }

    outputRate = device.sampleRate;
    gainSmoothing = 1 - expf(-1000.0f / (GAIN_SMOOTHING_MS * outputRate));
    edgeFadeFrames = outputRate * EDGE_FADE_MS / 1000;
    limiterRelease = expf(-1000.0f / (LIMITER_RELEASE_MS * outputRate));

    fprintf(stderr, "I_InitSound: %s backend, device '%s' at %u Hz\n",
        ma_get_backend_name(device.pContext->backend), device.playback.name, outputRate);

    // Music is set up before the device starts, so the callback never sees
    // it half made.
    I_InitMusic();

    I_SoundDebugInit();

    if (ma_device_start(&device) != MA_SUCCESS) {
        ma_device_uninit(&device);
        I_Error("I_InitSound: Failed to start playback device.\n");
    }
}

static void I_WriteWav(const char* path, const int16_t* samples, uint32_t frames, uint32_t rate);
static void I_PrintSoundStats(const char* label, const int16_t* samples, uint32_t frames, uint32_t rate);

void I_ShutdownSound(void)
{
    uint32_t rate = device.sampleRate;
    ma_device_uninit(&device);

    // The audio thread is stopped now, so the recording is safe to read.
    if (wavRecord)
    {
        I_PrintSoundStats(wavRecordPath, wavRecord, wavRecordFrames, rate);
        I_WriteWav(wavRecordPath, wavRecord, wavRecordFrames, rate);
    }
}

// I_SetChannels I_UpdateSound and I_SubmitSound are unused in this implementation
void I_SetChannels(void) {}
void I_UpdateSound(void) {}
void I_SubmitSound(void) {}

void I_SetSfxVolume(int volume) {}

// Free and fading slots have negative handles. s_sound keeps the -1 that a
// failed I_StartSound returns as a channel's handle, so the functions taking
// a handle from s_sound check it first. Otherwise a -1 would match a free
// slot, and I_SoundIsPlaying would report the failed sound as playing.
static playingsfx_t* I_FindSoundSlot(int handle)
{
    for (uint32_t i = 0; i < NUMPLAYINGSOUNDS; i += 1)
        if (playingSounds[i].handle == handle)
            return &playingSounds[i];
    return NULL;
}

int I_StartSound(int id, int vol, int sep, int pitch, int priority)
{
    int handle = -1;

    ma_spinlock_lock(&soundLock);

    // Look for an available slot. If every slot is busy, take one that is
    // fading out, which cuts the rest of its fade short.
    playingsfx_t* playingSound = I_FindSoundSlot(-1);
    if (!playingSound)
        playingSound = I_FindSoundSlot(SOUND_FADING);

    if (playingSound)
    {
        sfx_data(S_sfx[id].data,
            &playingSound->sampleRate,
            &playingSound->sampleCount,
            &playingSound->samples);
        playingSound->position = 0;
        playingSound->framesMixed = 0;
        playingSound->step = ((uint64_t)playingSound->sampleRate << 32) / outputRate;
        panVolumeToLR(sep, vol, &playingSound->gainL, &playingSound->gainR);
        playingSound->mixGainL = playingSound->gainL; // no ramp at the start
        playingSound->mixGainR = playingSound->gainR;
        // priority is ignored here; it is used in s_sound.c
        playingSound->handle = handle = nextSoundHandle++;
    }

    ma_spinlock_unlock(&soundLock);

    // Failed to find an available slot. Sound is dropped.
    if (handle == -1)
        fprintf(stderr, "I_StartSound: Failed to get playingSounds slot\n");
    return handle;
}

void I_StopSound(int handle)
{
    ma_spinlock_lock(&soundLock);

    playingsfx_t* playingSound = handle >= 0 ? I_FindSoundSlot(handle) : NULL;
    if (playingSound)
    {
        playingSound->gainL = 0;
        playingSound->gainR = 0;
        playingSound->handle = SOUND_FADING;
    }

    ma_spinlock_unlock(&soundLock);
}

int I_SoundIsPlaying(int handle)
{
    ma_spinlock_lock(&soundLock);
    int playing = handle >= 0 && I_FindSoundSlot(handle) != NULL;
    ma_spinlock_unlock(&soundLock);
    return playing;
}

void I_UpdateSoundParams(int handle, int vol, int sep, int pitch)
{
    ma_spinlock_lock(&soundLock);

    playingsfx_t* playingSound = handle >= 0 ? I_FindSoundSlot(handle) : NULL;
    if (playingSound)
        panVolumeToLR(sep, vol, &playingSound->gainL, &playingSound->gainR);

    ma_spinlock_unlock(&soundLock);
}

//
// Gets the sound lump for digital sounds.
//
// The reason this is I_ code is because there are alternatively PC Speaker
// sound lumps that were for the PC Speaker sound option.
//
// The "ds" prefix denotes digital sound lumps. "dp" prefix is PC Speaker.
//
int I_GetSfxLumpNum(sfxinfo_t* sfx)
{
    char namebuf[9];
    sprintf(namebuf, "ds%s", sfx->link ? sfx->link->name : sfx->name);
    return W_GetNumForName(namebuf);
}

tsf* soundfont = NULL;

void I_InitMusic(void)
{
    const char* sfFile = "soundfont/Roland SC-55 Presets.sf2";
    //const char* sfFile = "soundfont/Yamaha DB50XG Presets.sf2";
    //const char* sfFile = "soundfont/AWE64 Gold Presets.sf2";

    fprintf(stderr, "I_InitMusic\n");

    soundfont = tsf_load_filename(sfFile);
    if (!soundfont)
    {
        fprintf(stderr, "I_InitMusic: Failed to load soundfont '%s'. Music will not play.\n", sfFile);
        return;
    }

    // Volume start at zero but it will be immediately updated by I_SetMusicVolume via S_Init
    tsf_set_output(soundfont, TSF_STEREO_INTERLEAVED, outputRate, 0);
}

void I_ShutdownMusic(void)
{
    tsf_close(soundfont);
}

void I_SetMusicVolume(int volume)
{
    if (!soundfont)
        return;

    ma_spinlock_lock(&soundLock);
    tsf_set_volume(soundfont, volume / 15.0 * 0.65);
    ma_spinlock_unlock(&soundLock);
}

typedef struct {
    const char id[4]; // Valid data starts with "MUS" 0x1A
    uint16_t scoreLength;
    uint16_t scoreStart;
    uint16_t channelsPrimary;
    uint16_t channelsSecondary;
    uint16_t instrumentCount;
    uint16_t dummy;
    uint16_t* instruments;
} musheader_t;

typedef enum
{
    mus_releasenote     = 0,
    mus_playnote        = 1,
    mus_pitchwheel      = 2,
    mus_sysevent        = 3,
    mus_changectrllr    = 4,
    mus_unknown1        = 5,
    mus_scoreend        = 6,
    mus_unknown2        = 7,
} museventtype_t;

typedef struct {
    museventtype_t type;
    int channel;
    int data1;
    int data2;
    int delayTicks; // 140 Hz ticks
} musevent_t;

typedef struct {
    int handle;
    musheader_t* musheader;
    byte* firstEvent;
    byte* nextEvent;
    boolean loop;
    boolean playing;
    int delayFrames;
    // Leftover of the last delay converted to frames, in 1/140ths of a
    // frame. Carrying it keeps the tempo exact, where truncating each delay
    // lost up to a frame per event and ran the song fast.
    int delayRemainder;
} song_t;

static int nextSongHandle = 0;

song_t currentSong; // Only one plays at a time

#define MUS_NUM_CHANNELS 16
int channelVol[MUS_NUM_CHANNELS];

// Map MUS channel to MIDI adjusting for percussion channel
int MUS_MapChannel(int channel)
{
    if (channel == 15)
        return 9;
    if (channel >= 9)
        return channel + 1;
    return channel;
}

int controllerMap[] =
{
    // MUS Change controller events (0-9)
    0,          // Instrument (patch, program) number
    0,          // (or 32?)    Bank select: 0 by default
    1,          // Modulation pot (frequency vibrato depth)
    7,          // Volume: 0-silent, ~100-normal, 127-loud
    10,         // Pan (balance) pot: 0-left, 64-center (default), 127-right
    11,         // Expression pot
    91,         // Reverb depth
    93,         // Chorus depth
    64,         // Sustain pedal (hold)
    67,         // Soft pedal
    // MUS System Events (10-14)
    120,        // All sounds off
    123,        // All notes off
    126,        // Mono
    127,        // Poly
    121,        // Reset all controllers
};

musevent_t MUS_ParseEvent(byte** eventstream)
{
    byte* p = *eventstream;

    int b = *p++;
    boolean last    = (b & 0b10000000) ? true : false;
    int eventtype   = (b & 0b01110000) >> 4;
    int channel     = (b & 0b00001111);
    int data1 = -1;
    int data2 = -1;
    int delayTickBits;
    int delayTicks = 0;

    if (eventtype <= mus_changectrllr)
        data1 = *p++;

    if (eventtype == mus_playnote && data1 & 0b10000000)
    {
        data1 &= 0b01111111;
        data2 = *p++;
    }

    if (eventtype == mus_changectrllr)
        data2 = *p++;

    while (last)
    {
        b = *p++;
        last            = b & 0b10000000 ? true : false;
        delayTickBits   = b & 0b01111111;

        delayTicks = delayTickBits + (delayTicks << 7);
    }

    *eventstream = p;
    musevent_t event = { eventtype, channel, data1, data2, delayTicks };
    return event;
}

void MUS_RenderSongSamples(int16_t* output, ma_uint32 frameCount)
{
    if (!soundfont || currentSong.handle == -1 || !currentSong.playing)
        return;

    song_t* song = &currentSong;

    // While still playing and still more frames to output
    while (song->playing && frameCount)
    {
        // Process events until one has a non-zero time delay
        while (song->delayFrames == 0)
        {
            musevent_t event = MUS_ParseEvent(&song->nextEvent);
            int channel = MUS_MapChannel(event.channel);

            switch (event.type)
            {
                case mus_releasenote:
                    tsf_channel_note_off(soundfont, channel, event.data1);
                    break;

                case mus_playnote:
                    if (event.data2 >= 0)
                        channelVol[event.channel] = event.data2;
                    tsf_channel_note_on(soundfont, channel, event.data1, channelVol[event.channel] / 127.0);
                    break;

                case mus_pitchwheel:
                    tsf_channel_set_pitchwheel(soundfont, channel, event.data1 * 64);
                    break;

                case mus_sysevent:
                    if (event.data1 >= 10 && event.data1 <= 14)
                    {
                        int numChannels = song->musheader->channelsPrimary + song->musheader->channelsSecondary;
                        int val = event.data1 == 12 ? numChannels : 0;
                        tsf_channel_midi_control(soundfont, channel, controllerMap[event.data1], val);
                    }
                    break;

                case mus_changectrllr:
                    if (event.data1 == 0)
                        tsf_channel_set_bank_preset(soundfont, channel, channel == 9 ? 128 : 0, event.data2);
                    else if (event.data1 >= 1 && event.data1 <= 9)
                        tsf_channel_midi_control(soundfont, channel, controllerMap[event.data1], event.data2);
                    break;

                case mus_scoreend:
                case mus_unknown1:
                case mus_unknown2:
                    break;
            }

            int64_t delay = (int64_t)event.delayTicks * outputRate + song->delayRemainder;
            song->delayFrames = (int)(delay / 140);
            song->delayRemainder = (int)(delay % 140);

            if (event.type == mus_scoreend)
            {
                // Some songs end with notes still held, e.g. D_THE_DA and
                // D_DDTBL2. Release them so they don't hang into the next pass.
                if (song->loop)
                {
                    tsf_note_off_all(soundfont);
                    song->nextEvent = song->firstEvent;
                }
                else
                    song->playing = false;
                break;
            }
        }

        // Render out current state until delayTicks worth of frames is rendered or output is full
        int renderCount = min(song->delayFrames, frameCount);
        tsf_render_short(soundfont, output, renderCount, 0);

        frameCount -= renderCount;
        song->delayFrames -= renderCount;
        output += renderCount * 2;
    }
}

void I_PlaySong(int handle, int looping)
{
    ma_spinlock_lock(&soundLock);

    if (currentSong.handle != -1)
    {
        // Start from fresh channels, so the previous song's notes,
        // instruments, pitch bends and controllers don't carry over.
        if (soundfont)
            tsf_reset(soundfont);

        for (int i = 0; i < MUS_NUM_CHANNELS; i += 1)
            channelVol[i] = 127; // start channels at max volume

        currentSong.nextEvent = currentSong.firstEvent;
        currentSong.loop = looping ? true : false;
        currentSong.delayFrames = 0;
        currentSong.delayRemainder = 0;
        currentSong.playing = true;
    }

    ma_spinlock_unlock(&soundLock);
}

static void I_SetSongPlaying(boolean playing)
{
    ma_spinlock_lock(&soundLock);
    if (currentSong.handle != -1)
        currentSong.playing = playing;
    ma_spinlock_unlock(&soundLock);
}

void I_PauseSong(int handle)
{
    I_SetSongPlaying(false);
}

void I_ResumeSong(int handle)
{
    I_SetSongPlaying(true);
}

void I_StopSong(int handle)
{
    I_SetSongPlaying(false);
}

void I_UnRegisterSong(int handle)
{
    ma_spinlock_lock(&soundLock);

    if (currentSong.handle == handle)
    {
        currentSong.playing = false;
        currentSong.handle = -1;
        currentSong.musheader = NULL;
        currentSong.firstEvent = NULL;
        currentSong.nextEvent = NULL;
    }

    ma_spinlock_unlock(&soundLock);
}

int I_RegisterSong(byte* data)
{
    musheader_t* musheader = (musheader_t*)data;
    if (musheader->id[0] != 'M' ||
        musheader->id[1] != 'U' ||
        musheader->id[2] != 'S' ||
        musheader->id[3] != 0x1A)
        return -1;

    ma_spinlock_lock(&soundLock);

    int handle = nextSongHandle++;
    currentSong.playing = false;
    currentSong.loop = false;
    currentSong.delayFrames = 0;
    currentSong.delayRemainder = 0;
    currentSong.musheader = musheader;
    currentSong.firstEvent = data + musheader->scoreStart;
    currentSong.nextEvent = currentSong.firstEvent;
    currentSong.handle = handle;

    ma_spinlock_unlock(&soundLock);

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

#define SND_NUMVOICES 8
#define NORM_PITCH 128      // s_sound passes this; the mixer ignores pitch

// Each voice behaves like one sound origin in s_sound: starting a new sound
// on a voice stops the one it was playing.
static int voices[SND_NUMVOICES];

// Scenarios give volumes out of 15 for a sound at the listener. s_sound scales
// those to the sfx volume setting, as this does.
static int Snd_Volume(int vol)
{
    return vol * snd_SfxVolume / 15;
}

static void Snd_Play(int voice, int sfx, int vol, int sep)
{
    sfxinfo_t* info = &S_sfx[sfx];
    char lumpname[9];

    snprintf(lumpname, sizeof(lumpname), "ds%s", info->link ? info->link->name : info->name);
    if (W_CheckNumForName(lumpname) == -1)
        I_Error("-sndtest: this WAD has no %s lump\n", lumpname);

    if (!info->data)
        info->data = W_CacheLumpNum(I_GetSfxLumpNum(info), PU_STATIC);

    if (voices[voice] != -1)
        I_StopSound(voices[voice]);
    voices[voice] = I_StartSound(sfx, Snd_Volume(vol), sep, NORM_PITCH, 0);
}

// Super shotgun firing three times. The reload sounds (dsdbopn, dsdbload,
// dsdbcls) are 22050 Hz and fall at their tics in the DSGUN states. Each one
// cuts off the sound before it, as sounds from one origin do in s_sound.
static void Snd_ScenarioSSG(int tic)
{
    int t = tic % 62; // DSGUN1 through DSGUN10 take 62 tics

    if (tic >= 3 * 62)
        return;
    if (t == 0)
        Snd_Play(0, sfx_dshtgn, 15, 128);
    else if (t == 21)
        Snd_Play(0, sfx_dbopn, 15, 128);
    else if (t == 35)
        Snd_Play(0, sfx_dbload, 15, 128);
    else if (t == 48)
        Snd_Play(0, sfx_dbcls, 15, 128);
}

// Item respawn twice. dsitmbk is the other 22050 Hz sound.
static void Snd_ScenarioRespawn(int tic)
{
    if (tic == 0 || tic == 70)
        Snd_Play(0, sfx_itmbk, 15, 128);
}

// A room of demons and cacodemons growling at once over music.
// Each burst starts eight loud sounds four tics apart, panned around.
static void Snd_ScenarioCrowd(int tic)
{
    static const int sfx[SND_NUMVOICES] = {
        sfx_sgtsit, sfx_cacsit, sfx_dmact, sfx_sgtatk,
        sfx_cacsit, sfx_sgtsit, sfx_dmact, sfx_dmpain,
    };
    static const int sep[SND_NUMVOICES] = { 128, 64, 192, 96, 160, 40, 216, 128 };
    int t = tic % 50;

    if (tic < 4 * 50 && t % 4 == 0 && t / 4 < SND_NUMVOICES)
        Snd_Play(t / 4, sfx[t / 4], 15, sep[t / 4]);
}

// One demon growling while it circles the listener and walks toward and away
// from it. s_sound updates the volume and separation every tic, as here.
static void Snd_ScenarioMoving(int tic)
{
    int phase = tic % 70;
    int vol = 1 + 14 * (phase < 35 ? phase : 70 - phase) / 35;
    int sep = 128 + (int)(96 * sin(tic * 2 * 3.14159265 / 105));

    if (tic >= 6 * TICRATE)
        return;
    if (voices[0] == -1 || !I_SoundIsPlaying(voices[0]))
        Snd_Play(0, sfx_dmact, vol, sep);
    else
        I_UpdateSoundParams(voices[0], Snd_Volume(vol), sep, NORM_PITCH);
}

// One demon that keeps restarting its growl. s_sound stops an origin's
// playing sound when it starts a new one, so each restart cuts the last one.
static void Snd_ScenarioCutoff(int tic)
{
    if (tic < 3 * TICRATE && tic % 9 == 0)
        Snd_Play(0, sfx_dmact, 15, 128);
}

// Pinkies waking together. Each group plays the demon sight sound on n voices
// in the same tic, so the copies add up sample for sample. 50 tics later it
// plays the group again with the starts one tic apart. Groups of 2, 3, 4, 6
// and 8 start 100 tics apart.
static void Snd_ScenarioPinkies(int tic)
{
    static const int counts[] = { 2, 3, 4, 6, 8 };
    static const int sep[SND_NUMVOICES] = { 128, 112, 144, 100, 156, 120, 136, 128 };
    int group = tic / 100;
    int t = tic % 100;

    if (group >= 5)
        return;
    for (int v = 0; v < counts[group]; v += 1)
        if (t == 0 || t == 50 + v)
            Snd_Play(v, sfx_sgtsit, 15, sep[v]);
}

static void Snd_ScenarioMusic(int tic)
{
}

typedef struct {
    const char* name;
    const char* about;
    int tics;
    boolean music;
    void (*tic)(int tic);
} sndscenario_t;

static const sndscenario_t scenarios[] = {
    { "ssg",     "super shotgun fired three times (doom2)",    3 * 62 + TICRATE, false, Snd_ScenarioSSG },
    { "respawn", "item respawn sound twice",                   4 * TICRATE,      false, Snd_ScenarioRespawn },
    { "crowd",   "eight demons growling at once, over music",  8 * TICRATE,      true,  Snd_ScenarioCrowd },
    { "moving",  "a growl moving around the listener",         7 * TICRATE,      false, Snd_ScenarioMoving },
    { "cutoff",  "a growl that keeps restarting",              4 * TICRATE,      false, Snd_ScenarioCutoff },
    { "pinkies", "2, 3, 4, 6, 8 demon sight sounds in phase, then a tic apart", 15 * TICRATE, false, Snd_ScenarioPinkies },
    { "music",   "30 seconds of the first level's music",      30 * TICRATE,     true,  Snd_ScenarioMusic },
};
#define NUMSCENARIOS (sizeof(scenarios) / sizeof(scenarios[0]))

static void I_StartTestMusic(void)
{
    const char* names[] = { "D_E1M1", "D_RUNNIN" };
    const char* name = NULL;

    int p = M_CheckParm("-song");
    if (p && p < myargc - 1)
        name = myargv[p + 1];

    for (int i = 0; i < 2 && !name; i += 1)
        if (W_CheckNumForName((char*)names[i]) != -1)
            name = names[i];

    if (!name || W_CheckNumForName((char*)name) == -1)
        I_Error("-sndtest: no song %s in this WAD\n", name ? name : "D_E1M1 or D_RUNNIN");

    fprintf(stderr, "-sndtest: playing %s\n", name);
    I_SetMusicVolume(snd_MusicVolume);
    I_PlaySong(I_RegisterSong(W_CacheLumpName((char*)name, PU_STATIC)), true);
}

static void I_RunSoundTest(const char* name)
{
    const sndscenario_t* sc = NULL;

    for (size_t i = 0; i < NUMSCENARIOS; i += 1)
        if (name && !strcmp(name, scenarios[i].name))
            sc = &scenarios[i];

    if (!sc)
    {
        fprintf(stderr, "-sndtest scenarios:\n");
        for (size_t i = 0; i < NUMSCENARIOS; i += 1)
            fprintf(stderr, "  %-8s %s\n", scenarios[i].name, scenarios[i].about);
        exit(1);
    }

    for (int i = 0; i < SND_NUMVOICES; i += 1)
        voices[i] = -1;

    int p = M_CheckParm("-sfxvol");
    if (p && p < myargc - 1)
        snd_SfxVolume = atoi(myargv[p + 1]);
    p = M_CheckParm("-musicvol");
    if (p && p < myargc - 1)
        snd_MusicVolume = atoi(myargv[p + 1]);

    if (sc->music)
        I_StartTestMusic();

    uint32_t rate = device.sampleRate;
    uint32_t chunk = device.playback.intermediaryBufferCap;
    uint32_t frames = (uint32_t)((uint64_t)sc->tics * rate / TICRATE);
    int16_t* out = calloc((size_t)frames * 2, sizeof(int16_t));
    int tic = 0;

    fprintf(stderr, "-sndtest %s: sfx volume %d, music volume %d, rendering at %u Hz in %u frame chunks\n",
        sc->name, snd_SfxVolume, snd_MusicVolume, rate, chunk);

    // Mix chunk by chunk, as the device would, running each tic's script
    // before the chunk that its time falls in.
    for (uint32_t done = 0; done < frames; )
    {
        uint32_t n = min(chunk, frames - done);

        while (tic < sc->tics && (uint64_t)tic * rate / TICRATE <= done)
            sc->tic(tic++);

        I_MADataCallback(&device, out + done * 2, NULL, n);
        done += n;
    }

    I_PrintSoundStats(sc->name, out, frames, rate);

    p = M_CheckParm("-wavdump");
    if (p && p < myargc - 1)
    {
        I_WriteWav(myargv[p + 1], out, frames, rate);
    }
    else
    {
        testPlayback = out;
        testPlaybackFrames = frames;
        if (ma_device_start(&device) != MA_SUCCESS)
            I_Error("-sndtest: failed to start playback device\n");
        usleep((useconds_t)((uint64_t)frames * 1000000 / rate) + 250000);
    }

    ma_device_uninit(&device);
    exit(0);
}

static void I_SoundDebugInit(void)
{
    int p = M_CheckParm("-sndtest");
    if (p)
        I_RunSoundTest(p < myargc - 1 ? myargv[p + 1] : NULL);

    p = M_CheckParm("-wavdump");
    if (p && p < myargc - 1)
    {
        wavRecordPath = myargv[p + 1];
        wavRecordCap = device.sampleRate * 60 * 10; // ten minutes
        wavRecord = malloc((size_t)wavRecordCap * 2 * sizeof(int16_t));
        fprintf(stderr, "-wavdump: recording up to ten minutes at %u Hz in %u frame callbacks to %s\n",
            device.sampleRate, device.playback.intermediaryBufferCap, wavRecordPath);
    }
}

// Runs on the audio thread. The buffer is allocated up front because
// allocating or writing files here could stall the device.
static void I_RecordOutput(const int16_t* output, ma_uint32 frameCount)
{
    uint32_t n = min(frameCount, wavRecordCap - wavRecordFrames);
    memcpy(wavRecord + wavRecordFrames * 2, output, n * 2 * sizeof(int16_t));
    wavRecordFrames += n;
}

static void I_WriteWav(const char* path, const int16_t* samples, uint32_t frames, uint32_t rate)
{
    // A canonical 44 byte header for 16-bit stereo PCM. WAV is little-endian,
    // like every host this builds for, so the fields are written as they are.
    struct {
        char riff[4];
        uint32_t riffSize;
        char wave[4];
        char fmt[4];
        uint32_t fmtSize;
        uint16_t format;
        uint16_t channels;
        uint32_t sampleRate;
        uint32_t byteRate;
        uint16_t blockAlign;
        uint16_t bitsPerSample;
        char data[4];
        uint32_t dataSize;
    } header = {
        { 'R', 'I', 'F', 'F' }, 36 + frames * 4, { 'W', 'A', 'V', 'E' },
        { 'f', 'm', 't', ' ' }, 16, 1, 2, rate, rate * 4, 4, 16,
        { 'd', 'a', 't', 'a' }, frames * 4,
    };
    _Static_assert(sizeof(header) == 44, "WAV header has padding");

    FILE* f = fopen(path, "wb");
    if (!f)
        I_Error("I_WriteWav: can't open %s\n", path);
    fwrite(&header, sizeof(header), 1, f);
    fwrite(samples, 4, frames, f);
    fclose(f);
    fprintf(stderr, "Wrote %s\n", path);
}

// A wraparound shows up as a jump of more than half the full range between
// neighbouring samples on one channel, which real audio doesn't do.
static void I_PrintSoundStats(const char* label, const int16_t* samples, uint32_t frames, uint32_t rate)
{
    int peak = 0;
    uint32_t atFullScale = 0;
    uint32_t wraps = 0;

    for (uint32_t i = 0; i < frames * 2; i += 1)
    {
        int v = samples[i];
        if (abs(v) > peak)
            peak = abs(v);
        if (v >= 32767 || v <= -32767)
            atFullScale += 1;
        if (i >= 2 && abs(v - samples[i - 2]) > 32768)
            wraps += 1;
    }

    fprintf(stderr, "%s: %.2f s at %u Hz, peak %d, %u samples at full scale, %u wraparounds\n",
        label, (double)frames / rate, rate, peak, atFullScale, wraps);
    fprintf(stderr, "%s: limiter turned the mix down for %.0f ms, at most by %.1f dB\n",
        label, limiterFramesActive * 1000.0 / rate, 20 * log10(limiterMinGain));
}
