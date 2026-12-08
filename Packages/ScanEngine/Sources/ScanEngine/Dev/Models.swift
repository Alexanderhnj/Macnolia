import CryptoKit
import Foundation

/// One local AI model, wherever a tool keeps it.
public struct ModelEntry: Sendable, Identifiable, Hashable {
    public enum Source: String, Sendable, CaseIterable, Hashable {
        case ollama = "Ollama", lmStudio = "LM Studio", huggingFace = "Hugging Face", fluid = "Fluid", whisper = "Whisper"
        case gpt4all = "GPT4All", jan = "Jan"
    }

    public var id: String { path.path }
    public var name: String
    public var source: Source
    /// The folder or file to reveal.
    public var path: URL
    public var size: Int64
    public var lastUsed: Date?
    /// The largest weight file, used to find identical copies.
    public var weightFile: URL?
    public var format: String?

    /// A loose identity for spotting the same model in two tools: lower-case letters and
    /// digits of the base name, without quantisation, format and "instruct"-style words.
    public var familyKey: String { Self.familyKey(name) }

    /// Ollama's path is a tag's manifest: its weights are shared blobs that only `ollama rm`
    /// removes safely, so Ollama models are never removed by path.
    public var isRemovableByPath: Bool { source != .ollama }
    public var removalNote: String? { isRemovableByPath ? nil : "Remove with `ollama rm`" }

    public static func familyKey(_ name: String) -> String {
        var s = name.lowercased()
        if let slash = s.lastIndex(of: "/") { s = String(s[s.index(after: slash)...]) }
        s = s.replacingOccurrences(of: ":latest", with: "")
        let drop = [#"q\d(_k)?(_[msl])?"#, #"\bf(p)?16\b"#, #"\bbf16\b"#, #"\bgguf\b"#, #"\bmlx\b"#, #"\binstruct\b"#, #"\bchat\b"#,
                    #"\bit\b"#, #"\d+bit\b"#]
        for pattern in drop { s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression) }
        return s.filter { $0.isLetter || $0.isNumber }
    }
}

public struct ModelDuplicate: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        /// Byte-for-byte the same weights in two places.
        case identical = "Identical files"
        /// The same model under two tools, probably in different formats.
        case sameModel = "Same model"
    }

    public var id: String { members.map(\.id).sorted().joined(separator: "|") }
    public var kind: Kind
    public var members: [ModelEntry]
    /// What keeping only the largest copy would return.
    public var reclaimable: Int64 {
        let sizes = members.map(\.size).sorted(by: >)
        return sizes.dropFirst().reduce(0, +)
    }
}

/// Finds models in the folders each tool uses. Reads folder names, sizes, Ollama's manifests
/// (small JSON files) and, to compare candidates, the first and last megabyte of weight files.
public struct ModelLibrary: Sendable {
    public var home: URL

    public init(home: URL) {
        self.home = home
    }

    public func scan() -> [ModelEntry] {
        var out: [ModelEntry] = []
        out += ollama()
        for dir in ["~/.lmstudio/models", "~/.cache/lm-studio/models"] {
            out += folders(depth2: expand(dir), source: .lmStudio)
        }
        out += huggingFace()
        for dir in ["~/Library/Application Support/FluidIntelligence/Models", "~/Library/Application Support/FluidAudio/Models",
                    "~/Library/Application Support/FluidVoice/Models"] {
            out += folders(depth1: expand(dir), source: .fluid)
        }
        out += files(in: expand("~/.cache/whisper"), source: .whisper, extensions: ["pt", "bin"])
        out += files(in: expand("~/Library/Application Support/nomic.ai/GPT4All"), source: .gpt4all, extensions: ["gguf", "bin"])
        out += folders(depth1: expand("~/Library/Application Support/Jan/data/models"), source: .jan)
        return out.filter { $0.size > 0 }.sorted { $0.size > $1.size }
    }

    func expand(_ p: String) -> URL { home.appendingPathComponent(String(p.dropFirst(2))) }

    // Ollama: manifests/<registry>/<namespace>/<model>/<tag> list the blobs of each model.
    func ollama() -> [ModelEntry] {
        let root = expand("~/.ollama/models")
        let manifests = root.appendingPathComponent("manifests")
        guard let e = FileManager.default.enumerator(at: manifests, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [ModelEntry] = []
        for case let url as URL in e where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            guard let data = FileManager.default.contents(atPath: url.path), data.count < 64_000,
                  let parsed = Self.parseOllamaManifest(data) else { continue }
            let parts = url.pathComponents.suffix(3)   // namespace, model, tag
            let model = parts.dropFirst().first ?? url.lastPathComponent
            let namespace = parts.first ?? "library"
            let name = (namespace == "library" ? "" : namespace + "/") + model + ":" + url.lastPathComponent
            let weights = parsed.weightDigest.map { root.appendingPathComponent("blobs/" + $0.replacingOccurrences(of: ":", with: "-")) }
            out.append(ModelEntry(name: name, source: .ollama, path: url, size: parsed.size,
                                  lastUsed: weights.flatMap(Self.accessDate), weightFile: weights, format: "GGUF"))
        }
        return out
    }

