import AppKit
import DesignSystem
import ImageIO
import ScanEngine
import SwiftUI

/// Similar Photos inside Duplicates: groups of shots that look alike, each with the one
/// Macnolia would keep and why. Review only; nothing is ticked, and one photo per group always
/// stays. Files only in iCloud are never opened.
struct SimilarPhotosList: View {
    @Environment(DuplicatesStore.self) private var store
    private let accent = AppModule.duplicates.accent

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.s) {
                ForEach(store.photoLibraries) { lib in
                    ListRow(lib.name) {
                        FileIcon(path: lib.path, size: 28)
                    } subtitle: {
                        Text("Managed by Photos. Look for similar shots there; Macnolia does not look inside.")
                    } trailing: {
                        SizeText(lib.size)
                    }
                    .surface(.card)
                }
                ForEach(store.similar.groups) { SimilarGroupCard(group: $0) }
                if store.similar.groups.isEmpty {
                    StateView(.empty, symbol: "photo.on.rectangle.angled", accent: accent, title: "No similar photos",
                              detail: "\(Formats.count(store.similar.examined, "photo")) compared in \(store.scope.title)")
                }
                if store.similarCloudOnly > 0 {
                    Label("\(Formats.count(store.similarCloudOnly, "photo")) only in iCloud were left alone; nothing was downloaded.",
                          systemImage: "icloud")
                        .font(.caption).foregroundStyle(Palette.secondaryText)
                        .padding(.top, Spacing.s)
                }
            }
            .padding(.horizontal, Layout.page)
            .padding(.bottom, Layout.actionBarClearance)
        }
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .transition(.opacity)
    }
}

private struct SimilarGroupCard: View {
    @Environment(DuplicatesStore.self) private var store
    let group: SimilarGroup

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                Text("\(Formats.count(group.members.count, "photo")) alike")
                    .font(.system(size: 13, weight: .medium))
                Badge("Keep: \(group.reason.lowercased())", symbol: "star.fill", tint: AccentHue.success.color)
                Spacer()
                Text("\(Formats.size(group.reclaimable)) to free").font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Palette.secondaryText)
                Button("Compare", systemImage: "rectangle.split.2x1") { store.compare = group }
                    .buttonStyle(.action(.secondary, .small))
                    .help("See them side by side and zoom in")
            }
            ScrollView(.horizontal) {
                HStack(spacing: Spacing.s) {
                    ForEach(Array(group.members.enumerated()), id: \.element.id) { i, m in
                        PhotoTile(photo: m, isBest: i == group.best, group: group)
                    }
                }
                .padding(.bottom, Spacing.xs)
            }
            .scrollIndicators(.never)
        }
        .padding(Spacing.m)
        .solidCard(padding: 0)
    }
}

private struct PhotoTile: View {
    @Environment(DuplicatesStore.self) private var store
    let photo: PhotoMetrics
    let isBest: Bool
    let group: SimilarGroup
    @State private var hovering = false

    var body: some View {
        let ticked = store.similarSelection.ticked.contains(photo.path)
        VStack(alignment: .leading, spacing: 4) {
            PhotoThumb(path: photo.path, maxPixel: 360)
                .frame(width: 150, height: 110)
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    Button { store.toggleSimilar(photo.path, in: group) } label: {
                        Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18))
                            .foregroundStyle(ticked ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.9)))
                            .shadow(radius: 2)
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .accessibilityLabel(ticked ? "Unticks \(photo.name)" : "Ticks \(photo.name)")
                }
                .overlay(alignment: .topTrailing) {
                    if isBest {
                        Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(.yellow)
                            .padding(5).background(.black.opacity(0.35), in: .circle).padding(6)
                            .help("Suggested to keep: \(group.reason.lowercased())")
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(ticked ? Palette.tier(.review) : .clear, lineWidth: 2)
                }
                .onTapGesture(count: 2) { store.quickLook(photo.path) }
            Text(photo.name).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle)
            Text("\(photo.pixelWidth) × \(photo.pixelHeight) · \(Formats.size(photo.size))")
                .font(.system(size: 10).monospacedDigit()).foregroundStyle(Palette.secondaryText)
        }
        .frame(width: 150)
        .contextMenu {
            Button("Quick Look") { store.quickLook(photo.path) }
            Button("Reveal in Finder") { store.reveal(photo.path) }
        }
    }
}

