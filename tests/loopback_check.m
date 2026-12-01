// 环回自验证：从 HuaweiEQ 输入录制，统计样本 RMS。
// 配合 afplay 向 HuaweiEQ 输出播放音频；若环回工作，RMS 应明显非零。
#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#import <stdio.h>

static AudioObjectID FindDeviceByUID(const char* wantUID) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 sz = 0; AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &sz);
    int n = sz / sizeof(AudioObjectID); AudioObjectID* ids = malloc(sz);
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, ids);
    AudioObjectID found = 0;
    for (int i = 0; i < n; i++) {
        CFStringRef uid = NULL; UInt32 s = sizeof(uid);
        AudioObjectPropertyAddress ua = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        if (AudioObjectGetPropertyData(ids[i], &ua, 0, NULL, &s, &uid) == 0 && uid) {
            char u[256] = ""; CFStringGetCString(uid, u, 256, kCFStringEncodingUTF8);
            if (strcmp(u, wantUID) == 0) found = ids[i];
            CFRelease(uid);
        }
    }
    free(ids);
    return found;
}

int main(int argc, char** argv) {
    @autoreleasepool {
        const char* uid = "HuaweiEQDevice_UID";
        AudioObjectID dev = FindDeviceByUID(uid);
        if (dev == 0) { fprintf(stderr, "HuaweiEQ not found\n"); return 2; }

        // 把进程默认输入设备设为 HuaweiEQ，这样 AVAudioEngine.inputNode 会用它。
        AudioObjectPropertyAddress da = {kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        OSStatus st = AudioObjectSetPropertyData(kAudioObjectSystemObject, &da, 0, NULL, sizeof(dev), &dev);
        printf("set default input to HuaweiEQ: st=%d dev=%u\n", (int)st, dev);

        AVAudioEngine* engine = [[AVAudioEngine alloc] init];
        AVAudioInputNode* input = engine.inputNode;
        AVAudioFormat* fmt = [input inputFormatForBus:0];
        printf("input format: %.0f Hz, %u ch\n", fmt.sampleRate, (unsigned)fmt.channelCount);

        __block double maxAbs = 0; __block double sumSq = 0; __block unsigned long count = 0;
        [input installTapOnBus:0 bufferSize:4096 format:fmt block:^(AVAudioPCMBuffer* buf, AVAudioTime* when) {
            (void)when;
            float* const* ch = buf.floatChannelData;
            if (!ch) return;
            UInt32 frames = buf.frameLength, chs = buf.format.channelCount;
            for (UInt32 c = 0; c < chs; c++)
                for (UInt32 f = 0; f < frames; f++) {
                    double v = ch[c][f]; if (v < 0) v = -v;
                    if (v > maxAbs) maxAbs = v;
                    sumSq += v * v; count++;
                }
        }];

        NSError* err = nil;
        if (![engine startAndReturnError:&err]) { fprintf(stderr, "engine start failed: %s\n", err.localizedDescription.UTF8String); return 3; }
        printf("recording from HuaweiEQ input for 4s... (play audio to HuaweiEQ now)\n");
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:4.0]];
        [engine stop];

        double rms = count ? sqrt(sumSq / count) : 0;
        printf("RESULT: samples=%lu maxAbs=%.6f rms=%.6f\n", count, maxAbs, rms);
        printf("%s\n", (maxAbs > 0.0001) ? "LOOPBACK OK: captured non-zero audio" : "LOOPBACK SILENT: all zeros");
        return (maxAbs > 0.0001) ? 0 : 1;
    }
}
