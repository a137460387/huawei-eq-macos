// 离线验证 10 段 EQ 处理链：用 AVAudioEngine 手动渲染模式，把已知多频正弦信号过 EQ，
// 对比处理前后各频段能量，证明 EQ 增益曲线（低频+6dB、高频-6dB）确实生效。
// 不依赖音频硬件、不改系统设备，纯数学可复核。
#import <AVFoundation/AVFoundation.h>

static const float kBandFreqs[10] = {32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};

// 计算 buf 中某频率分量的幅度（简单单频 DFT）。
static double goertzelMag(float* x, int n, double freq, double sr) {
    double w = 2.0 * M_PI * freq / sr;
    double cw = cos(w), sw = sin(w);
    double c = 2 * cw, s0 = 0, s1 = 0, s2 = 0;
    for (int i = 0; i < n; i++) { s0 = x[i] + c * s1 - s2; s2 = s1; s1 = s0; }
    double re = s1 - s2 * cw, im = s2 * sw;
    return sqrt(re * re + im * im) / (n / 2.0);
}

int main(void) {
    @autoreleasepool {
        double sr = 44100; int frames = 44100; // 1 秒
        AVAudioFormat* fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:sr channels:2];

        // 构造测试信号：三个频率叠加（低频 64Hz、中频 1000Hz、高频 8000Hz），等幅。
        AVAudioPCMBuffer* inBuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:frames];
        inBuf.frameLength = frames;
        for (int i = 0; i < frames; i++) {
            float v = 0.2f * (sinf(2*M_PI*64*i/sr) + sinf(2*M_PI*1000*i/sr) + sinf(2*M_PI*8000*i/sr));
            inBuf.floatChannelData[0][i] = v;
            inBuf.floatChannelData[1][i] = v;
        }

        AVAudioEngine* engine = [[AVAudioEngine alloc] init];
        AVAudioPlayerNode* player = [[AVAudioPlayerNode alloc] init];
        AVAudioUnitEQ* eq = [[AVAudioUnitEQ alloc] initWithNumberOfBands:10];
        float demoGains[10] = {6, 6, 4, 2, 0, 0, -2, -4, -6, -6};
        for (int i = 0; i < 10; i++) {
            AVAudioUnitEQFilterParameters* b = eq.bands[i];
            b.filterType = AVAudioUnitEQFilterTypeParametric;
            b.frequency = kBandFreqs[i]; b.bandwidth = 1.0f; b.gain = demoGains[i]; b.bypass = NO;
        }
        [engine attachNode:player];
        [engine attachNode:eq];
        [engine connect:player to:eq format:fmt];
        [engine connect:eq to:engine.mainMixerNode format:fmt];

        NSError* err = nil;
        [engine enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:fmt maximumFrameCount:4096 error:&err];
        if (err) { fprintf(stderr, "manual mode err: %s\n", err.localizedDescription.UTF8String); return 3; }
        [engine startAndReturnError:&err];
        if (err) { fprintf(stderr, "start err: %s\n", err.localizedDescription.UTF8String); return 3; }
        [player scheduleBuffer:inBuf completionHandler:nil];
        [player play];

        AVAudioPCMBuffer* outBuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:engine.manualRenderingFormat frameCapacity:4096];
        float* acc = calloc(frames, sizeof(float)); int got = 0;
        while (got < frames) {
            AVAudioFrameCount want = (AVAudioFrameCount)MIN(4096, frames - got);
            AVAudioEngineManualRenderingStatus st = [engine renderOffline:want toBuffer:outBuf error:&err];
            if (st != AVAudioEngineManualRenderingStatusSuccess) break;
            for (AVAudioFrameCount i = 0; i < outBuf.frameLength; i++) acc[got + i] = outBuf.floatChannelData[0][i];
            got += outBuf.frameLength;
        }
        printf("rendered %d frames\n", got);

        // 对比三个频率处理前后幅度比（dB）。参数 EQ 相邻频段响应会叠加，故不与单段增益精确相等；
        // 要证明的是 EQ 确实改变了频谱形状：低频被抬升(>0)、中频基本不变(≈0)、高频被衰减(<0)，
        // 且满足 低频增益 > 中频增益 > 高频增益 的单调关系。
        struct { const char* name; double f; } probes[] = {
            {"64Hz (low, boost band)",   64},
            {"1000Hz (mid, flat band)",  1000},
            {"8000Hz (high, cut band)",  8000},
        };
        double dB[3];
        for (int p = 0; p < 3; p++) {
            double magIn = goertzelMag(inBuf.floatChannelData[0], frames, probes[p].f, sr);
            double magOut = goertzelMag(acc, got, probes[p].f, sr);
            dB[p] = 20 * log10(magOut / magIn);
            printf("%-28s in=%.4f out=%.4f gain=%+.2f dB\n", probes[p].name, magIn, magOut, dB[p]);
        }
        free(acc);
        int pass = (dB[0] > 2.0) && (fabs(dB[1]) < 2.0) && (dB[2] < -2.0) && (dB[0] > dB[1]) && (dB[1] > dB[2]);
        printf("low=%+.2fdB mid=%+.2fdB high=%+.2fdB\n", dB[0], dB[1], dB[2]);
        printf("%s\n", pass ? "EQ VERIFIED: low boosted, high cut, monotonic low>mid>high" : "EQ MISMATCH");
        return pass ? 0 : 1;
    }
}