    /// Total size of the layers and the digest of the model weights.
    public static func parseOllamaManifest(_ data: Data) -> (size: Int64, weightDigest: String?)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layers = obj["layers"] as? [[String: Any]] else { return nil }
        let size = layers.compactMap { ($0["size"] as? NSNumber)?.int64Value }.reduce(0, +)
        let weights = layers.first { ($0["mediaType"] as? String)?.hasSuffix(".model") == true }?["digest"] as? String
        return (size, weights)
    }

    func huggingFace() -> [ModelEntry] {
        let hub = expand("~/.cache/huggingface/hub")
        return (FS.childDirectories(hub) ?? []).compactMap { dir in
            let n = dir.lastPathComponent
            guard n.hasPrefix("models--") else { return nil }
            let name = n.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
            let blobs = dir.appendingPathComponent("blobs")
            return ModelEntry(name: name, source: .huggingFace, path: dir, size: DirectorySizer().measure(dir).allocated.bytes,
                              lastUsed: Self.newestAccess(in: blobs), weightFile: Self.largestFile(in: blobs), format: nil)
        }
    }

    func folders(depth1 root: URL, source: ModelEntry.Source) -> [ModelEntry] {
        (FS.childDirectories(root) ?? []).map { entry(dir: $0, name: $0.lastPathComponent, source: source) }
    }

    func folders(depth2 root: URL, source: ModelEntry.Source) -> [ModelEntry] {
        (FS.childDirectories(root) ?? []).flatMap { publisher in
            (FS.childDirectories(publisher) ?? []).map { entry(dir: $0, name: publisher.lastPathComponent + "/" + $0.lastPathComponent, source: source) }
        }
    }

    func entry(dir: URL, name: String, source: ModelEntry.Source) -> ModelEntry {
        let weight = Self.largestFile(in: dir)
        return ModelEntry(name: name, source: source, path: dir, size: DirectorySizer().measure(dir).allocated.bytes,
                          lastUsed: Self.newestAccess(in: dir), weightFile: weight,
                          format: weight.map { $0.pathExtension.uppercased() }.flatMap { $0.isEmpty ? nil : $0 })
    }

    func files(in dir: URL, source: ModelEntry.Source, extensions: Set<String>) -> [ModelEntry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) }.map { name in
            let url = dir.appendingPathComponent(name)
            let size = Int64(FS.lstatInfo(url.path)?.st_size ?? 0)
            return ModelEntry(name: (name as NSString).deletingPathExtension, source: source, path: url, size: size,
                              lastUsed: Self.accessDate(url), weightFile: url, format: (name as NSString).pathExtension.uppercased())
        }
    }

    static func accessDate(_ url: URL) -> Date? {
        guard let st = FS.lstatInfo(url.path) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(max(st.st_atimespec.tv_sec, st.st_mtimespec.tv_sec)))
    }

    static func newestAccess(in dir: URL) -> Date? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.compactMap { accessDate(dir.appendingPathComponent($0)) }.max()
    }

    static func largestFile(in dir: URL) -> URL? {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return nil }
        var best: (URL, Int)?
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true,
                  let size = v.fileSize else { continue }
            if size > (best?.1 ?? 0) { best = (url, size) }
        }
        return best?.0
    }

    /// Same weights (size and first and last megabyte match) or the same model under two tools.
    public static func duplicates(_ models: [ModelEntry], minimumSize: Int64 = 50_000_000,
                                  fingerprint: (URL) -> String? = Self.fingerprint) -> [ModelDuplicate] {
        var out: [ModelDuplicate] = []
        var claimed: Set<String> = []
        // One file is one copy, however many entries point at it: Ollama keeps a single blob
        // for every tag of a model, and hard links share their data. Such entries collapse to
        // their largest before anything is compared, so no copy is counted twice.
        let identity: (ModelEntry) -> String = { m in m.weightFile.flatMap(fileIdentity) ?? "path:" + m.id }
        func distinct(_ list: [ModelEntry]) -> [ModelEntry] {
            var seen: Set<String> = []
            return list.sorted { $0.size > $1.size }.filter { seen.insert(identity($0)).inserted }
        }
        // Identical weights.
        let withWeights = distinct(models.filter { $0.weightFile != nil && $0.size >= minimumSize })
        let bySize = Dictionary(grouping: withWeights) { m in m.weightFile.flatMap { FS.lstatInfo($0.path) }.map { Int64($0.st_size) } ?? -1 }
        for (size, group) in bySize where size > 0 && group.count > 1 {
            let byPrint = Dictionary(grouping: group) { fingerprint($0.weightFile!) ?? UUID().uuidString }
            for (_, same) in byPrint where same.count > 1 {
                out.append(ModelDuplicate(kind: .identical, members: same.sorted { $0.size > $1.size }))
                let files = Set(same.map(identity))
                claimed.formUnion(models.filter { files.contains(identity($0)) }.map(\.id))
            }
        }
        // Same model in different tools.
        let byFamily = Dictionary(grouping: distinct(models.filter { !claimed.contains($0.id) && $0.familyKey.count >= 4 }), by: \.familyKey)
        for (_, group) in byFamily where group.count > 1 && Set(group.map(\.source)).count > 1 {
            out.append(ModelDuplicate(kind: .sameModel, members: group.sorted { $0.size > $1.size }))
        }
        return out.sorted { $0.reclaimable > $1.reclaimable }
    }

    /// Device and inode of a file (following links), so two paths to one file are one copy.
    static func fileIdentity(_ url: URL) -> String? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return "\(st.st_dev):\(st.st_ino)"
    }

    /// SHA-256 of the first and last megabyte.
    public static func fingerprint(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let chunk = 1 << 20
        guard let head = try? h.read(upToCount: chunk), let end = try? h.seekToEnd() else { return nil }
        try? h.seek(toOffset: end > UInt64(chunk) ? end - UInt64(chunk) : 0)
        let tail = (try? h.read(upToCount: chunk)) ?? Data()
        var hasher = SHA256()
        hasher.update(data: head)
        hasher.update(data: tail)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
