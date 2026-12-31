import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum AppTheme: String {
    case light, dark
}

enum L10n {
    static func tbHint(_ lang: AppLanguage) -> String { lang == .en ? "Drop more audio files or folders" : "拖入更多音樂檔或資料夾" }
    static func open(_ lang: AppLanguage) -> String { lang == .en ? "Open…" : "開啟…" }
    static func clear(_ lang: AppLanguage) -> String { lang == .en ? "Clear" : "清除" }
    static func langBtn(_ lang: AppLanguage) -> String { lang == .en ? "中文" : "EN" }
    static func langTip(_ lang: AppLanguage) -> String { lang == .en ? "切換為繁體中文" : "Switch to English" }
    static func themeLabel(_ lang: AppLanguage, targetIsLight: Bool) -> String {
        if lang == .en { return targetIsLight ? "Light" : "Dark" }
        return targetIsLight ? "淺色" : "深色"
    }
    static func themeTip(_ lang: AppLanguage, targetIsLight: Bool) -> String {
        if lang == .en { return targetIsLight ? "Switch to Light Mode" : "Switch to Dark Mode" }
        return targetIsLight ? "切換為淺色模式" : "切換為深色模式"
    }
    static func dropTitle(_ lang: AppLanguage) -> String { lang == .en ? "Drop audio files here" : "把音樂檔拖到這裡" }
    static func dropSub(_ lang: AppLanguage) -> String {
        lang == .en
            ? "FLAC · WAV · AIFF · ALAC · MP3 · AAC  (Files or folders supported)"
            : "FLAC · WAV · AIFF · ALAC · MP3 · AAC　（可拖入多個檔案或資料夾）"
    }
    static func dropBtn(_ lang: AppLanguage) -> String { lang == .en ? "Or Choose Files…" : "或選擇檔案…" }
    static func analyzing(_ lang: AppLanguage, name: String) -> String {
        lang == .en ? "Analyzing… \(name)" : "分析中… \(name)"
    }
    static func specFormat(_ lang: AppLanguage) -> String { lang == .en ? "Format" : "格式" }
    static func specSampleRate(_ lang: AppLanguage) -> String { lang == .en ? "Sample Rate" : "取樣率" }
    static func specBitDepth(_ lang: AppLanguage) -> String { lang == .en ? "Bit Depth" : "位元深度" }
    static func specChannels(_ lang: AppLanguage) -> String { lang == .en ? "Channels" : "聲道" }
    static func specDuration(_ lang: AppLanguage) -> String { lang == .en ? "Duration" : "時長" }
    static func specFileSize(_ lang: AppLanguage) -> String { lang == .en ? "File Size" : "檔案大小" }
    static func specBitrate(_ lang: AppLanguage) -> String { lang == .en ? "Avg Bitrate" : "平均位元率" }
    static func specEffBits(_ lang: AppLanguage) -> String { lang == .en ? "Effective Depth" : "實際位元深度" }
    static func specPeak(_ lang: AppLanguage) -> String { lang == .en ? "Peak" : "峰值" }
    static func specCutoff(_ lang: AppLanguage) -> String { lang == .en ? "Freq Ceiling" : "頻譜上限" }
    static func channels(_ lang: AppLanguage, count: Int) -> String {
        if count == 1 { return lang == .en ? "Mono" : "單聲道" }
        if count == 2 { return lang == .en ? "Stereo" : "立體聲" }
        return lang == .en ? "\(count) ch" : "\(count) 聲道"
    }
    static func tagsTitle(_ lang: AppLanguage) -> String { lang == .en ? "Tags" : "標籤" }
    static func tagsGarbled(_ lang: AppLanguage) -> String { lang == .en ? "Possible Mojibake" : "疑似亂碼" }
    static func tagsEmpty(_ lang: AppLanguage) -> String { lang == .en ? "No tags found" : "沒有讀到標籤" }
    static func repairSuggestions(_ lang: AppLanguage) -> String { lang == .en ? "Select fix:" : "勾選修復：" }
    static func applySelected(_ lang: AppLanguage, count: Int) -> String {
        lang == .en ? "Apply (\(count))" : "套用所選 (\(count))"
    }
    static func copy(_ lang: AppLanguage) -> String { lang == .en ? "Copy" : "複製" }
    static func copied(_ lang: AppLanguage) -> String { lang == .en ? "Copied" : "已複製" }
    static func writeModeNew(_ lang: AppLanguage) -> String { lang == .en ? "Save New Copy" : "另存新檔" }
    static func writeModeOverwrite(_ lang: AppLanguage) -> String { lang == .en ? "Overwrite Original" : "覆蓋原檔" }
    static func repairReadOnly(_ lang: AppLanguage) -> String {
        lang == .en ? "Copy only (write-back supports FLAC & MP3)" : "僅供複製（寫回目前支援 FLAC / MP3）"
    }
    static func revealInFinder(_ lang: AppLanguage) -> String { lang == .en ? "Show in Finder" : "在 Finder 顯示" }
    static func confirmTitle(_ lang: AppLanguage, mode: TagWriteMode) -> String {
        if mode == .newFile { return lang == .en ? "Save repaired copy?" : "確定要另存修復後的新檔？" }
        return lang == .en ? "Overwrite original file?" : "確定要直接覆蓋原檔？"
    }
    static func confirmBtn(_ lang: AppLanguage, mode: TagWriteMode) -> String {
        if mode == .newFile { return lang == .en ? "Save Copy" : "另存新檔" }
        return lang == .en ? "Overwrite" : "覆蓋寫入"
    }
    static func cancel(_ lang: AppLanguage) -> String { lang == .en ? "Cancel" : "取消" }
    static func savedBanner(_ lang: AppLanguage, name: String, mode: TagWriteMode) -> String {
        if mode == .newFile {
            return lang == .en ? "Saved repaired copy: \(name)" : "已另存修復檔：\(name)"
        }
        return lang == .en ? "Updated tags in: \(name)" : "已寫回更新標籤：\(name)"
    }
    static func repairFailed(_ lang: AppLanguage, msg: String) -> String {
        lang == .en ? "Repair failed: \(msg)" : "修復失敗：\(msg)"
    }
    static func specCaption(_ lang: AppLanguage, nyq: Double) -> String {
        let nyqStr = String(format: "%g", nyq)
        return lang == .en
            ? "Spectrogram (Y: 0–\(nyqStr) kHz, X: Time)  ·  Hover to inspect · Click to zoom"
            : "頻譜圖（縱軸 0–\(nyqStr) kHz，橫軸時間）· 滑鼠懸停看數值 · 點擊放大"
    }
    static func close(_ lang: AppLanguage) -> String { lang == .en ? "Close" : "關閉" }
}

