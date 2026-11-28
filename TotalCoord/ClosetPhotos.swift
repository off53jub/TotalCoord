import Foundation
import Observation
import PhotosUI
import SwiftUI
import UIKit

/// 服の写真（K-TC2）。家の PC の GET /style/photo/<id> を、品ごとに端末にしまっておく。
/// 帳簿の photo の file・src・sure のどれかが変わったら取り直す（古いものは消す）。photo.file はいつも "<id>.jpg" で、
/// お店の写真から自分の写真に変わっても同じ名前のまま（tc-pc。2026-11-28）。写真を足した（POST が 200）あとは必ず取り直す。
@MainActor
@Observable
final class PhotoStore {
    /// 一覧に出す小さめの絵（長い辺 800px まで）。id → 絵
    private(set) var thumbs: [String: UIImage] = [:]
    /// thumbs の絵がどの写真（photo の file・src・sure）のものか
    @ObservationIgnored private var thumbFiles: [String: String] = [:]
    @ObservationIgnored private var loading: Set<String> = []

    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("photos", isDirectory: true)
    }

    private static func safe(_ text: String) -> String {
        String(text.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." ? $0 : "_" })
    }

    private static func prefix(_ id: String) -> String { safe(id) + "__" }

    private static func fileURL(_ item: WardrobeItem) -> URL? {
        guard item.photo != nil else { return nil }
        return dir.appendingPathComponent(prefix(item.id) + safe(key(item)) + ".jpg")
    }

    private static func key(_ item: WardrobeItem) -> String {
        let p = item.photo
        return [p?.file ?? "photo", p?.src ?? "", p?.sure ?? ""].joined(separator: "-")
    }

    /// 端末にしまった写真を捨てる（写真を足したあと。次の load で家の PC から取り直す）
    func forget(_ id: String) {
        thumbs[id] = nil
        thumbFiles[id] = nil
        let fm = FileManager.default
        let head = Self.prefix(id)
        for name in (try? fm.contentsOfDirectory(atPath: Self.dir.path)) ?? [] where name.hasPrefix(head) {
            try? fm.removeItem(at: Self.dir.appendingPathComponent(name))
        }
    }

    /// 一覧に出す絵（いまの写真のものだけ）
    func thumb(for item: WardrobeItem) -> UIImage? {
        guard item.photo != nil, thumbFiles[item.id] == Self.key(item) else { return nil }
        return thumbs[item.id]
    }

    /// 端末にしまった写真（元の大きさ。試着に送るとき）
    func fullImage(for item: WardrobeItem) -> UIImage? {
        guard let url = Self.fileURL(item), let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    /// 写真を用意する（端末にあればそれを、無ければ家の PC から取ってしまう）
    func load(_ item: WardrobeItem, pc: HomePC) async {
        guard item.photo != nil, let url = Self.fileURL(item) else { return }
        let key = Self.key(item)
        if thumbFiles[item.id] == key, thumbs[item.id] != nil { return }
        if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
            put(item.id, key: key, image: image)
            return
        }
        guard !loading.contains(item.id) else { return }
        loading.insert(item.id)
        defer { loading.remove(item.id) }
        guard let data = try? await pc.photo(item.id), let image = UIImage(data: data) else { return }
        // 前の写真（帳簿の photo が変わる前のもの）を消してから、しまう
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        let head = Self.prefix(item.id)
        for name in (try? fm.contentsOfDirectory(atPath: Self.dir.path)) ?? [] where name.hasPrefix(head) {
            try? fm.removeItem(at: Self.dir.appendingPathComponent(name))
        }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        put(item.id, key: key, image: image)
    }

    private func put(_ id: String, key: String, image: UIImage) {
        thumbs[id] = image.preparingThumbnail(of: Self.fit(image.size, max: 800)) ?? image
        thumbFiles[id] = key
    }

    private static func fit(_ size: CGSize, max side: CGFloat) -> CGSize {
        let longest = Swift.max(size.width, size.height)
        guard longest > side, longest > 0 else { return size }
        let scale = side / longest
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}

// MARK: - クローゼット（写真のタイル）

struct WardrobePhotoGrid: View {
    @Environment(HomePC.self) private var pc
    @Environment(WardrobeStore.self) private var store
    @State private var showGone = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let error = store.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.subheadline)
                }
                let check = (store.wardrobe?.items ?? []).filter { $0.photoNeedsCheck && $0.cat != WardrobeCategory.gone.rawValue }
                if !check.isEmpty {
                    Label("お店の写真で、まだ確かめていない物が \(check.count) 個あります。？の印の物を開いて「合っている／違う」を押してください。", systemImage: "questionmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(WardrobeCategory.allCases.filter { $0 != .gone }) { cat in
                    let rows = store.items(in: cat)
                    if !rows.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("\(cat.title)（\(rows.count)）", systemImage: cat.symbol)
                                .font(.headline)
                            TileGrid(items: rows)
                        }
                    }
                }
                if !store.otherItems.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("そのほか（\(store.otherItems.count)）").font(.headline)
                        TileGrid(items: store.otherItems)
                    }
                }
                let gone = store.items(in: .gone)
                if !gone.isEmpty {
                    DisclosureGroup(isExpanded: $showGone) {
                        TileGrid(items: gone).padding(.top, 8)
                    } label: {
                        Label("もう無い（\(gone.count)）", systemImage: WardrobeCategory.gone.symbol)
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("「たぶん」は「たぶんある」の印です。写真の無い物は、開いて「撮って足す」で写真を足せます。")
                    if let at = store.fetchedAt {
                        Text("家の PC から受け取った時刻: \(at.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}

/// 2〜3 列のタイル（iPhone の幅なら 3 列）
struct TileGrid: View {
    let items: [WardrobeItem]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], alignment: .leading, spacing: 12) {
            ForEach(items) { item in
                NavigationLink(value: item) { WardrobeTile(item: item) }
                    .buttonStyle(.plain)
            }
        }
    }
}

struct WardrobeTile: View {
    @Environment(HomePC.self) private var pc
    @Environment(PhotoStore.self) private var photos
    let item: WardrobeItem
    var selected: Bool? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color(.secondarySystemBackground)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay {
                    if let image = photos.thumb(for: item) {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else if item.photo != nil {
                        ProgressView()
                    } else {
                        // 写真の無い物は品名のカード
                        VStack(spacing: 6) {
                            Image(systemName: WardrobeCategory(rawValue: item.cat)?.symbol ?? "tag")
                                .font(.title3)
                            Text(item.name)
                                .font(.caption)
                                .multilineTextAlignment(.center)
                                .lineLimit(4)
                            if let color = item.color, !color.isEmpty {
                                Text(color).font(.caption2)
                            }
                        }
                        .foregroundStyle(.secondary)
                        .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topTrailing) {
                    if let selected {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, selected ? Color.accentColor : .black.opacity(0.35))
                            .padding(5)
                    } else if item.photoNeedsCheck {
                        Image(systemName: "questionmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .orange)
                            .padding(5)
                            .accessibilityLabel("お店の写真。まだ確かめていません")
                    }
                }
                .overlay {
                    if selected == true {
                        RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: 3)
                    }
                }
            HStack(spacing: 4) {
                Text(item.name).font(.caption).lineLimit(2)
                if item.isMaybe {
                    Text("たぶん")
                        .font(.caption2.bold())
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.2)))
                        .accessibilityLabel("たぶんある")
                }
            }
        }
        .contentShape(Rectangle())
        .task(id: item.photo) { await photos.load(item, pc: pc) }
    }
}

