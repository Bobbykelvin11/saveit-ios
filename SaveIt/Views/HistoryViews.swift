import SwiftUI
import UIKit

struct HistoryGrid: View {
    @ObservedObject var history: HistoryStore
    var onTap: (HistoryItem) -> Void
    private let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        if history.items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 34)).foregroundStyle(.tertiary)
                Text("Your downloads show up here").font(.subheadline).foregroundStyle(.secondary)
                Text("Tip: in TikTok, Instagram or X tap Share › More › SaveIt.").font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        } else {
            LazyVGrid(columns: cols, spacing: 8) {
                ForEach(history.items) { item in
                    Button { onTap(item) } label: { HistoryCell(item: item, thumb: history.thumbURL(item)) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { UIPasteboard.general.url = item.sourceURL } label: { Label("Copy link", systemImage: "doc.on.doc") }
                            Button(role: .destructive) { history.remove(item) } label: { Label("Remove", systemImage: "trash") }
                        }
                }
            }
        }
    }
}

struct HistoryCell: View {
    let item: HistoryItem
    let thumb: URL?

    var body: some View {
        Color(.tertiarySystemFill)
            .aspectRatio(0.75, contentMode: .fit)
            .overlay {
                if let thumb, let img = UIImage(contentsOfFile: thumb.path) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: item.platform.symbol).font(.title2).foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .topLeading) {
                Image(systemName: item.platform.symbol)
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .padding(5).background(.black.opacity(0.45), in: Circle()).padding(6)
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 3) {
                    if item.count > 1 { Text("\(item.count)").font(.system(size: 10, weight: .bold)) }
                    Image(systemName: item.kind == .video ? "play.fill" : (item.count > 1 ? "square.on.square" : "photo"))
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(.black.opacity(0.45), in: Capsule())
                .padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct HistoryDetailView: View {
    @EnvironmentObject var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    let item: HistoryItem

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let t = manager.history.thumbURL(item), let img = UIImage(contentsOfFile: t.path) {
                        Image(uiImage: img).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 280)
                            .clipShape(RoundedRectangle(cornerRadius: 12)).listRowInsets(EdgeInsets())
                    }
                }
                Section {
                    LabeledContent("From", value: item.platform.displayName)
                    LabeledContent("Saved", value: item.date.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Items", value: "\(item.count)")
                    LabeledContent("Found by", value: item.resolver)
                    if let title = item.title, !title.isEmpty { Text(title).font(.footnote).foregroundStyle(.secondary).lineLimit(6) }
                }
                Section {
                    Button { if let u = URL(string: "photos-redirect://") { UIApplication.shared.open(u) } } label: { Label("Open Photos", systemImage: "photo.on.rectangle") }
                    Button { manager.start(item.sourceURL); dismiss() } label: { Label("Download again", systemImage: "arrow.down.circle") }
                    Button { UIApplication.shared.open(item.sourceURL) } label: { Label("Open original post", systemImage: "safari") }
                    ShareLink(item: item.sourceURL) { Label("Share link", systemImage: "square.and.arrow.up") }
                    Button { UIPasteboard.general.url = item.sourceURL } label: { Label("Copy link", systemImage: "doc.on.doc") }
                }
                Section {
                    Button(role: .destructive) { manager.history.remove(item); dismiss() } label: { Label("Remove from history", systemImage: "trash") }
                }
            }
            .navigationTitle(item.kind == .video ? "Video" : "Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
