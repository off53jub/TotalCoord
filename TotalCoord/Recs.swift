import Foundation
import Observation
import SwiftUI
import UIKit

// MARK: - 形（K-TC3。家の PC の GET /style/recs。読めない所があっても、読める所だけ出す）

/// 文字でも数でも読む（値段など）。数なら「1,990円」の形にする
struct FlexText: Decodable, Hashable {
    let text: String

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            text = s
        } else if let i = try? c.decode(Int.self) {
            text = "\(i.formatted())円"
        } else if let d = try? c.decode(Double.self) {
            text = "\(Int(d.rounded()).formatted())円"
        } else {
            text = ""
        }
    }
}

struct RecItem: Identifiable, Hashable {
    let id: String
    let name: String
    let shop: String?
    let price: String?
    let fitNote: String?
    /// 商品の写真（GET /style/recs/image/<file>。試着の rec_image にも使う）
    let image: String?
    /// お店のページ
    let page: String?
}

extension RecItem: Decodable {
    enum K: String, CodingKey { case id, name, shop, price, fit_note, image, page }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        // 画像の無い商品は image が ""（tc-pc）
        let file = (try? c.decode(String.self, forKey: .image)) ?? ""
        image = file.isEmpty ? nil : file
        id = (try? c.decode(String.self, forKey: .id)) ?? image ?? name
        shop = try? c.decode(String.self, forKey: .shop)
        price = (try? c.decode(FlexText.self, forKey: .price))?.text
        fitNote = try? c.decode(String.self, forKey: .fit_note)
        page = try? c.decode(String.self, forKey: .page)
    }
}

struct RecIdea: Identifiable, Hashable {
    let id: String
    /// cool＝かっこいい・cute＝かわいい
    let taste: String
    let title: String
    let why: String?
    /// 合わせる手持ち（帳簿の item の id）
    let pairsWith: [String]
    let items: [RecItem]
    /// 値段のめやす（[下, 上]）
    let priceRange: [Int]
}

extension RecIdea: Decodable {
    enum K: String, CodingKey { case id, taste, title, why, pairs_with, items, products, price }
    private struct IDOnly: Decodable { let id: String? }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        id = (try? c.decode(String.self, forKey: .id)) ?? title
        taste = (try? c.decode(String.self, forKey: .taste)) ?? ""
        why = try? c.decode(String.self, forKey: .why)
        if let ids = try? c.decode([String].self, forKey: .pairs_with) {
            pairsWith = ids
        } else if let rows = try? c.decode([IDOnly].self, forKey: .pairs_with) {
            pairsWith = rows.compactMap(\.id)
        } else {
            pairsWith = []
        }
        items = (try? c.decode([RecItem].self, forKey: .products)) ?? (try? c.decode([RecItem].self, forKey: .items)) ?? []
        if let ints = try? c.decode([Int].self, forKey: .price) {
            priceRange = ints
        } else if let nums = try? c.decode([Double].self, forKey: .price) {
            priceRange = nums.map { Int($0.rounded()) }
        } else {
            priceRange = []
        }
    }

    /// 「めやす 3,000〜8,000円」
    var priceText: String? {
        guard let low = priceRange.first else { return nil }
        let high = priceRange.count > 1 ? priceRange[1] : low
        return low == high ? "めやす \(low.formatted())円" : "めやす \(low.formatted())〜\(high.formatted())円"
    }
}

struct Recs {
    /// ready・running（作っている。前の ideas は残る）・none（まだ無い）・failed
    var state: String?
    var say: String?
    var generatedAt: String?
    var ideas: [RecIdea]
}

extension Recs: Decodable {
    enum K: String, CodingKey { case state, say, generated_at, ideas }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        state = try? c.decode(String.self, forKey: .state)
        say = try? c.decode(String.self, forKey: .say)
        generatedAt = try? c.decode(String.self, forKey: .generated_at)
        ideas = (try? c.decode([RecIdea].self, forKey: .ideas)) ?? []
    }
}

enum RecTaste: String, CaseIterable, Identifiable {
    case cool, cute
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cool: "かっこいい"
        case .cute: "かわいい"
        }
    }
}

// MARK: - おすすめの中身

