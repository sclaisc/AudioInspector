import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum ItemState { case analyzing, done(AudioReport), failed(String) }
struct Item: Identifiable { let id = UUID(); let url: URL; var state: ItemState = .analyzing }

final class Model: ObservableObject {
    @Published var items: [Item] = []
    static let exts: Set<String> = ["flac", "wav", "wave", "aif", "aiff", "aifc", "m4a", "mp3", "alac", "caf", "aac", "mp4"]

    private let queue: OperationQueue = {
        let q = OperationQueue(); q.maxConcurrentOperationCount = 2; q.qualityOfService = .userInitiated; return q
    }()
    private var generation = 0

    func clear() { generation += 1; queue.cancelAllOperations(); items.removeAll() }

    func add(urls: [URL]) {
        let gen = generation
        // Directory walking and analysis happen off the main thread (folders on cloud drives can be slow).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var files: [URL] = []
            for u in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    if let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        for case let f as URL in e where Model.exts.contains(f.pathExtension.lowercased()) { files.append(f) }
                    }
                } else if Model.exts.contains(u.pathExtension.lowercased()) { files.append(u) }
            }
            files.sort { $0.path < $1.path }
            let new = files.map { Item(url: $0) }
            DispatchQueue.main.async {
                guard let self = self, self.generation == gen else { return }
                self.items.append(contentsOf: new)
                for it in new {
                    self.queue.addOperation { [weak self] in
                        autoreleasepool {
                            let st: ItemState
                            do { st = .done(try Analyzer.analyze(url: it.url)) } catch let e as AnalyzeError { st = .failed(e.msg) } catch { st = .failed("\(error)") }
                            DispatchQueue.main.async {
                                guard let self = self, self.generation == gen else { return }
                                if let i = self.items.firstIndex(where: { $0.id == it.id }) { self.items[i].state = st }
                            }
                        }
                    }
                }
            }
        }
    }
    func open() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = true; p.canChooseFiles = true
        if p.runModal() == .OK { add(urls: p.urls) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for w in NSApp.windows where w.canBecomeMain {
                if w.isMiniaturized { w.deminiaturize(nil) }
                w.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }
}

@main
struct AudioInspectorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject var model = Model()
    init() {
        _ = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .suddenTerminationDisabled], reason: "responsive UI")
        let a = CommandLine.arguments
        if a.count > 2 && a[1] == "--cli" {
            for f in a[2...] {
                do { let r = try Analyzer.analyze(url: URL(fileURLWithPath: f))
                    print(r.tags, r.tagSuspect, r.fileName, r.codec, r.sampleRate, r.declaredBits ?? -1, r.effectiveBits ?? -1, r.cutoffHz ?? 0, r.cutoffSlopeDB ?? 0, r.verdict.title)
                    if ProcessInfo.processInfo.environment["DUMP"] != nil { print(stride(from: 0, to: 256, by: 8).map { String(format: "%.0f", r.bandsDB[$0]) }.joined(separator: " ")) } }
                catch { print(f, "ERR", error) }
            }
            exit(0)
        }
    }
    var body: some Scene {
        WindowGroup { ContentView().environmentObject(model).frame(minWidth: 720, minHeight: 560) }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: Model
    @State private var targeted = false
    var body: some View {
        VStack(spacing: 0) {
            if model.items.isEmpty {
                dropZone.padding(24)
            } else {
                HStack {
                    Image(systemName: "waveform.circle.fill").foregroundColor(.accentColor)
                    Text("拖入更多音樂檔或資料夾").foregroundColor(.secondary)
                    Spacer()
                    Button("開啟…") { model.open() }
                    Button("清除") { model.clear() }
                }.padding(10).background(targeted ? Color.accentColor.opacity(0.15) : Color.clear)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(model.items) { ItemView(item: $0) }
                    }.padding(16)
                }
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
            for p in providers {
                p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                    var url: URL?
                    if let d = data as? Data { url = URL(dataRepresentation: d, relativeTo: nil) }
                    else if let u = data as? URL { url = u }
                    if let url = url { DispatchQueue.main.async { model.add(urls: [url]) } }
                }
            }
            return true
        }
    }
    var dropZone: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.down.doc.fill").font(.system(size: 54)).foregroundColor(targeted ? .accentColor : .secondary)
            Text("把音樂檔拖到這裡").font(.title2.bold())
            Text("FLAC · WAV · AIFF · ALAC · MP3 · AAC　（可拖入多個檔案或資料夾）").foregroundColor(.secondary)
            Button("或選擇檔案…") { model.open() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 18).strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [8])))
    }
}