enum ItemState { case analyzing, done(AudioReport), failed(AnalyzeErrorCode, String) }
struct Item: Identifiable { let id = UUID(); let url: URL; var state: ItemState = .analyzing }

final class Model: ObservableObject {
    @Published var items: [Item] = []
    @Published var theme: AppTheme
    @Published var lang: AppLanguage
    @Published var writeMode: TagWriteMode
    @Published var expandedReport: AudioReport? = nil
    static let exts: Set<String> = ["flac", "wav", "wave", "aif", "aiff", "aifc", "m4a", "mp3", "alac", "caf", "aac", "mp4"]

    private let queue: OperationQueue = {
        let q = OperationQueue(); q.maxConcurrentOperationCount = 2; q.qualityOfService = .userInitiated; return q
    }()
    private var generation = 0

    init() {
        let defaults = UserDefaults.standard
        if let savedTheme = defaults.string(forKey: "theme"), let t = AppTheme(rawValue: savedTheme) {
            theme = t
        } else {
            theme = defaults.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
        }
        if let savedLang = defaults.string(forKey: "language"), let l = AppLanguage(rawValue: savedLang) {
            lang = l
        } else {
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? ""
            lang = preferred.hasPrefix("zh") ? .zh : .en
        }
        if let savedMode = defaults.string(forKey: "tagWriteMode"), let m = TagWriteMode(rawValue: savedMode) {
            writeMode = m
        } else {
            writeMode = .newFile
        }
    }