@MainActor
@Observable
final class RecsModel {
    private(set) var recs: Recs?
    private(set) var loading = false
    private(set) var error: String?
    /// 商品の写真（file → 絵）
    private(set) var images: [String: UIImage] = [:]
    /// いい（true）・いらない（false）を押した商品（item の id → 答え）
    private(set) var judged: [String: Bool] = UserDefaults.standard.dictionary(forKey: "recsJudged") as? [String: Bool] ?? [:]

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var imageLoading: Set<String> = []

    var isRunning: Bool { recs?.state == "running" }

    private static var imageDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("recs", isDirectory: true)
    }

    func load(_ pc: HomePC) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        await fetch(pc)
        if isRunning { startPolling(pc) }
    }

    private func fetch(_ pc: HomePC) async {
        do {
            let data = try await pc.recs()
            recs = try JSONDecoder().decode(Recs.self, from: data)
            error = nil
        } catch is CancellationError {
            return
        } catch is DecodingError {
            error = "おすすめの形が読めませんでした（家の PC とアプリの版が合っていないかもしれません）。"
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// 作り直す（cool・cute・both）。作るのに数十分かかるので、作っているあいだは 30 秒おきに見る（tc-pc）
    func refresh(_ pc: HomePC, taste: String) async {
        do {
            try await pc.refreshRecs(taste: taste)
            error = nil
            if recs == nil { recs = Recs(state: "running", say: nil, generatedAt: nil, ideas: []) }
            recs?.state = "running"
            recs?.say = nil
            startPolling(pc)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func startPolling(_ pc: HomePC) {
        pollTask?.cancel()
        let started = Date()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, !Task.isCancelled else { return }
                await self.fetch(pc)
                // 作り終わった・90 分たった（家の PC は作り続けているかもしれない。開き直すとまた見る）
                if !self.isRunning || Date().timeIntervalSince(started) > 90 * 60 { return }
            }
        }
    }

    func judge(_ pc: HomePC, idea: RecIdea, item: RecItem, ok: Bool) async {
        do {
            try await pc.judgeRec(ideaID: idea.id, itemID: item.id, ok: ok)
            judged[item.id] = ok
            UserDefaults.standard.set(judged, forKey: "recsJudged")
        } catch {
            self.error = error.localizedDescription
        }
    }

    func loadImage(_ file: String, pc: HomePC) async {
        if images[file] != nil || imageLoading.contains(file) { return }
        let safe = String(file.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." ? $0 : "_" })
        let url = Self.imageDir.appendingPathComponent(safe)
        if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
            images[file] = image.preparingThumbnail(of: Self.fit(image.size)) ?? image
            return
        }
        imageLoading.insert(file)
        defer { imageLoading.remove(file) }
        guard let data = try? await pc.recImage(file), let image = UIImage(data: data) else { return }
        try? FileManager.default.createDirectory(at: Self.imageDir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        images[file] = image.preparingThumbnail(of: Self.fit(image.size)) ?? image
    }

    private static func fit(_ size: CGSize) -> CGSize {
        let longest = max(size.width, size.height)
        guard longest > 900, longest > 0 else { return size }
        let scale = 900 / longest
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}

// MARK: - 「おすすめ」タブ

struct RecsView: View {
    @Environment(HomePC.self) private var pc
    @Environment(RecsModel.self) private var model
    @Environment(WardrobeStore.self) private var store
    @AppStorage("recsTaste") private var tasteRaw = RecTaste.cool.rawValue
    @State private var tryTarget: TryTarget?

    struct TryTarget: Identifiable {
        let idea: RecIdea
        let item: RecItem
        var id: String { idea.id + "/" + item.id }
    }

    private var taste: RecTaste { RecTaste(rawValue: tasteRaw) ?? .cool }

    var body: some View {
        NavigationStack {
            Group {
                if !pc.isConfigured {
                    ContentUnavailableView("家の PC につながっていません", systemImage: "gearshape",
                                           description: Text("「設定」で家の PC のアドレスと鍵を入れてください。"))
                } else if !pc.hasRecs {
                    ContentUnavailableView("家の PC が対応していません", systemImage: "sparkles",
                                           description: Text("おすすめは、家の PC（LifeLog PC）を新しくすると使えます。下に引くと、もう一度確かめます。"))
                } else {
                    content
                }
            }
            .navigationTitle("おすすめ")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("かっこいい系を作り直す") { Task { await model.refresh(pc, taste: "cool") } }
                        Button("かわいい系を作り直す") { Task { await model.refresh(pc, taste: "cute") } }
                        Button("両方を作り直す") { Task { await model.refresh(pc, taste: "both") } }
                    } label: {
                        Label("作り直す", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isRunning || !pc.hasRecs)
                }
            }
            .refreshable {
                try? await pc.hello()
                if pc.hasRecs { await model.load(pc) }
            }
            .task {
                if pc.isConfigured {
                    try? await pc.hello()
                    if pc.hasRecs { await model.load(pc) }
                    if store.wardrobe == nil { await store.refresh(pc) }
                }
            }
            .sheet(item: $tryTarget) { target in
                RecTryOnSheet(idea: target.idea, item: target.item)
            }
        }
    }

    /// state が none・failed のときの文（家の PC の一言 say があれば、それをそのまま）
    static func stateText(_ state: String, say: String?) -> String {
        if let say, !say.isEmpty { return say }
        return state == "none"
            ? "おすすめはまだありません。右上の「作り直す」から作れます。"
            : "おすすめを作れませんでした。少ししてから、もう一度作り直してください。"
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("好み", selection: $tasteRaw) {
                    ForEach(RecTaste.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)

                if model.isRunning {
                    HStack(spacing: 10) {
                        ProgressView()
                        VStack(alignment: .leading, spacing: 2) {
                            Text("おすすめを作っています（数十分かかることがあります）").font(.subheadline)
                            Text("前のおすすめは、そのまま見られます。ほかのアプリに移っても大丈夫です。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                } else if let state = model.recs?.state, state == "none" || state == "failed" {
                    Label(Self.stateText(state, say: model.recs?.say),
                          systemImage: state == "none" ? "sparkles" : "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(state == "none" ? Color.secondary : Color.orange)
                }
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }

                let ideas = (model.recs?.ideas ?? []).filter { $0.taste == taste.rawValue }
                if ideas.isEmpty && !model.isRunning && model.recs != nil && model.recs?.state != "none" {
                    Text("\(taste.title)系のおすすめは、まだありません。右上の「作り直す」から作れます。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(ideas) { idea in
                    IdeaCard(idea: idea) { item in tryTarget = TryTarget(idea: idea, item: item) }
                }
                if model.loading && model.recs == nil {
                    HStack { Spacer(); ProgressView("おすすめを受け取っています"); Spacer() }
                        .padding(.top, 40)
                }
            }
            .padding(16)
        }
    }
}

/// 案 1 つ（題・わけ・合わせる手持ち・商品のカード）
struct IdeaCard: View {
    @Environment(WardrobeStore.self) private var store
    let idea: RecIdea
    let onTry: (RecItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(idea.title).font(.title3.bold())
            if let why = idea.why, !why.isEmpty {
                Text(why).font(.subheadline).foregroundStyle(.secondary)
            }
            if let price = idea.priceText {
                Text(price).font(.caption).foregroundStyle(.secondary)
            }
            let pairs = idea.pairsWith.compactMap { store.item($0) }
            if !pairs.isEmpty {
                Text("合わせる手持ち").font(.caption.bold()).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(pairs) { item in
                            WardrobeTile(item: item).frame(width: 76)
                        }
                    }
                }
            }
            ForEach(idea.items) { item in
                RecItemCard(idea: idea, item: item, onTry: { onTry(item) })
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground).opacity(0.6)))
    }
}