struct ItemView: View {
    let item: Item
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch item.state {
            case .analyzing:
                HStack { ProgressView().controlSize(.small); Text("分析中… \(item.url.lastPathComponent)") }
            case .failed(let m):
                Label(item.url.lastPathComponent, systemImage: "xmark.octagon.fill").foregroundColor(.red)
                Text(m).font(.caption).foregroundColor(.secondary)
            case .done(let r): ReportView(r: r)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.25)))
    }
}

func fmtTime(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

struct ReportView: View {
    let r: AudioReport
    var color: Color {
        switch r.verdict { case .genuine, .standard: return .green; case .fakeHiRes, .lossyTranscode: return .red; case .lossyFormat: return .orange }
    }
    var specs: [(String, String)] {
        var a: [(String, String)] = [
            ("格式", "\(r.container) / \(r.codec)"),
            ("取樣率", String(format: "%g kHz", r.sampleRate / 1000)),
            ("位元深度", r.declaredBits.map { "\($0) bit" } ?? "—"),
            ("聲道", r.channels == 1 ? "單聲道" : (r.channels == 2 ? "立體聲" : "\(r.channels) 聲道")),
            ("時長", fmtTime(r.duration)),
            ("檔案大小", ByteCountFormatter.string(fromByteCount: r.fileSize, countStyle: .file)),
            ("平均位元率", String(format: "%.0f kbps", r.bitrateKbps)),
        ]
        if let e = r.effectiveBits, r.codec != "MP3", r.codec != "AAC" { a.append(("實際位元深度", "\(e) bit")) }
        if let p = r.peakDB { a.append(("峰值", String(format: "%.1f dBFS", p))) }
        if let c = r.cutoffHz { a.append(("頻譜上限", String(format: "%.1f kHz", c / 1000))) }
        return a
    }
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(r.fileName).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(r.path).font(.caption2).foregroundColor(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Label(r.verdict.title, systemImage: r.verdict.icon)
                .font(.subheadline.bold()).foregroundColor(color)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(color.opacity(0.15)))
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(specs, id: \.0) { s in
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.0).font(.caption).foregroundColor(.secondary)
                    Text(s.1).font(.system(.body, design: .rounded).weight(.medium))
                }
            }
        }
        TagsView(r: r)
        SpectrogramView(r: r)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(r.findings.enumerated()), id: \.offset) { _, f in
                Text("• " + f).font(.callout).foregroundColor(f.hasPrefix("※") ? .secondary : .primary)
            }
        }
    }
}

struct SpectrogramView: View {
    let r: AudioReport
    var body: some View {
        let nyq = r.sampleRate / 2 / 1000
        HStack(alignment: .top, spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    if let img = r.spectrogram {
                        Image(decorative: img, scale: 1).resizable().interpolation(.high)
                    }
                    Canvas { ctx, size in
                        // grid + labels
                        let step: Double = nyq > 40 ? 10 : (nyq > 20 ? 5 : 4)
                        var f = step
                        while f < nyq {
                            let y = size.height * (1 - f / nyq)
                            var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                            ctx.stroke(p, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
                            ctx.draw(Text("\(Int(f))k").font(.system(size: 9)).foregroundColor(.white.opacity(0.8)), at: CGPoint(x: 14, y: y - 6))
                            f += step
                        }
                        if nyq > 22.5 {
                            let y = size.height * (1 - 22.05 / nyq)
                            var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                            ctx.stroke(p, with: .color(.cyan.opacity(0.9)), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                            ctx.draw(Text("CD 22.05k").font(.system(size: 9, weight: .bold)).foregroundColor(.cyan), at: CGPoint(x: size.width - 36, y: y - 7))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(height: 200)
        }
        .overlay(alignment: .bottomLeading) { Text("頻譜圖（縱軸頻率 0–\(String(format: "%g", nyq)) kHz，橫軸時間）").font(.system(size: 9)).foregroundColor(.white.opacity(0.7)).padding(4) }
    }
}

struct TagsView: View {
    let r: AudioReport
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("標籤").font(.caption.bold()).foregroundColor(.secondary)
                if r.tagSuspect { Label("疑似亂碼", systemImage: "exclamationmark.triangle.fill").font(.caption.bold()).foregroundColor(.red) }
            }
            if r.tags.isEmpty {
                Text("沒有讀到標籤").font(.callout).foregroundColor(.orange)
            } else {
                ForEach(r.tags, id: \.0) { t in
                    let bad = Analyzer.looksGarbled(t.1)
                    HStack(alignment: .top) {
                        Text(t.0).foregroundColor(.secondary).frame(width: 70, alignment: .leading)
                        Text(t.1).textSelection(.enabled).foregroundColor(bad ? .red : .primary)
                        if bad { Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.red) }
                    }.font(.callout)
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill((r.tagSuspect ? Color.red : Color.secondary).opacity(0.08)))
    }
}