    func setWriteMode(_ mode: TagWriteMode) {
        writeMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "tagWriteMode")
    }

    func applyTagRepair(itemID: UUID, url: URL, updates: [String: String], mode: TagWriteMode,
                        completion: @escaping (Result<URL, Error>) -> Void) {
        let ext = url.pathExtension.lowercased()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let outputURL: URL
                if ext == "flac" {
                    outputURL = try FLACMetadataWriter.writeTags(url: url, updates: updates, mode: mode)
                } else if ext == "mp3" {
                    outputURL = try ID3TagTool.writeTags(url: url, updates: updates, mode: mode)
                } else {
                    throw MetadataWriteError.coreFailed("Unsupported format for tag write-back: \(ext)")
                }

                let refreshed = mode == .overwrite ? Analyzer.readTagEntries(url: url) : nil
                DispatchQueue.main.async {
                    if let refreshed = refreshed, let self = self,
                       let idx = self.items.firstIndex(where: { $0.id == itemID }),
                       case .done(var r) = self.items[idx].state {
                        r.tagEntries = refreshed
                        r.tags = refreshed.map { ($0.key, $0.value) }
                        r.tagSuspect = refreshed.contains { $0.isGarbled }
                        self.items[idx].state = .done(r)
                    }
                    completion(.success(outputURL))
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func applyAppearance() {
        NSApp?.appearance = NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
    }

    func toggleTheme() {
        theme = theme == .dark ? .light : .dark
        UserDefaults.standard.set(theme.rawValue, forKey: "theme")
        applyAppearance()
    }

    func toggleLanguage() {
        lang = lang == .zh ? .en : .zh
        UserDefaults.standard.set(lang.rawValue, forKey: "language")
    }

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
                            do { st = .done(try Analyzer.analyze(url: it.url)) }
                            catch let e as AnalyzeError { st = .failed(e.code, e.detail.isEmpty ? e.msg : e.detail) }
                            catch { st = .failed(.unknown, "\(error)") }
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
                    for te in r.tagEntries where !te.candidates.isEmpty {
                        print("  REPAIR", te.rawKey, te.value, "->", te.candidates.map { "[\($0.encodingName)] \($0.text) (\($0.score))" }.joined(separator: " | "))
                    }
                    if ProcessInfo.processInfo.environment["DUMP"] != nil { print(stride(from: 0, to: 256, by: 8).map { String(format: "%.0f", r.bandsDB[$0]) }.joined(separator: " ")) } }
                catch { print(f, "ERR", error) }
            }
            exit(0)
        }
        if a.count >= 4 && a[1] == "--test-repair" {
            let mode: TagWriteMode = a[2] == "overwrite" ? .overwrite : .newFile
            let url = URL(fileURLWithPath: a[3])
            let entries = Analyzer.readTagEntries(url: url)
            var updates: [String: String] = [:]
            for e in entries where e.isGarbled {
                if let best = e.candidates.first { updates[e.rawKey] = best.text }
            }
            if updates.isEmpty { print("NO_REPAIR_NEEDED", url.lastPathComponent); exit(0) }
            do {
                let out: URL
                if url.pathExtension.lowercased() == "flac" {
                    out = try FLACMetadataWriter.writeTags(url: url, updates: updates, mode: mode)
                } else {
                    out = try ID3TagTool.writeTags(url: url, updates: updates, mode: mode)
                }
                print("REPAIRED_OK", out.path, updates)
            } catch {
                print("REPAIRED_ERR", error); exit(1)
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
        let lang = model.lang
        let targetIsLight = model.theme == .dark
        VStack(spacing: 0) {
            HStack {
                if !model.items.isEmpty {
                    Image(systemName: "waveform.circle.fill").foregroundColor(.accentColor)
                    Text(L10n.tbHint(lang)).foregroundColor(.secondary)
                    Spacer()
                    Button(L10n.open(lang)) { model.open() }
                    Button(L10n.clear(lang)) { model.clear() }
                } else {
                    Spacer()
                }
                Button(L10n.langBtn(lang)) { model.toggleLanguage() }
                    .help(L10n.langTip(lang))
                Button {
                    model.toggleTheme()
                } label: {
                    Label(
                        L10n.themeLabel(lang, targetIsLight: targetIsLight),
                        systemImage: targetIsLight ? "sun.max.fill" : "moon.fill"
                    )
                }
                .help(L10n.themeTip(lang, targetIsLight: targetIsLight))
            }
            .padding(10)
            .background(targeted && !model.items.isEmpty ? Color.accentColor.opacity(0.15) : Color.clear)

            if model.items.isEmpty {
                dropZone
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                    .padding(.top, 8)
            } else {
                Divider()
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(model.items) { ItemView(item: $0, lang: lang) }
                    }.padding(16)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(model.theme == .dark ? .dark : .light)
        .onAppear { model.applyAppearance() }
        .sheet(isPresented: Binding(
            get: { model.expandedReport != nil },
            set: { if !$0 { model.expandedReport = nil } }
        )) {
            if let rep = model.expandedReport {
                SpectrogramSheetView(r: rep, lang: lang) {
                    model.expandedReport = nil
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
        let lang = model.lang
        return VStack(spacing: 14) {
            Image(systemName: "arrow.down.doc.fill").font(.system(size: 54)).foregroundColor(targeted ? .accentColor : .secondary)
            Text(L10n.dropTitle(lang)).font(.title2.bold())
            Text(L10n.dropSub(lang)).foregroundColor(.secondary)
            Button(L10n.dropBtn(lang)) { model.open() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 18).strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [8])))
    }
}

struct ItemView: View {
    let item: Item
    let lang: AppLanguage
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch item.state {
            case .analyzing:
                HStack { ProgressView().controlSize(.small); Text(L10n.analyzing(lang, name: item.url.lastPathComponent)) }
            case .failed(let code, let detail):
                Label(item.url.lastPathComponent, systemImage: "xmark.octagon.fill").foregroundColor(.red)
                Text(AnalyzeError.format(code: code, detail: detail, lang: lang)).font(.caption).foregroundColor(.secondary)
            case .done(let r): ReportView(itemID: item.id, url: item.url, r: r, lang: lang)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.25)))
    }
}