/// 商品のカード（写真・名前・お店・値段・サイズのめやす・試着する・お店で見る・いい／いらない）
struct RecItemCard: View {
    @Environment(HomePC.self) private var pc
    @Environment(RecsModel.self) private var model
    let idea: RecIdea
    let item: RecItem
    let onTry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Color(.tertiarySystemBackground)
                    .frame(width: 110, height: 146)
                    .overlay {
                        if let file = item.image, let image = model.images[file] {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else if item.image != nil {
                            ProgressView()
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.subheadline.bold())
                    let shopPrice = [item.shop, item.price].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "・")
                    if !shopPrice.isEmpty {
                        Text(shopPrice).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let fit = item.fitNote, !fit.isEmpty {
                        Text(fit).font(.footnote)
                    }
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: 8) {
                Button(action: onTry) {
                    Label("試着する", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .disabled(item.image == nil)
                if let page = item.page, let url = URL(string: page), url.scheme?.hasPrefix("http") == true {
                    Link(destination: url) { Label("お店で見る", systemImage: "safari") }
                        .buttonStyle(.bordered)
                }
                Spacer()
                judgeButton(ok: true)
                judgeButton(ok: false)
            }
            .font(.subheadline)
        }
        .task(id: item.image) {
            if let file = item.image { await model.loadImage(file, pc: pc) }
        }
    }

    private func judgeButton(ok: Bool) -> some View {
        let chosen = model.judged[item.id] == ok
        return Button {
            Task { await model.judge(pc, idea: idea, item: item, ok: ok) }
        } label: {
            Image(systemName: ok ? (chosen ? "hand.thumbsup.fill" : "hand.thumbsup")
                                 : (chosen ? "hand.thumbsdown.fill" : "hand.thumbsdown"))
        }
        .buttonStyle(.bordered)
        .tint(chosen ? (ok ? .green : .orange) : .secondary)
        .accessibilityLabel(ok ? "いい" : "いらない")
    }
}

/// 「試着する」: 合わせる手持ち（先頭 1〜2 つ・外せる）を選んで、試着を頼む
struct RecTryOnSheet: View {
    @Environment(HomePC.self) private var pc
    @Environment(WardrobeStore.self) private var store
    @Environment(RecsModel.self) private var model
    @Environment(TryOnModel.self) private var tryOn
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    let idea: RecIdea
    let item: RecItem
    @State private var chosen: [String] = []
    @State private var hasMe: Bool?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        if let file = item.image, let image = model.images[file] {
                            Image(uiImage: image).resizable().scaledToFit().frame(height: 120)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        Text(item.name).font(.subheadline)
                    }
                } header: {
                    Text("試着する商品")
                }

