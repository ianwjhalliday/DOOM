#include <stdint.h>

#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

typedef void (*snd_mix_fn)(int16_t* output, uint32_t frameCount);

static ma_device device;
static snd_mix_fn mixFn;

static void dataCallback(ma_device* device, void* output, const void* input, ma_uint32 frameCount)
{
    mixFn((int16_t*)output, frameCount);
}

uint32_t SND_OpenDevice(snd_mix_fn mix)
{
    mixFn = mix;
    ma_device_config config = ma_device_config_init(ma_device_type_playback);
    config.playback.format   = ma_format_s16;
    config.playback.channels = 2;
    config.sampleRate        = 0; // the device's native rate
    config.dataCallback      = dataCallback;
    return ma_device_init(NULL, &config, &device) == MA_SUCCESS
        ? device.sampleRate
        : 0;
}

int SND_StartDevice(void) { return ma_device_start(&device) == MA_SUCCESS; }
void SND_CloseDevice(void) { ma_device_uninit(&device); }
uint32_t SND_CallbackFrames(void) { return device.playback.intermediaryBufferCap; }
const char* SND_BackendName(void) { return ma_get_backend_name(device.pContext->backend); }
const char* SND_DeviceName(void) { return device.playback.name; }
