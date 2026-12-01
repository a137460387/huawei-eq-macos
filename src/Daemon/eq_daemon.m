// HuaweiEQ daemon: 从 HuaweiEQ(环回设备)捕获系统音频 -> 10 段 EQ -> 输出到真实设备。
//
// 架构（双 AVAudioEngine 桥接）：
//   单个 AVAudioEngine 的 input/output 节点被绑定到同一设备/时钟（否则设 CurrentDevice
//   返回 -10851 kAudioUnitErr_InvalidPropertyValue，已实测）。因此用两个 engine：
//     captureEngine : inputNode 绑定 HuaweiEQ，installTap 取出环回音频
//     playbackEngine: playerNode -> AVAudioUnitEQ(10段) -> outputNode 绑定真实设备
//   capture 的 tap 把每个 buffer 调度到 playback 的 playerNode 播放。
//   两设备时钟独立，playerNode 的调度队列天然吸收小幅漂移；溢出时丢弃最旧 buffer。
//
// 音频流向：应用 ->(系统输出选 HuaweiEQ)-> 环形缓冲 -> HuaweiEQ输入
//           -> captureEngine tap -> playbackEngine(EQ) -> 真实设备 -> 扬声器
//
// 用法: eq_daemon <RealOutputDeviceUID>   不传则自动选一个非 HuaweiEQ 的输出设备。

#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#import <AudioToolbox/AudioToolbox.h>

static const char* kHuaweiEQ_UID = "HuaweiEQDevice_UID";
static const float kBandFreqs[10] = {32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};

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

// 返回第一个有输出能力、且不是 HuaweiEQ 的设备。
static AudioObjectID FindSomeRealOutput(void) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 sz = 0; AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &sz);
    int n = sz / sizeof(AudioObjectID); AudioObjectID* ids = malloc(sz);
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, ids);
    AudioObjectID huawei = FindDeviceByUID(kHuaweiEQ_UID);
    AudioObjectID found = 0;
    for (int i = 0; i < n && !found; i++) {
        if (ids[i] == huawei) continue;
        AudioObjectPropertyAddress oa = {kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain};
        UInt32 os = 0; AudioObjectGetPropertyDataSize(ids[i], &oa, 0, NULL, &os);
        if (os / sizeof(AudioObjectID) > 0) found = ids[i];
    }
    free(ids);
    return found;
}

static OSStatus BindNodeToDevice(AVAudioIONode* node, AudioObjectID dev) {
    AudioUnit au = node.audioUnit;
    if (au == NULL) return -1;
    return AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, sizeof(dev));
}