func fmtTime(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

struct ReportView: View {
    let itemID: UUID
    let url: URL
    let r: AudioReport
    let lang: AppLanguage
    var color: Color {
        switch r.verdict {
        case .genuine, .standard: return .green
        case .fakeHiRes, .lossyTranscode: return .red
        case .lossyFormat, .needsReview: return .orange
        }
    }
    var specs: [(String, String)] {
        var a: [(String, String)] = [
            (L10n.specFormat(lang), "\(r.container) / \(r.codec)"),
            (L10n.specSampleRate(lang), String(format: "%g kHz", r.sampleRate / 1000)),
            (L10n.specBitDepth(lang), r.declaredBits.map { "\($0) bit" } ?? "—"),
            (L10n.specChannels(lang), L10n.channels(lang, count: r.channels)),
            (L10n.specDuration(lang), fmtTime(r.duration)),
            (L10n.specFileSize(lang), ByteCountFormatter.string(fromByteCount: r.fileSize, countStyle: .file)),
            (L10n.specBitrate(lang), String(format: "%.0f kbps", r.bitrateKbps)),
        ]
        if let e = r.effectiveBits, r.codec != "MP3", r.codec != "AAC" { a.append((L10n.specEffBits(lang), "\(e) bit")) }
        if let p = r.peakDB { a.append((L10n.specPeak(lang), String(format: "%.1f dBFS", p))) }
        if let c = r.cutoffHz { a.append((L10n.specCutoff(lang), String(format: "%.1f kHz", c / 1000))) }
        return a
    }
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(r.fileName).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(r.path).font(.caption2).foregroundColor(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Label(r.verdict.localizedTitle(lang), systemImage: r.verdict.icon)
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
        TagsView(itemID: itemID, url: url, r: r, lang: lang)
        SpectrogramView(r: r, lang: lang)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(Analyzer.formatFindings(for: r, lang: lang).enumerated()), id: \.offset) { _, f in
                Text("• " + f).font(.callout).foregroundColor((f.hasPrefix("※") || f.hasPrefix("Note:")) ? .secondary : .primary)
            }
        }
    }
}

struct SpectrogramView: View {
    @EnvironmentObject var model: Model
    let r: AudioReport
    let lang: AppLanguage
    var height: CGFloat = 200
    var allowExpand: Bool = true
    var showTimeAxis: Bool = false

    @State private var hoverPoint: CGPoint? = nil

    private func sampleReadout(at pt: CGPoint, size: CGSize) -> (freqKHz: Double, timeSec: Double, db: Float?)? {
        guard size.width > 0, size.height > 0 else { return nil }
        let nx = min(max(Double(pt.x / size.width), 0), 1)
        let ny = min(max(Double(pt.y / size.height), 0), 1)
        let nyq = r.sampleRate / 2 / 1000
        let freqKHz = (1 - ny) * nyq
        let timeSec = nx * r.duration
        var db: Float? = nil
        if !r.spectrogramCols.isEmpty {
            let ci = min(r.spectrogramCols.count - 1, max(0, Int(nx * Double(r.spectrogramCols.count))))
            let col = r.spectrogramCols[ci]
            if !col.isEmpty {
                let bi = min(col.count - 1, max(0, Int((1 - ny) * Double(col.count))))
                db = col[bi]
            }
        }
        return (freqKHz, timeSec, db)
    }