// MARK: - 品の画面

struct ItemDetailView: View {
    @Environment(HomePC.self) private var pc
    @Environment(WardrobeStore.self) private var store
    @Environment(PhotoStore.self) private var photos
    let itemID: String
    let fallback: WardrobeItem
    @State private var busy = false
    @State private var message: String?
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false

    private var item: WardrobeItem { store.item(itemID) ?? fallback }

    var body: some View {
        let item = self.item
        List {
            if item.photo != nil {
                Section {
                    if let image = photos.thumb(for: item) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        HStack { Spacer(); ProgressView(); Spacer() }
                            .frame(height: 200)
                    }
                    if let src = item.photo?.src {
                        Text(src == "own" ? "自分で撮った写真" : "お店の写真")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let page = item.photo?.page, let url = URL(string: page), url.scheme?.hasPrefix("http") == true {
                        Link(destination: url) { Label("お店のページを開く", systemImage: "safari") }
                    }
                }
            }

            if item.photoNeedsCheck {
                Section {
                    HStack(spacing: 12) {
                        Button { Task { await judge(true) } } label: {
                            Label("合っている", systemImage: "checkmark").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        Button { Task { await judge(false) } } label: {
                            Label("違う", systemImage: "xmark").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .disabled(busy)
                } header: {
                    Text("これで合っていますか")
                } footer: {
                    Text("お店の写真から選んだもので、まだ確かめていません。")
                }
            }

            Section {
                LabeledContent("種類", value: WardrobeCategory(rawValue: item.cat)?.title ?? item.cat)
                if let color = item.color, !color.isEmpty { LabeledContent("色", value: color) }
                if let size = item.size, !size.isEmpty { LabeledContent("サイズ", value: size) }
                if item.isMaybe { LabeledContent("持っているか", value: "たぶんある") }
                if let note = item.note, !note.isEmpty {
                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                }
            }

            Section {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("ライブラリから選んで足す", systemImage: "photo.on.rectangle")
                }
                if CameraPicker.isAvailable {
                    Button { showCamera = true } label: { Label("撮って足す", systemImage: "camera") }
                }
            } header: {
                Text(item.photo == nil ? "写真を足す" : "写真を撮り直す")
            } footer: {
                Text("足した写真は家の PC の帳簿に入ります（自分で撮った写真として）。")
            }
            .disabled(busy)

            if busy || message != nil {
                Section {
                    if busy {
                        HStack(spacing: 10) { ProgressView(); Text("家の PC に送っています") }
                    }
                    if let message { Text(message).font(.subheadline) }
                }
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: item.photo) { await photos.load(item, pc: pc) }
        .onChange(of: pickerItem) { _, picked in
            guard let picked else { return }
            Task {
                if let data = try? await picked.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    await add(image)
                }
                pickerItem = nil
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in Task { await add(image) } }
                .ignoresSafeArea()
        }
    }

    private func judge(_ ok: Bool) async {
        busy = true
        defer { busy = false }
        do {
            try await pc.judgePhoto(itemID, ok: ok)
            message = ok ? "「合っている」を家の PC に伝えました。" : "「違う」を家の PC に伝えました。写真は外れます。"
            await store.refresh(pc)
        } catch HomePC.Failure.notFound {
            // 家の PC では、写真が無い（もう外れた）・帳簿に無い品は 404
            message = "この品の写真は、もう家の PC にありません。帳簿を新しくします。"
            await store.refresh(pc)
        } catch {
            message = error.localizedDescription
        }
    }

    private func add(_ image: UIImage) async {
        guard let jpeg = image.jpegForUpload() else { return }
        busy = true
        defer { busy = false }
        do {
            try await pc.addPhoto(itemID, jpeg: jpeg)
            message = "写真を家の PC に送りました。"
            // 足した写真は file の名前が同じままのことがあるので、しまっていた写真を捨てて必ず取り直す
            photos.forget(itemID)
            await store.refresh(pc)
            await photos.load(item, pc: pc)
        } catch HomePC.Failure.notFound {
            message = "この品は家の PC の帳簿に見つかりませんでした。帳簿を新しくします。"
            await store.refresh(pc)
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - 試着の「クローゼットから選ぶ」

struct ClosetPicker: View {
    @Environment(HomePC.self) private var pc
    @Environment(WardrobeStore.self) private var store
    @Environment(PhotoStore.self) private var photos
    @Environment(\.dismiss) private var dismiss
    /// 選べる枚数
    let limit: Int
    let onPick: ([UIImage]) -> Void
    @State private var selected: [String] = []
    @State private var preparing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.photoItems.isEmpty {
                    Text("写真のある服がまだありません。「クローゼット」で品を開くと、写真を足せます。")
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 12) {
                        ForEach(store.photoItems) { item in
                            Button { toggle(item) } label: {
                                WardrobeTile(item: item, selected: selected.contains(item.id))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("クローゼットから選ぶ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("やめる") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selected.isEmpty ? "選ぶ" : "選ぶ（\(selected.count)）") { Task { await finish() } }
                        .disabled(selected.isEmpty || preparing)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("あと \(max(0, limit - selected.count)) 枚まで選べます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .overlay {
                if preparing { ProgressView("写真を用意しています") }
            }
            .task {
                // まだクローゼットを開いていなければ、帳簿を受け取る
                if store.wardrobe == nil, pc.isConfigured { await store.refresh(pc) }
            }
        }
    }

    private func toggle(_ item: WardrobeItem) {
        if let i = selected.firstIndex(of: item.id) {
            selected.remove(at: i)
        } else if selected.count < limit {
            selected.append(item.id)
        }
    }

    private func finish() async {
        preparing = true
        defer { preparing = false }
        var images: [UIImage] = []
        for id in selected {
            guard let item = store.item(id) else { continue }
            await photos.load(item, pc: pc)
            if let image = photos.fullImage(for: item) { images.append(image) }
        }
        onPick(images)
        dismiss()
    }
}
