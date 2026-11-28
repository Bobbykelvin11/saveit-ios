// Box-only smoke test: resolves real links with the same Resolver the app uses,
// then fetches the first 64 KB of each item to prove the media URL really serves a file.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SaveItCore

func head(_ item: MediaItem, _ u: URL) async -> String {
    var r = URLRequest(url: u)
    r.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
    r.setValue(item.headers["User-Agent"] ?? Resolver.safariUA, forHTTPHeaderField: "User-Agent")
    item.headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
    guard let (d, resp) = try? await URLSession.shared.data(for: r), let h = resp as? HTTPURLResponse else { return "fetch failed" }
    let ext = Parsers.fileExtension(mime: h.value(forHTTPHeaderField: "Content-Type"), head: d, url: u, kind: item.kind)
    let total = h.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.map(String.init) ?? h.value(forHTTPHeaderField: "Content-Length") ?? "?"
    return "HTTP \(h.statusCode) \(ext) total=\(total) bytes\(Parsers.looksLikeHTML(d) ? " (HTML!)" : "")"
}

let links = CommandLine.arguments.dropFirst()
let resolver = Resolver(config: ResolverConfig())
resolver.log = { print("   ", $0) }
for raw in links {
    guard let u = LinkDetector.firstURL(in: raw) else { print("no url in", raw); continue }
    print("==", u.absoluteString, "[\(LinkDetector.platform(of: u).displayName)]")
    do {
        let r = try await resolver.resolve(u)
        print("  OK via \(r.source): \(r.items.count) item(s)")
        for i in r.items {
            print("   -", i.kind.rawValue, i.url.absoluteString.prefix(90))
            print("     media:", await head(i, i.url))
            if let a = i.audioURL { print("     audio:", await head(i, a)) }
        }
    } catch {
        print("  FAIL:", error.localizedDescription)
    }
}