                let pairs = photoPairs
                if !pairs.isEmpty {
                    Section {
                        ForEach(pairs) { p in
                            Button {
                                toggle(p.id)
                            } label: {
                                HStack {
                                    Image(systemName: chosen.contains(p.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(chosen.contains(p.id) ? Color.accentColor : .secondary)
                                    Text(p.name).foregroundStyle(.primary)
                                }
                            }
                        }
                    } header: {
                        Text("合わせる手持ち（2 つまで）")
                    } footer: {
                        Text("外したい物は、押して印を外してください。写真のある手持ちだけ選べます。")
                    }
                }

                Section {
                    if hasMe == false {
                        Label("自分の写真が家の PC にありません。「設定」の「自分の写真」で入れてください。", systemImage: "person.crop.square")
                            .foregroundStyle(.orange)
                    } else {
                        Text("1 枚目には、設定の「自分の写真」を使います。できるまで 4〜5 分ほどかかります。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("試着する")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("やめる") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("頼む") {
                        guard let file = item.image else { return }
                        tryOn.sendFromRec(pc, recImage: file, wardrobeIDs: chosen)
                        router.page = .tryOn
                        dismiss()
                    }
                    .disabled(item.image == nil || tryOn.isBusy || hasMe == false)
                }
            }
            .onAppear {
                if chosen.isEmpty { chosen = Array(photoPairs.map(\.id).prefix(2)) }
            }
            .task { hasMe = await MeStatus.fetch(pc)?.has }
        }
    }

    /// 合わせる手持ちのうち、写真のある物（写真の無い手持ちは家の PC が 400 で断る）
    private var photoPairs: [WardrobeItem] {
        idea.pairsWith.compactMap { store.item($0) }.filter { $0.photo != nil }
    }

    private func toggle(_ id: String) {
        if let i = chosen.firstIndex(of: id) {
            chosen.remove(at: i)
        } else if chosen.count < 2 {
            chosen.append(id)
        }
    }
}

/// GET /style/me の返事（自分の写真があるか）
struct MeStatus: Decodable {
    let has: Bool?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case exists, has
        case updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 家の PC は {"exists":true|false}（tc-pc）。has も読む
        has = (try? c.decode(Bool.self, forKey: .exists)) ?? (try? c.decode(Bool.self, forKey: .has))
        updatedAt = try? c.decode(String.self, forKey: .updatedAt)
    }

    @MainActor
    static func fetch(_ pc: HomePC) async -> MeStatus? {
        guard let data = try? await pc.me() else { return nil }
        return try? JSONDecoder().decode(MeStatus.self, from: data)
    }
}

/// どのタブを開いているか（おすすめから試着へ移るため）
@MainActor
@Observable
final class Router {
    enum Page: Hashable { case recs, wardrobe, tryOn, settings }
    var page: Page = .recs
}