    var body: some View {
        let nyq = r.sampleRate / 2 / 1000
        VStack(alignment: .leading, spacing: 2) {
            GeometryReader { g in
                let size = g.size
                ZStack(alignment: .topLeading) {
                    if let img = r.spectrogram {
                        Image(decorative: img, scale: 1).resizable().interpolation(.high)
                    }
                    Canvas { ctx, sz in
                        let step: Double = nyq > 40 ? 10 : (nyq > 20 ? 5 : 4)
                        var f = step
                        while f < nyq {
                            let y = sz.height * (1 - f / nyq)
                            var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: sz.width, y: y))
                            ctx.stroke(p, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
                            ctx.draw(Text("\(Int(f))k").font(.system(size: allowExpand ? 9 : 11)).foregroundColor(.white.opacity(0.85)), at: CGPoint(x: allowExpand ? 14 : 20, y: y - 7))
                            f += step
                        }
                        if nyq > 22.5 {
                            let y = sz.height * (1 - 22.05 / nyq)
                            var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: sz.width, y: y))
                            ctx.stroke(p, with: .color(.cyan.opacity(0.9)), style: StrokeStyle(lineWidth: allowExpand ? 1 : 1.5, dash: [5, 4]))
                            ctx.draw(Text("CD 22.05k").font(.system(size: allowExpand ? 9 : 11, weight: .bold)).foregroundColor(.cyan), at: CGPoint(x: sz.width - (allowExpand ? 36 : 44), y: y - 8))
                        }
                        if let pt = hoverPoint {
                            var vx = Path(); vx.move(to: CGPoint(x: pt.x, y: 0)); vx.addLine(to: CGPoint(x: pt.x, y: sz.height))
                            var hy = Path(); hy.move(to: CGPoint(x: 0, y: pt.y)); hy.addLine(to: CGPoint(x: sz.width, y: pt.y))
                            ctx.stroke(vx, with: .color(.white.opacity(0.65)), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                            ctx.stroke(hy, with: .color(.white.opacity(0.65)), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                        }
                    }

                    if let pt = hoverPoint, let info = sampleReadout(at: pt, size: size) {
                        let dbStr = info.db.map { String(format: "%.1f dBFS", $0) } ?? "—"
                        let label = String(format: "%@  ·  %.2f kHz  ·  %@", fmtTime(info.timeSec), info.freqKHz, dbStr)
                        Text(label)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.78)))
                            .position(
                                x: min(max(pt.x + (pt.x > size.width * 0.62 ? -105 : 105), 100), max(100, size.width - 100)),
                                y: min(max(pt.y - 20, 14), max(14, size.height - 14))
                            )
                            .allowsHitTesting(false)
                    }

                    if allowExpand {
                        VStack {
                            Spacer()
                            HStack {
                                Text(L10n.specCaption(lang, nyq: nyq))
                                    .font(.system(size: 9))
                                    .foregroundColor(.white.opacity(0.78))
                                    .padding(4)
                                Spacer()
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.85))
                                    .padding(5)
                                    .background(Circle().fill(Color.black.opacity(0.45)))
                                    .padding(4)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc): hoverPoint = loc
                    case .ended: hoverPoint = nil
                    }
                }
                .onTapGesture {
                    if allowExpand { model.expandedReport = r }
                }
            }
            .frame(height: height)

            if showTimeAxis {
                HStack {
                    ForEach(0...5, id: \.self) { i in
                        Text(fmtTime(r.duration * Double(i) / 5.0))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                        if i < 5 { Spacer() }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }
}

struct SpectrogramSheetView: View {
    let r: AudioReport
    let lang: AppLanguage
    let onClose: () -> Void

    private var colorBarGradient: LinearGradient {
        LinearGradient(
            stops: Analyzer.stops.reversed().map { stop in
                Gradient.Stop(color: Color(red: Double(stop.1.0), green: Double(stop.1.1), blue: Double(stop.1.2)),
                              location: CGFloat(1.0 - stop.0))
            },
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.fileName).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(String(format: "%@ / %@ · %g kHz · %@", r.container, r.codec, r.sampleRate / 1000, fmtTime(r.duration)))
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button(L10n.close(lang)) { onClose() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack(alignment: .top, spacing: 10) {
                SpectrogramView(r: r, lang: lang, height: 420, allowExpand: false, showTimeAxis: true)
                VStack(spacing: 4) {
                    Text("-10").font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(colorBarGradient)
                        .frame(width: 14, height: 382)
                    Text("-130").font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary)
                    Text("dB").font(.system(size: 9)).foregroundColor(.secondary)
                }
            }
            Text(lang == .en
                 ? "Move mouse over the spectrogram to inspect exact time, frequency (kHz), and level (dBFS)."
                 : "移動滑鼠到頻譜圖上，可即時檢視精準時間、頻率 (kHz) 與能量 (dBFS)。")
                .font(.caption).foregroundColor(.secondary)
        }
        .padding(18)
        .frame(minWidth: 860, minHeight: 540)
    }
}

