// HuaweiEQ 菜单栏 app：10 段 EQ 滑块 + 预设 + 开关。
// 通过 CFMessagePort 把增益实时下发给 eq_daemon；同时写 config.json 持久化。
// app 启动时拉起 daemon 子进程，退出时终止。
import SwiftUI
import CoreFoundation

// MARK: - 常量

let kBandFreqs: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
let kBandLabels: [String] = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
let kGainRange: ClosedRange<Double> = -24...24
let kControlPortName = "com.a137460387.huawei-eq.control"

// 4 个预设（10 段增益，单位 dB），与 daemon/计划一致。
struct Preset {
    let name: String
    let gains: [Float]
}
let kPresets: [Preset] = [
    Preset(name: "Flat",         gains: [0,0,0,0,0,0,0,0,0,0]),
    Preset(name: "Bass Boost",   gains: [8,7,5,3,1,0,0,0,0,0]),
    Preset(name: "Vocal Boost",  gains: [-2,-1,0,2,4,4,3,1,0,0]),
    Preset(name: "Treble Boost", gains: [0,0,0,0,0,1,3,5,7,8]),
]

// MARK: - 线上协议（必须与 daemon 的 EQControlMsg 二进制一致：10×float + 1×uint8，packed）

func encodeMessage(gains: [Float], bypass: Bool) -> Data {
    var data = Data()
    var g = gains
    if g.count != 10 { g = Array((g + Array(repeating: 0, count: 10)).prefix(10)) }
    for v in g { withUnsafeBytes(of: v) { data.append(contentsOf: $0) } }
    data.append(bypass ? 1 : 0)
    return data   // 41 字节
}

// MARK: - 配置持久化

func configURL() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HuaweiEQ", isDirectory: true)
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base.appendingPathComponent("config.json")
}

// MARK: - 模型

final class EQModel: ObservableObject {
    @Published var gains: [Float] { didSet { pushAndSave() } }
    @Published var bypass: Bool    { didSet { pushAndSave() } }

    private var remotePort: CFMessagePort?

    init() {
        // 从 config.json 恢复上次设置。
        if let data = try? Data(contentsOf: configURL()),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let g = (json["gains"] as? [NSNumber])?.map { $0.floatValue }
            self.gains = (g?.count == 10) ? g! : Array(repeating: 0, count: 10)
            self.bypass = (json["bypass"] as? Bool) ?? false
        } else {
            self.gains = Array(repeating: 0, count: 10)
            self.bypass = false
        }
    }

    func applyPreset(_ p: Preset) { gains = p.gains }

    // 连接（或重连）daemon 的控制端口。daemon 重启后旧端口失效，需要重建。
    private func ensurePort() -> CFMessagePort? {
        if let p = remotePort, CFMessagePortIsValid(p) { return p }
        remotePort = CFMessagePortCreateRemote(nil, kControlPortName as CFString)
        return remotePort
    }

    private func pushAndSave() {
        // 1) 实时下发给 daemon（fire-and-forget）。
        if let port = ensurePort() {
            let data = encodeMessage(gains: gains, bypass: bypass)
            _ = CFMessagePortSendRequest(port, 1, data as CFData, 1.0, 0.0, nil, nil)
        }
        // 2) 持久化。
        let json: [String: Any] = ["gains": gains.map { Double($0) }, "bypass": bypass]
        if let data = try? JSONSerialization.data(withJSONObject: json, options: .prettyPrinted) {
            try? data.write(to: configURL())
        }
    }
}

// MARK: - UI

struct EQPanel: View {
    @ObservedObject var model: EQModel

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("HuaweiEQ").font(.headline)
                Spacer()
                Toggle("EQ", isOn: Binding(
                    get: { !model.bypass },
                    set: { model.bypass = !$0 }
                )).toggleStyle(.switch)
            }

            // 10 段垂直滑块
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(0..<10, id: \.self) { i in
                    VStack(spacing: 4) {
                        Text(String(format: "%+.0f", model.gains[i]))
                            .font(.system(size: 9)).foregroundColor(.secondary)
                        Slider(
                            value: Binding(
                                get: { Double(model.gains[i]) },
                                set: { model.gains[i] = Float($0) }
                            ),
                            in: kGainRange
                        )
                        .rotationEffect(.degrees(-90))
                        .frame(width: 20, height: 100)
                        .disabled(model.bypass)
                        Text(kBandLabels[i]).font(.system(size: 9))
                    }
                    .frame(width: 32)
                }
            }
            .frame(height: 180)

            // 预设
            HStack(spacing: 6) {
                ForEach(kPresets, id: \.name) { p in
                    Button(p.name) { model.applyPreset(p) }
                        .buttonStyle(.bordered).font(.system(size: 10))
                }
            }

            Divider()
            Button("退出 HuaweiEQ") { NSApplication.shared.terminate(nil) }
                .font(.system(size: 10))
        }
        .padding(14)
        .frame(width: 420)
    }
}

// MARK: - App

@main
struct HuaweiEQApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model = EQModel()

    var body: some Scene {
        MenuBarExtra("HuaweiEQ", systemImage: "slider.horizontal.3") {
            EQPanel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}
