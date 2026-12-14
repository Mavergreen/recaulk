#import <CoreAudio/CoreAudioTypes.h>
AudioChannelLayoutTag probe(UInt32 channels) {
    return channels == 7 ? kAudioChannelLayoutTag_WAVE_6_1 : kAudioChannelLayoutTag_WAVE_7_1;
}
_Static_assert(kAudioChannelLayoutTag_WAVE_6_1 == ((188U << 16) | 7), "WAVE_6_1");
_Static_assert(kAudioChannelLayoutTag_WAVE_7_1 == ((189U << 16) | 8), "WAVE_7_1");