struct TagsView: View {
    @EnvironmentObject var model: Model
    let itemID: UUID
    let url: URL
    let r: AudioReport
    let lang: AppLanguage

    @State private var copiedText: String? = nil
    /// Selected repair candidate text per rawKey (pre-filled with #1 candidate).
    @State private var selectedFixes: [String: String] = [:]
    @State private var didInitSelection = false
    @State private var isWriting = false
    @State private var resultURL: URL? = nil
    @State private var resultMode: TagWriteMode = .newFile
    @State private var errorMsg: String? = nil

    private var entries: [TagEntry] {
        r.tagEntries.isEmpty
            ? r.tags.map { TagEntry(key: $0.0, rawKey: $0.0.uppercased(), value: $0.1, isGarbled: Analyzer.looksGarbled($0.1), candidates: []) }
            : r.tagEntries
    }

    private var hasAnySuggestions: Bool {
        entries.contains { $0.isGarbled && !$0.candidates.isEmpty }
    }

    private var activeUpdates: [String: String] {
        var u: [String: String] = [:]
        for e in entries where e.isGarbled && !e.candidates.isEmpty {
            if let chosen = selectedFixes[e.rawKey] {
                u[e.rawKey] = chosen
            }
        }
        return u
    }

    private func seedDefaultSelection() {
        guard !didInitSelection else { return }
        didInitSelection = true
        var defaults: [String: String] = [:]
        for e in entries where e.isGarbled {
            if let best = e.candidates.first {
                defaults[e.rawKey] = best.text
            }
        }
        selectedFixes = defaults
    }

