import SwiftUI

@MainActor
final class StoriesModel: ObservableObject {
    @Published var platform: StoryPlatform = .instagram
    @Published var username = ""
    @Published var loading = false
    @Published var feed: StoryFeed?
    @Published var error: String?
    @Published var selected: Set<String> = []
    @Published var igSignedIn = InstagramSession.isSignedIn
    private var lastPlatform: StoryPlatform = .instagram

    func refreshSession() { igSignedIn = InstagramSession.isSignedIn }

    func signOut() {
        InstagramSession.clear()
        refreshSession()
        if platform == .instagram { feed = nil }
    }

    func load() {
        let name = StoryLink.cleanUsername(username)
        guard StoryLink.isValidUsername(name) else { error = "Type a username, like nasa."; return }
        username = name
        error = nil
        feed = nil
        selected = []
        loading = true
        lastPlatform = platform
        let client = StoryClient(instagramCookies: InstagramSession.cookieHeader())
        let p = platform
        Task {
            do {
                let f = try await client.feed(p, username: name)
                feed = f
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if let e = error as? StoryError, e == .sessionExpired { InstagramSession.clear(); refreshSession() }
            }
            loading = false
        }
    }

    var feedPlatform: StoryPlatform { lastPlatform }

    func sourceURL(_ user: String) -> URL {
        switch lastPlatform {
        case .instagram: return URL(string: "https://www.instagram.com/\(user)/")!
        case .snapchat: return URL(string: "https://www.snapchat.com/@\(user)")!
        case .tiktok: return URL(string: "https://www.tiktok.com/@\(user)")!
        }
    }
}

