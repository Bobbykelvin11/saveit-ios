import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var manager: DownloadManager
    @EnvironmentObject var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @State private var input = ""
    @State private var showSettings = false
    @State private var showHelp = false
    @State private var clipboardHasLink = false
    @State private var lastChangeCount = UserDefaults.standard.integer(forKey: "lastPasteboardChange")
    @State private var selected: HistoryItem?
    @State private var inputError: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    hero
                    inputCard
                    if clipboardHasLink && !settings.autoClipboard { clipboardBanner }
                    if !manager.jobs.isEmpty { jobsSection }
                    historySection
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("SaveIt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showHelp = true } label: { Image(systemName: "questionmark.circle") }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView().environmentObject(settings) }
            .sheet(isPresented: $showHelp) { HowToView() }
            .sheet(item: $selected) { item in HistoryDetailView(item: item).environmentObject(manager) }
            .onChange(of: scenePhase) { phase in if phase == .active { checkClipboard() } }
            .onAppear { checkClipboard() }
        }
    }

    // MARK: sections

    private var hero: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Brand.gradient)
                Image(systemName: "arrow.down.to.line.compact").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
            }
            .frame(width: 56, height: 56)
            .shadow(color: Brand.accent.opacity(0.35), radius: 10, y: 5)
            VStack(alignment: .leading, spacing: 3) {
                Text("Save any video or photo").font(.title3.weight(.bold))
                Text("Share a link to SaveIt, or paste it below. It lands in Photos in HD.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
    }

    private var inputCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(.secondary)
                TextField("Paste a TikTok, Instagram, X, YouTube… link", text: $input)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($focused)
                    .onSubmit(go)
                if !input.isEmpty {
                    Button { input = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                }
            }
            .padding(12)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if let inputError {
                Text(inputError).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }

            Picker("Quality", selection: $settings.quality) {
                ForEach(Quality.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 10) {
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.joined(separator: " ")
                    Task { @MainActor in
                        input = LinkDetector.firstURL(in: text)?.absoluteString ?? text
                        go()
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
                .tint(Brand.accent2)

                Button(action: go) {
                    Label("Download", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundStyle(.white)
                        .background(Brand.gradient, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var clipboardBanner: some View {
        Button {
            if let s = UIPasteboard.general.string, let u = LinkDetector.firstURL(in: s) {
                markClipboardSeen()
                manager.start(u)
            }
            clipboardHasLink = false
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "doc.on.clipboard.fill").font(.title3).foregroundStyle(Brand.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Link copied").font(.subheadline.weight(.semibold))
                    Text("Tap to download it").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(Brand.accent)
            }
            .padding(14)
            .background(Brand.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var jobsSection: some View {
        VStack(spacing: 10) {
            ForEach(manager.jobs) { job in JobRow(job: job) }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent").font(.headline)
                Spacer()
                if !manager.history.items.isEmpty {
                    Menu {
                        Button(role: .destructive) { manager.history.clear() } label: { Label("Clear history", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle").foregroundStyle(.secondary) }
                }
            }
            HistoryGrid(history: manager.history) { selected = $0 }
        }
    }

    // MARK: actions

    private func go() {
        focused = false
        inputError = nil
        guard let u = LinkDetector.firstURL(in: input) else {
            inputError = input.isEmpty ? "Paste a link first." : "That doesn't look like a link."
            return
        }
        manager.start(u)
        input = ""
    }

    private func markClipboardSeen() {
        lastChangeCount = UIPasteboard.general.changeCount
        UserDefaults.standard.set(lastChangeCount, forKey: "lastPasteboardChange")
    }

    /// Detects a copied link without reading the clipboard (no paste prompt) unless auto-download is on.
    private func checkClipboard() {
        let pb = UIPasteboard.general
        guard pb.changeCount != lastChangeCount else { clipboardHasLink = false; return }
        let key = \UIPasteboard.DetectedValues.probableWebURL
        pb.detectPatterns(for: [key]) { result in
            let found = (try? result.get())?.contains(key) ?? false
            DispatchQueue.main.async {
                guard found else { clipboardHasLink = false; return }
                if settings.autoClipboard, let s = pb.string, let u = LinkDetector.firstURL(in: s) {
                    markClipboardSeen()
                    manager.start(u)
                } else {
                    withAnimation { clipboardHasLink = true }
                }
            }
        }
    }
}

struct JobRow: View {
    @EnvironmentObject var manager: DownloadManager
    let job: Job

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.status).font(.subheadline.weight(.semibold)).lineLimit(3)
                    Text(job.state == .done ? job.resultText : job.url.host ?? job.url.absoluteString)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                switch job.state {
                case .working, .queued:
                    Button { manager.cancel(job) } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                case .failed:
                    HStack(spacing: 6) {
                        Button { manager.retry(job) } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                        Button { manager.dismiss(job) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                    }
                case .done:
                    Button { if let u = URL(string: "photos-redirect://") { UIApplication.shared.open(u) } } label: { Text("Open Photos").font(.caption.weight(.semibold)) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
            if job.state == .working {
                if let p = job.progress {
                    ProgressView(value: min(max(p, 0), 1)).tint(Brand.accent)
                } else {
                    ProgressView().progressViewStyle(.linear).tint(Brand.accent)
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(.easeInOut(duration: 0.2), value: job.state)
    }

    @ViewBuilder private var icon: some View {
        ZStack {
            Circle().fill(color.opacity(0.15))
            Image(systemName: symbol).font(.system(size: 15, weight: .bold)).foregroundStyle(color)
        }
        .frame(width: 36, height: 36)
    }

    private var symbol: String {
        switch job.state {
        case .working: return job.platform.symbol
        case .queued: return "clock"
        case .done: return "checkmark"
        case .failed: return "exclamationmark"
        }
    }

    private var color: Color {
        switch job.state {
        case .working: return Brand.accent
        case .queued: return .secondary
        case .done: return .green
        case .failed: return .orange
        }
    }
}
