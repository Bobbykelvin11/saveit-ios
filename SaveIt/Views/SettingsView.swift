import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var newInstance = ""
    @State private var finding = false
    @State private var findResult: String?
    @State private var testing = false
    @State private var testResult: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Default quality", selection: $settings.quality) {
                        ForEach(Quality.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Auto-download copied links", isOn: $settings.autoClipboard)
                } footer: {
                    Text("With auto-download on, opening SaveIt downloads a link you just copied. iOS may ask \"Allow Paste\"; choose Allow in Settings › SaveIt › Paste from Other Apps to stop the prompt.")
                }

                Section {
                    TextField("https://your-cobalt-server.com", text: $settings.customServer)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    SecureField("API key (optional)", text: $settings.customKey)
                    if !settings.customServer.isEmpty {
                        Button {
                            Task { await test() }
                        } label: { HStack { Text("Test my server"); if testing { Spacer(); ProgressView() } } }
                        if let testResult { Text(testResult).font(.footnote).foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("Your own server")
                } footer: {
                    Text("Optional. A self-hosted cobalt server (github.com/imputnet/cobalt) is tried first and is the most reliable for YouTube and Instagram.")
                }

                Section {
                    ForEach(settings.cobaltInstances, id: \.self) { s in
                        Text(URL(string: s)?.host ?? s).font(.callout.monospaced())
                    }
                    .onDelete { settings.cobaltInstances.remove(atOffsets: $0) }
                    .onMove { settings.cobaltInstances.move(fromOffsets: $0, toOffset: $1) }
                    HStack {
                        TextField("Add server URL", text: $newInstance)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        Button("Add") {
                            if settings.addInstance(newInstance) { newInstance = "" }
                        }.disabled(newInstance.isEmpty)
                    }
                    Button {
                        Task { await find() }
                    } label: { HStack { Text("Find more public servers"); if finding { Spacer(); ProgressView() } } }
                    if let findResult { Text(findResult).font(.footnote).foregroundStyle(.secondary) }
                    Button("Reset to defaults", role: .destructive) { settings.resetInstances() }
                } header: {
                    Text("Public cobalt servers")
                } footer: {
                    Text("Free community servers that need no key. They're run by volunteers and can go down; SaveIt tries each in order and moves the one that works to the top. Swipe to delete.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                    Text("SaveIt only downloads public posts. Private, login-only, DRM-protected (Netflix and similar) and paid content is not supported.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .navigationBarLeading) { EditButton() }
            }
        }
    }

    private func find() async {
        finding = true
        defer { finding = false }
        let found = await Resolver(config: settings.resolverConfig()).discoverInstances()
        var added = 0
        for s in found.prefix(10) where settings.addInstance(s) { added += 1 }
        findResult = found.isEmpty ? "Couldn't load the public list right now." : "Added \(added) new server(s)."
    }

    private func test() async {
        testing = true
        defer { testing = false }
        var cfg = settings.resolverConfig()
        cfg.cobaltInstances = []
        let r = Resolver(config: cfg)
        do {
            let res = try await r.resolve(URL(string: "https://www.tiktok.com/@scout2015/video/6718335390845095173")!, skipping: ["tikwm", "web page", "browser"])
            testResult = "Works ✓ (\(res.source))"
        } catch {
            testResult = "Didn't work: \(error.localizedDescription)"
        }
    }
}

struct HowToView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Share from any app") {
                    step(1, "Open the post in TikTok, Instagram, X, YouTube, Facebook, Reddit, Pinterest…")
                    step(2, "Tap Share, then More (or the ••• row of apps).")
                    step(3, "Pick SaveIt. The first time, tap Edit Actions / More and turn SaveIt on, and drag it to the front.")
                    step(4, "It downloads and saves to Photos right there. Big videos open SaveIt to finish.")
                }
                Section("Or paste a link") {
                    step(1, "Copy the link (Share › Copy link).")
                    step(2, "Open SaveIt and tap Paste, or tap the \"Link copied\" banner.")
                }
                Section("Good to know") {
                    Text("• Carousels save every photo and video.\n• Best quality is the default; change it at the top.\n• YouTube HD is joined from separate video and audio on your iPhone.\n• Private or login-only posts can't be downloaded.\n• If a site stops working, add another server in Settings.")
                        .font(.subheadline)
                }
            }
            .navigationTitle("How to use")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.caption.weight(.bold)).foregroundStyle(.white)
                .frame(width: 22, height: 22).background(Brand.gradient, in: Circle())
            Text(text).font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}