struct StoriesView: View {
    @EnvironmentObject var manager: DownloadManager
    @StateObject private var model = StoriesModel()
    @State private var showLogin = false
    @State private var openHighlight: Highlight?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    searchCard
                    if model.platform == .instagram { accountCard }
                    ForEach(manager.jobs) { JobRow(job: $0) }
                    if model.loading { ProgressView("Loading stories…").padding(.top, 20) }
                    if let e = model.error { errorCard(e) }
                    if let feed = model.feed { feedSection(feed) }
                    if model.feed == nil && !model.loading && model.error == nil { hint }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Stories")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showLogin) { InstagramLoginView { model.refreshSession() } }
            .sheet(item: $openHighlight) { h in
                if let feed = model.feed { HighlightSheet(highlight: h, feed: feed, platform: model.feedPlatform, sourceURL: model.sourceURL(feed.user.username)) }
            }
        }
    }

    // MARK: pieces

    private var searchCard: some View {
        VStack(spacing: 12) {
            Picker("Platform", selection: $model.platform) {
                ForEach(StoryPlatform.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: model.platform) { _ in model.feed = nil; model.error = nil }

            HStack(spacing: 8) {
                Image(systemName: "at").foregroundStyle(.secondary)
                TextField("Username", text: $model.username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search).focused($focused)
                    .onSubmit { focused = false; model.load() }
                if !model.username.isEmpty {
                    Button { model.username = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                }
            }
            .padding(12)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button { focused = false; model.load() } label: {
                Label("Show stories", systemImage: "magnifyingglass").font(.headline)
                    .frame(maxWidth: .infinity).padding(.vertical, 12).foregroundStyle(.white)
                    .background(Brand.gradient, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(model.loading)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var accountCard: some View {
        HStack(spacing: 12) {
            Image(systemName: model.igSignedIn ? "checkmark.seal.fill" : "person.crop.circle.badge.exclamationmark")
                .font(.title2).foregroundStyle(model.igSignedIn ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.igSignedIn ? "Signed in to Instagram" : "Instagram needs your sign-in").font(.subheadline.weight(.semibold))
                Text(model.igSignedIn ? "Your own account, stored only on this iPhone. Private accounts work only if you follow them."
                                      : "Instagram no longer shows stories to anonymous visitors. Sign in with your own account to save stories you can see.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if model.igSignedIn {
                Button("Sign out") { model.signOut() }.font(.caption.weight(.semibold)).buttonStyle(.bordered)
            } else {
                Button("Sign in") { showLogin = true }.font(.caption.weight(.semibold)).buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func errorCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.subheadline)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var hint: some View {
        VStack(spacing: 8) {
            Image(systemName: "circle.dashed.inset.filled").font(.system(size: 36)).foregroundStyle(.tertiary)
            Text("Type a username to see their current stories").font(.subheadline).foregroundStyle(.secondary)
            Text("Snapchat and TikTok work without signing in. Instagram needs your own sign-in. You can also share a story link (instagram.com/stories/…) to SaveIt.")
                .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
        }
        .padding(.top, 24)
    }

    @ViewBuilder private func feedSection(_ feed: StoryFeed) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AsyncImage(url: feed.user.avatar) { $0.resizable().scaledToFill() } placeholder: { Color(.tertiarySystemFill) }
                    .frame(width: 48, height: 48).clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(feed.user.name ?? "@\(feed.user.username)").font(.headline)
                    Text("@\(feed.user.username)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            if feed.entries.isEmpty {
                Text(feed.notice ?? "No story is up right now.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("Story · \(feed.entries.count)").font(.headline)
                    Spacer()
                    if !model.selected.isEmpty {
                        Button("Save \(model.selected.count) selected") { save(feed.entries.filter { model.selected.contains($0.id) }, feed: feed) }
                            .font(.subheadline.weight(.semibold)).buttonStyle(.bordered)
                    }
                    Button { save(feed.entries, feed: feed) } label: { Label("Save all", systemImage: "arrow.down.circle.fill").font(.subheadline.weight(.semibold)) }
                        .buttonStyle(.borderedProminent)
                }
                StoryGrid(entries: feed.entries, selection: $model.selected)
            }

            if !feed.highlights.isEmpty {
                Text("Highlights · \(feed.highlights.count)").font(.headline).padding(.top, 4)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(feed.highlights) { h in
                            Button { openHighlight = h } label: {
                                VStack(spacing: 6) {
                                    AsyncImage(url: h.cover) { $0.resizable().scaledToFill() } placeholder: { Color(.tertiarySystemFill) }
                                        .frame(width: 64, height: 64).clipShape(Circle())
                                        .overlay(Circle().stroke(Brand.accent.opacity(0.5), lineWidth: 2))
                                    Text(h.title).font(.caption).lineLimit(1).frame(width: 72)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func save(_ entries: [StoryEntry], feed: StoryFeed) {
        manager.startStories(entries.map(\.item), title: "@\(feed.user.username) story", platform: model.feedPlatform.platform, source: model.sourceURL(feed.user.username))
        model.selected = []
    }
}

struct StoryGrid: View {
    let entries: [StoryEntry]
    @Binding var selection: Set<String>
    private let cols = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    var body: some View {
        LazyVGrid(columns: cols, spacing: 6) {
            ForEach(entries) { e in
                Button {
                    if selection.contains(e.id) { selection.remove(e.id) } else { selection.insert(e.id) }
                } label: {
                    Color(.tertiarySystemFill)
                        .aspectRatio(0.6, contentMode: .fit)
                        .overlay {
                            AsyncImage(url: e.item.thumbnail) { $0.resizable().scaledToFill() } placeholder: {
                                Image(systemName: e.item.kind == .video ? "play.fill" : "photo").foregroundStyle(.secondary)
                            }
                        }
                        .overlay(alignment: .bottomLeading) {
                            if e.item.kind == .video {
                                Image(systemName: "play.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                    .padding(5).background(.black.opacity(0.5), in: Capsule()).padding(5)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if let d = e.date {
                                Text(d, style: .relative).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 5).padding(.vertical, 2).background(.black.opacity(0.5), in: Capsule()).padding(5)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: selection.contains(e.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection.contains(e.id) ? Brand.accent : .white.opacity(0.9))
                                .background(Circle().fill(.black.opacity(selection.contains(e.id) ? 0 : 0.25)))
                                .padding(5)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct HighlightSheet: View {
    @EnvironmentObject var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    let highlight: Highlight
    let feed: StoryFeed
    let platform: StoryPlatform
    let sourceURL: URL
    @State private var entries: [StoryEntry]?
    @State private var error: String?
    @State private var selection: Set<String> = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let entries {
                        HStack {
                            Text("\(entries.count) item\(entries.count == 1 ? "" : "s")").font(.headline)
                            Spacer()
                            if !selection.isEmpty {
                                Button("Save \(selection.count)") { save(entries.filter { selection.contains($0.id) }) }.buttonStyle(.bordered)
                            }
                            Button { save(entries) } label: { Label("Save all", systemImage: "arrow.down.circle.fill") }.buttonStyle(.borderedProminent)
                        }
                        StoryGrid(entries: entries, selection: $selection)
                    } else if let error {
                        Text(error).font(.subheadline).foregroundStyle(.orange)
                    } else {
                        ProgressView("Loading highlight…").padding(.top, 30)
                    }
                }
                .padding(16)
            }
            .navigationTitle(highlight.title.isEmpty ? "Highlight" : highlight.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.large])
        .task { await load() }
    }

    private func load() async {
        do {
            let client = StoryClient(instagramCookies: InstagramSession.cookieHeader())
            entries = try await client.highlightEntries(highlight)
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func save(_ list: [StoryEntry]) {
        manager.startStories(list.map(\.item), title: "@\(feed.user.username) – \(highlight.title)", platform: platform.platform, source: sourceURL)
        dismiss()
    }
}
