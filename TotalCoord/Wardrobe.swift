import Foundation
import Observation
import SwiftUI

/// 服の帳簿（母艦の private/style/wardrobe.json。家の PC の GET /style/wardrobe がそのまま返す）
struct Wardrobe: Decodable {
    let generatedAt: String?
    let items: [WardrobeItem]

    enum CodingKeys: String, CodingKey {
        case generatedAt = "generated_at"
        case items
    }
}

struct WardrobeItem: Decodable, Identifiable, Hashable {
    let id: String
    let cat: String
    let name: String
    let color: String?
    let size: String?
    let note: String?
    /// yes＝ある・maybe＝たぶんある
    let sure: String?
    /// 服の写真（K-TC2。無ければ nil）
    let photo: ItemPhoto?

    var isMaybe: Bool { sure == "maybe" }
    /// お店の写真で、本人がまだ「これで合っている」と確かめていない
    var photoNeedsCheck: Bool { photo?.sure == "maybe" }
}

/// 帳簿の品の写真（K-TC2）。中身は GET /style/photo/<id>
struct ItemPhoto: Decodable, Hashable {
    /// 家の PC の写真のファイル名（変わったら取り直す）
    let file: String?
    /// shop＝お店の写真・own＝自分で撮った写真
    let src: String?
    /// maybe＝まだ確かめていない・yes＝合っている
    let sure: String?
    /// お店のページ
    let page: String?
}

/// 帳簿の種類（並べる順）
enum WardrobeCategory: String, CaseIterable, Identifiable {
    case tops, bottoms, outer, shoes, bag, accessory, cosme, contacts, inner, home, considering, gone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tops: "トップス"
        case .bottoms: "ボトムス"
        case .outer: "上着"
        case .shoes: "靴"
        case .bag: "かばん"
        case .accessory: "アクセ"
        case .cosme: "コスメ"
        case .contacts: "カラコン"
        case .inner: "インナー"
        case .home: "実家に置いてある"
        case .considering: "検討中"
        case .gone: "もう無い"
        }
    }

    var symbol: String {
        switch self {
        case .tops: "tshirt"
        case .bottoms: "figure.walk"
        case .outer: "cloud.snow"
        case .shoes: "shoeprints.fill"
        case .bag: "bag"
        case .accessory: "sparkles"
        case .cosme: "paintbrush.pointed"
        case .contacts: "eye"
        case .inner: "square.stack"
        case .home: "house"
        case .considering: "questionmark.circle"
        case .gone: "archivebox"
        }
    }
}

@MainActor
@Observable
final class WardrobeStore {
    private(set) var wardrobe: Wardrobe?
    private(set) var loading = false
    private(set) var error: String?
    /// 最後に家の PC から受け取った時刻
    private(set) var fetchedAt: Date?

    private static var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("wardrobe.json")
    }

    init() {
        // 前に受け取った帳簿を先に出す（家の PC につながらないときも見られるように）
        if let data = try? Data(contentsOf: Self.cacheURL),
           let w = try? JSONDecoder().decode(Wardrobe.self, from: data) {
            wardrobe = w
            fetchedAt = (try? FileManager.default.attributesOfItem(atPath: Self.cacheURL.path))?[.modificationDate] as? Date
        }
    }

    func refresh(_ pc: HomePC) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            // 家の PC ができること（写真があるか）を新しくする。失敗しても帳簿は取りにいく
            try? await pc.hello()
            let data = try await pc.wardrobe()
            let w = try JSONDecoder().decode(Wardrobe.self, from: data)
            wardrobe = w
            fetchedAt = Date()
            error = nil
            let url = Self.cacheURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch is CancellationError {
            return
        } catch is DecodingError {
            self.error = "帳簿の形が読めませんでした（家の PC とアプリの版が合っていないかもしれません）。"
        } catch {
            self.error = error.localizedDescription
        }
    }

    func item(_ id: String) -> WardrobeItem? {
        wardrobe?.items.first { $0.id == id }
    }

    /// 写真のある品（試着の「クローゼットから選ぶ」。もう無い物は除く）
    var photoItems: [WardrobeItem] {
        (wardrobe?.items ?? []).filter { $0.photo != nil && $0.cat != WardrobeCategory.gone.rawValue }
    }

    func items(in cat: WardrobeCategory) -> [WardrobeItem] {
        (wardrobe?.items ?? []).filter { $0.cat == cat.rawValue }
    }

    /// 決まった種類に入らないもの（帳簿に新しい種類が増えたとき）
    var otherItems: [WardrobeItem] {
        let known = Set(WardrobeCategory.allCases.map(\.rawValue))
        return (wardrobe?.items ?? []).filter { !known.contains($0.cat) }
    }
}

struct WardrobeView: View {
    @Environment(HomePC.self) private var pc
    @Environment(WardrobeStore.self) private var store
    @State private var showGone = false

    var body: some View {
        NavigationStack {
            Group {
                if pc.hasPhotos && store.wardrobe != nil {
                    WardrobePhotoGrid()
                } else {
                    textList
                }
            }
            .overlay {
                if store.loading && store.wardrobe == nil { ProgressView("帳簿を受け取っています") }
            }
            .navigationTitle("クローゼット")
            .navigationDestination(for: WardrobeItem.self) { ItemDetailView(itemID: $0.id, fallback: $0) }
            .refreshable { await store.refresh(pc) }
            .task {
                if pc.isConfigured { await store.refresh(pc) }
            }
        }
    }

    /// 家の PC が写真に対応していないとき（今までの文字の一覧）
    private var textList: some View {
            List {
                if let error = store.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                if !pc.isConfigured {
                    Section {
                        Label("「設定」で家の PC のアドレスと鍵を入れると、帳簿が出ます。", systemImage: "gearshape")
                    }
                }
                ForEach(WardrobeCategory.allCases.filter { $0 != .gone }) { cat in
                    let rows = store.items(in: cat)
                    if !rows.isEmpty {
                        Section {
                            ForEach(rows) { WardrobeRow(item: $0) }
                        } header: {
                            Label("\(cat.title)（\(rows.count)）", systemImage: cat.symbol)
                        }
                    }
                }
                if !store.otherItems.isEmpty {
                    Section("そのほか（\(store.otherItems.count)）") {
                        ForEach(store.otherItems) { WardrobeRow(item: $0) }
                    }
                }
                let gone = store.items(in: .gone)
                if !gone.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: $showGone) {
                            ForEach(gone) { WardrobeRow(item: $0) }
                        } label: {
                            Label("もう無い（\(gone.count)）", systemImage: WardrobeCategory.gone.symbol)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if store.wardrobe != nil {
                    Section {
                        HStack(spacing: 6) {
                            Text("たぶん")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange.opacity(0.2)))
                            Text("は「たぶんある」の印です。")
                        }
                        if let at = store.fetchedAt {
                            Text("家の PC から受け取った時刻: \(at.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                } else if pc.isConfigured && !store.loading && store.error == nil {
                    Section { Text("下に引いて、家の PC から帳簿を受け取ってください。") }
                }
            }
    }
}

struct WardrobeRow: View {
    let item: WardrobeItem

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(item.name)
                if item.isMaybe {
                    Text("たぶん")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.2)))
                        .accessibilityLabel("たぶんある")
                }
            }
            let detail = [item.color, item.size.map { $0.isEmpty ? "" : "サイズ \($0)" }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "・")
            if !detail.isEmpty {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            if let note = item.note, !note.isEmpty {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