/// A photo thumbnail read off the main thread with ImageIO. Files only in iCloud show a cloud
/// and are never opened.
struct PhotoThumb: View {
    let path: String
    var maxPixel: Int
    @State private var image: CGImage?
    @State private var cloud = false

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else if cloud {
                Image(systemName: "icloud").foregroundStyle(Palette.secondaryText)
            }
        }
        .task(id: path) {
            let path = path, maxPixel = maxPixel
            let result = await Task.detached(priority: .utility) { () -> (CGImage?, Bool) in
                if SimilarPhotos.isDataless(path) { return (nil, true) }
                return (PhotoThumbCache.thumbnail(path, maxPixel: maxPixel), false)
            }.value
            image = result.0
            cloud = result.1
        }
    }
}

enum PhotoThumbCache {
    private nonisolated(unsafe) static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 400
        return c
    }()

    static func thumbnail(_ path: String, maxPixel: Int) -> CGImage? {
        let key = "\(maxPixel)|\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }
}

/// Two photos of a group side by side, zoomed together.
struct CompareSheet: View {
    @Environment(DuplicatesStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let group: SimilarGroup
    @State private var left = 0
    @State private var right = 1
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        VStack(spacing: Spacing.m) {
            HStack {
                Text("Compare").font(Typography.cardTitle)
                Spacer()
                Image(systemName: "minus.magnifyingglass").foregroundStyle(Palette.secondaryText)
                Slider(value: $zoom, in: 1...4).frame(width: 180).accessibilityLabel("Zoom")
                Image(systemName: "plus.magnifyingglass").foregroundStyle(Palette.secondaryText)
                Button("Done") { dismiss() }
                    .buttonStyle(.action(.primary, .regular))
                    .keyboardShortcut(.defaultAction)
            }
            HStack(spacing: Spacing.m) {
                pane(index: $left)
                pane(index: $right)
            }
        }
        .padding(Spacing.l)
        .frame(minWidth: 900, minHeight: 600)
        .onAppear { right = min(1, group.members.count - 1); left = group.best == right ? 0 : group.best }
    }

    private func pane(index: Binding<Int>) -> some View {
        let m = group.members[index.wrappedValue]
        let ticked = store.similarSelection.ticked.contains(m.path)
        return VStack(alignment: .leading, spacing: Spacing.s) {
            Picker("Photo", selection: index) {
                ForEach(Array(group.members.enumerated()), id: \.offset) { i, p in
                    Text(p.name + (i == group.best ? " ★" : "")).tag(i)
                }
            }
            .labelsHidden()
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    PhotoThumb(path: m.path, maxPixel: 2400)
                        .aspectRatio(CGFloat(max(1, m.pixelWidth)) / CGFloat(max(1, m.pixelHeight)), contentMode: .fit)
                        .frame(width: geo.size.width * zoom * pinch, height: geo.size.height * zoom * pinch)
                }
                .scrollIndicators(.visible)
                .gesture(MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }
                    .onEnded { v in zoom = min(4, max(1, zoom * v.magnification)) })
            }
            .background(.black.opacity(0.85), in: .rect(cornerRadius: 10))
            .clipShape(.rect(cornerRadius: 10))
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(m.pixelWidth) × \(m.pixelHeight) · \(Formats.size(m.size))").font(.system(size: 11.5).monospacedDigit())
                    Text("Sharpness \(Int(m.sharpness))" + (m.isEdited ? " · edited" : "")).font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                }
                Spacer()
                Toggle("Tick", isOn: Binding(get: { ticked }, set: { _ in store.toggleSimilar(m.path, in: group) }))
                    .toggleStyle(.checkbox)
            }
        }
    }
}