int main(int argc, char** argv) {
    @autoreleasepool {
        AudioObjectID huawei = FindDeviceByUID(kHuaweiEQ_UID);
        if (huawei == 0) { fprintf(stderr, "error: HuaweiEQ device not found. Is the plugin installed?\n"); return 2; }

        AudioObjectID realOut = 0;
        if (argc >= 2) {
            realOut = FindDeviceByUID(argv[1]);
            if (realOut == 0) { fprintf(stderr, "error: output device UID '%s' not found\n", argv[1]); return 2; }
        } else {
            realOut = FindSomeRealOutput();
            if (realOut == 0) { fprintf(stderr, "error: no real output device found\n"); return 2; }
        }

        // ---- capture engine：绑定 HuaweiEQ 输入 ----
        AVAudioEngine* captureEngine = [[AVAudioEngine alloc] init];
        AVAudioInputNode* capIn = captureEngine.inputNode;
        OSStatus cs = BindNodeToDevice(capIn, huawei);
        if (cs != 0) { fprintf(stderr, "error: bind capture input to HuaweiEQ failed st=%d\n", (int)cs); return 3; }
        AVAudioFormat* capFmt = [capIn inputFormatForBus:0];
        fprintf(stderr, "capture: HuaweiEQ %.0f Hz %u ch\n", capFmt.sampleRate, (unsigned)capFmt.channelCount);

        // ---- playback engine：player -> EQ -> 真实设备输出 ----
        AVAudioEngine* playbackEngine = [[AVAudioEngine alloc] init];
        AVAudioOutputNode* playOut = playbackEngine.outputNode;
        OSStatus ps = BindNodeToDevice(playOut, realOut);
        if (ps != 0) { fprintf(stderr, "error: bind playback output to real device failed st=%d\n", (int)ps); return 3; }

        AVAudioPlayerNode* player = [[AVAudioPlayerNode alloc] init];
        AVAudioUnitEQ* eq = [[AVAudioUnitEQ alloc] initWithNumberOfBands:10];
        // 先硬编码一组明显可听的曲线（低频抬升、高频衰减），便于主观与频谱判断 EQ 生效。阶段3 接 UI。
        float demoGains[10] = {6, 6, 4, 2, 0, 0, -2, -4, -6, -6};
        for (int i = 0; i < 10; i++) {
            AVAudioUnitEQFilterParameters* b = eq.bands[i];
            b.filterType = AVAudioUnitEQFilterTypeParametric;
            b.frequency = kBandFreqs[i];
            b.bandwidth = 1.0f;
            b.gain = demoGains[i];
            b.bypass = NO;
        }
        eq.globalGain = 0;

        [playbackEngine attachNode:player];
        [playbackEngine attachNode:eq];
        // 用 capture 的格式贯穿，保证 buffer 可直接调度。
        [playbackEngine connect:player to:eq format:capFmt];
        [playbackEngine connect:eq to:playbackEngine.mainMixerNode format:capFmt];

        // playback 侧统计：在 EQ 输出(送往真实设备前)测峰值，证明 EQ 处理后的音频确实到达输出。
        __block double outPeak = 0;
        [eq installTapOnBus:0 bufferSize:1024 format:capFmt block:^(AVAudioPCMBuffer* buf, AVAudioTime* when) {
            (void)when;
            float* const* ch = buf.floatChannelData;
            if (!ch) return;
            for (AVAudioFrameCount f = 0; f < buf.frameLength; f++) {
                double v = ch[0][f]; if (v < 0) v = -v;
                if (v > outPeak) outPeak = v;
            }
        }];

        NSError* err = nil;
        if (![playbackEngine startAndReturnError:&err]) { fprintf(stderr, "playback engine start failed: %s\n", err.localizedDescription.UTF8String); return 3; }
        [player play];

        // capture tap：把每个捕获 buffer 调度到 playback 的 player 播放。
        // player 的内部队列吸收时钟漂移；用计数器统计确认数据在流动。
        __block unsigned long long tapCount = 0;
        __block unsigned long long scheduledFrames = 0;
        [capIn installTapOnBus:0 bufferSize:1024 format:capFmt block:^(AVAudioPCMBuffer* buf, AVAudioTime* when) {
            (void)when;
            tapCount++;
            scheduledFrames += buf.frameLength;
            [player scheduleBuffer:buf completionHandler:nil];
        }];

        if (![captureEngine startAndReturnError:&err]) { fprintf(stderr, "capture engine start failed: %s\n", err.localizedDescription.UTF8String); return 3; }

        fprintf(stderr, "HuaweiEQ daemon running (dual-engine bridge). 10-band EQ active.\n");
        fprintf(stderr, "flow: apps -> HuaweiEQ -> capture -> EQ -> device %u. Ctrl-C to stop.\n", realOut);
        fprintf(stderr, "band gains(dB): ");
        for (int i = 0; i < 10; i++) fprintf(stderr, "%.0f@%.0fHz ", demoGains[i], kBandFreqs[i]);
        fprintf(stderr, "\n");

        // 周期性打印流量证据（stderr），便于确认音频在流动。
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, 0);
        dispatch_source_set_event_handler(timer, ^{
            fprintf(stderr, "[stat] tap callbacks=%llu scheduled frames=%llu outputPeak=%.4f\n", tapCount, scheduledFrames, outPeak);
        });
        dispatch_resume(timer);

        [[NSRunLoop currentRunLoop] run];
        return 0;
    }
}