    private func confirmAndApply() {
        let updates = activeUpdates
        guard !updates.isEmpty, !isWriting else { return }
        let mode = model.writeMode
        let lines = entries.compactMap { e -> String? in
            guard let chosen = updates[e.rawKey] else { return nil }
            return "\(Analyzer.tagLabel(e.key, lang: lang)): \(e.value) → \(chosen)"
        }

        // Present native AppKit NSAlert instead of SwiftUI .alert inside LazyVStack
        // to avoid the macOS SwiftUI modal presentation hang.
        let alert = NSAlert()
        alert.alertStyle = mode == .overwrite ? .warning : .informational
        alert.messageText = L10n.confirmTitle(lang, mode: mode)
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: L10n.confirmBtn(lang, mode: mode))
        alert.addButton(withTitle: L10n.cancel(lang))
        if mode == .overwrite {
            alert.buttons.first?.hasDestructiveAction = true
        }

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        isWriting = true
        errorMsg = nil
        resultURL = nil
        model.applyTagRepair(itemID: itemID, url: url, updates: updates, mode: mode) { res in
            isWriting = false
            switch res {
            case .success(let outURL):
                resultMode = mode
                resultURL = outURL
                if mode == .overwrite {
                    selectedFixes.removeAll()
                }
            case .failure(let err):
                errorMsg = err.localizedDescription
            }
        }
    }

    var body: some View {
        let updatesCount = activeUpdates.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(L10n.tagsTitle(lang)).font(.caption.bold()).foregroundColor(.secondary)
                if r.tagSuspect {
                    Label(L10n.tagsGarbled(lang), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold()).foregroundColor(.red)
                }
                Spacer()
                if hasAnySuggestions && r.canWriteTags {
                    HStack(spacing: 2) {
                        modeButton(.newFile, label: L10n.writeModeNew(lang))
                        modeButton(.overwrite, label: L10n.writeModeOverwrite(lang))
                    }
                    .padding(2)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.16)))

                    Button(L10n.applySelected(lang, count: updatesCount)) {
                        confirmAndApply()
                    }
                    .controlSize(.small)
                    .disabled(isWriting || updatesCount == 0)
                } else if hasAnySuggestions && !r.canWriteTags {
                    Text(L10n.repairReadOnly(lang)).font(.caption2).foregroundColor(.secondary)
                }
            }

            if entries.isEmpty {
                Text(L10n.tagsEmpty(lang)).font(.callout).foregroundColor(.orange)
            } else {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .top) {
                            Text(Analyzer.tagLabel(entry.key, lang: lang))
                                .foregroundColor(.secondary)
                                .frame(width: 92, alignment: .leading)
                            Text(entry.value)
                                .textSelection(.enabled)
                                .foregroundColor(entry.isGarbled ? .red : .primary)
                            if entry.isGarbled {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.red)
                            }
                        }
                        .font(.callout)

                        if entry.isGarbled && !entry.candidates.isEmpty {
                            HStack(alignment: .top, spacing: 6) {
                                Spacer().frame(width: 92)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(L10n.repairSuggestions(lang))
                                        .font(.caption2).foregroundColor(.secondary)
                                    ForEach(entry.candidates) { cand in
                                        let isSelected = selectedFixes[entry.rawKey] == cand.text
                                        HStack(spacing: 6) {
                                            if r.canWriteTags {
                                                Button {
                                                    if isSelected {
                                                        selectedFixes.removeValue(forKey: entry.rawKey)
                                                    } else {
                                                        selectedFixes[entry.rawKey] = cand.text
                                                    }
                                                } label: {
                                                    HStack(spacing: 6) {
                                                        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                                            .foregroundColor(isSelected ? .accentColor : .secondary)
                                                            .font(.callout)
                                                        Text(cand.encodingName)
                                                            .font(.caption2.bold())
                                                            .padding(.horizontal, 5).padding(.vertical, 1)
                                                            .background(Capsule().fill(Color.accentColor.opacity(isSelected ? 0.25 : 0.12)))
                                                        Text(cand.text)
                                                            .font(.callout)
                                                            .foregroundColor(.primary)
                                                    }
                                                }
                                                .buttonStyle(.plain)
                                            } else {
                                                Text(cand.encodingName)
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                                                Text(cand.text)
                                                    .font(.callout)
                                                    .textSelection(.enabled)
                                            }
                                            Button {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(cand.text, forType: .string)
                                                copiedText = cand.text
                                            } label: {
                                                Image(systemName: copiedText == cand.text ? "checkmark" : "doc.on.doc")
                                                    .font(.caption2)
                                            }
                                            .buttonStyle(.borderless)
                                            .help(L10n.copy(lang))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if isWriting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(lang == .en ? "Writing tags…" : "寫入標籤中…").font(.caption).foregroundColor(.secondary)
                }
            }
            if let outURL = resultURL {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                    Text(L10n.savedBanner(lang, name: outURL.lastPathComponent, mode: resultMode))
                        .font(.caption).foregroundColor(.green)
                    Button(L10n.revealInFinder(lang)) {
                        NSWorkspace.shared.activateFileViewerSelecting([outURL])
                    }
                    .controlSize(.mini)
                }
            }
            if let err = errorMsg {
                Label(L10n.repairFailed(lang, msg: err), systemImage: "xmark.octagon.fill")
                    .font(.caption).foregroundColor(.red)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill((r.tagSuspect ? Color.red : Color.secondary).opacity(0.08)))
        .onAppear { seedDefaultSelection() }
    }

    @ViewBuilder
    private func modeButton(_ mode: TagWriteMode, label: String) -> some View {
        let active = model.writeMode == mode
        Button {
            if model.writeMode != mode {
                model.setWriteMode(mode)
            }
        } label: {
            Text(label)
                .font(.caption.weight(active ? .semibold : .regular))
                .foregroundColor(active ? .white : .primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(active ? (mode == .overwrite ? Color.red.opacity(0.85) : Color.accentColor) : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }
}
