import Foundation
import Observation
import Photos
import PhotosUI
import SwiftUI
import UIKit

/// 試着の絵の種類（K-TC の kind）
enum TryOnKind: String, CaseIterable, Identifiable {
    case outfit, hair, makeup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .outfit: "服を着た全身"
        case .hair: "髪だけ"
        case .makeup: "メイクだけ"
        }
    }
    var hint: String {
        switch self {
        case .outfit: "2 枚目からの服を着た全身の絵を作ります。丈や太さは当てにせず、サイズは実寸で見てください。"
        case .hair: "顔はそのままで、髪だけを変えた絵を作ります。2 枚目からに、なりたい髪の写真を入れると近づけます。"
        case .makeup: "顔はそのままで、メイクだけを変えた絵を作ります。肌が少しなめらかに描かれることがあります。"
        }
    }
}

/// GET /style/tryon/<id> の返事
struct TryOnStatus: Decodable {
    let id: String?
    let status: String
    let say: String?
    let images: [String]?
}

@MainActor
@Observable
final class TryOnModel {
    enum Phase {
        case idle
        case sending
        case waiting(id: String, since: Date, status: String)
        case done(id: String, images: [Data])
        /// recheckable: 頼みの id を覚えていて、「もう一度見る」で続きを見られる（アプリがあきらめても家の PC は作り続ける）
        case failed(title: String, detail: String?, recheckable: Bool = false)
    }

    var selfPhoto: UIImage?
    var refPhotos: [UIImage] = []
    var kind: TryOnKind = .outfit
    var ask = ""
    private(set) var phase: Phase = .idle

    static let maxRefs = 3
    /// アプリ側の待ちの上限（tc-pc のおすすめ。2026-11-28）: 順番待ち（queued）は送ってから 30 分、作り始め（running）から 12 分。
    /// 家の PC は 1 件ずつ作るので、前に頼みがあると queued のまま 5 分以上待つことがある
    static let queuedLimit: TimeInterval = 30 * 60
    static let runningLimit: TimeInterval = 12 * 60
    private static let pendingIDKey = "tryOnPendingID"
    private static let pendingSinceKey = "tryOnPendingSince"

    @ObservationIgnored private var task: Task<Void, Never>?

    var isBusy: Bool {
        switch phase {
        case .sending, .waiting: true
        default: false
        }
    }

    /// 1 枚目に、家の PC にしまってある自分の写真（設定の「自分の写真」）を使う（K-TC3。初めはオン）
    var useMe = UserDefaults.standard.object(forKey: "tryOnUseMe") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useMe, forKey: "tryOnUseMe") }
    }

    /// 家の PC が自分の写真に対応していて、使う設定のとき
    func usesMe(_ pc: HomePC) -> Bool { useMe && pc.hasRecs }

    func canSend(_ pc: HomePC) -> Bool {
        (usesMe(pc) || selfPhoto != nil) && pc.isConfigured && !isBusy
    }

    func send(_ pc: HomePC) {
        guard !isBusy else { return }
        let useMe = usesMe(pc)
        let firsts: [UIImage]
        if useMe {
            // 1 枚目は家の PC の自分の写真。送るのは 2 枚目からの写真だけ
            firsts = Array(refPhotos.prefix(Self.maxRefs))
        } else {
            guard let me = selfPhoto else { return }
            firsts = Array(([me] + refPhotos).prefix(4))
        }
        let photos = firsts.compactMap { $0.jpegForUpload() }
        let kind = self.kind
        let ask = self.ask
        start(pc) { try await pc.startTryOn(kind: kind, ask: ask, photos: photos, useMe: useMe) }
    }

    /// おすすめの商品を試着する（K-TC3）: 自分の写真＋商品の写真＋合わせる手持ち（0〜2 つ）
    func sendFromRec(_ pc: HomePC, recImage: String, wardrobeIDs: [String]) {
        guard !isBusy else { return }
        kind = .outfit
        start(pc) {
            try await pc.startTryOn(kind: .outfit, ask: "", photos: [], useMe: true, recImage: recImage, wardrobeIDs: wardrobeIDs)
        }
    }

    private func start(_ pc: HomePC, _ make: @escaping () async throws -> String) {
        task?.cancel()
        phase = .sending
        task = Task {
            do {
                let id = try await make()
                let since = Date()
                UserDefaults.standard.set(id, forKey: Self.pendingIDKey)
                UserDefaults.standard.set(since, forKey: Self.pendingSinceKey)
                await poll(pc, id: id, since: since)
            } catch is CancellationError {
                return
            } catch {
                phase = .failed(title: "送れませんでした", detail: error.localizedDescription)
            }
        }
    }

    /// アプリを閉じているあいだに頼んでいた絵があれば、続きを待つ
    func resumeIfNeeded(_ pc: HomePC) {
        guard case .idle = phase,
              let id = UserDefaults.standard.string(forKey: Self.pendingIDKey),
              let since = UserDefaults.standard.object(forKey: Self.pendingSinceKey) as? Date else { return }
        task?.cancel()
        phase = .waiting(id: id, since: since, status: "queued")
        task = Task { await poll(pc, id: id, since: since) }
    }

    /// あきらめた・つながらなかった頼みの続きを、もう一度見にいく（id は覚えている）
    func recheck(_ pc: HomePC) {
        guard !isBusy, let id = UserDefaults.standard.string(forKey: Self.pendingIDKey) else { return }
        task?.cancel()
        let since = Date()
        phase = .waiting(id: id, since: since, status: "queued")
        task = Task { await poll(pc, id: id, since: since) }
    }

    var hasPending: Bool { UserDefaults.standard.string(forKey: Self.pendingIDKey) != nil }

    /// できた絵・失敗の知らせを片づけて、写真を選ぶところに戻す（選んだ写真は残す）
    func dismissResult() {
        guard !isBusy else { return }
        phase = .idle
    }

    func clearAll() {
        task?.cancel()
        forgetPending()
        phase = .idle
        selfPhoto = nil
        refPhotos = []
        ask = ""
    }

    private func forgetPending() {
        UserDefaults.standard.removeObject(forKey: Self.pendingIDKey)
        UserDefaults.standard.removeObject(forKey: Self.pendingSinceKey)
    }

    private func poll(_ pc: HomePC, id: String, since: Date) async {
        var unreachableSince: Date?
        var runningSince: Date?
        while !Task.isCancelled {
            if let started = runningSince, Date().timeIntervalSince(started) > Self.runningLimit {
                phase = .failed(title: "まだできあがりません", detail: "作り始めてから 12 分たちました。家の PC は作り続けているので、少ししてから「もう一度見る」を押してください。", recheckable: true)
                return
            }
            if runningSince == nil, Date().timeIntervalSince(since) > Self.queuedLimit {
                phase = .failed(title: "まだ順番を待っています", detail: "30 分たっても作り始められませんでした。家の PC にほかの頼みがたまっているのかもしれません。少ししてから「もう一度見る」を押してください。", recheckable: true)
                return
            }
            do {
                let s = try await pc.tryOnStatus(id)
                unreachableSince = nil
                switch s.status {
                case "queued", "running":
                    if s.status == "running", runningSince == nil { runningSince = Date() }
                    phase = .waiting(id: id, since: runningSince ?? since, status: s.status)
                case "ok":
                    var images: [Data] = []
                    let count = max(1, s.images?.count ?? 1)
                    for n in 1...count {
                        if let data = try? await pc.tryOnImage(id, number: n), UIImage(data: data) != nil {
                            images.append(data)
                        }
                    }
                    if images.isEmpty {
                        // 絵は家の PC にある。id を覚えたままにして、あとで取り直せるようにする
                        phase = .failed(title: "絵を受け取れませんでした", detail: "家の PC では絵ができています。少ししてから「もう一度見る」を押してください。", recheckable: true)
                    } else {
                        forgetPending()
                        phase = .done(id: id, images: images)
                    }
                    return
                default:
                    forgetPending()
                    phase = .failed(title: Self.title(for: s.status), detail: Self.detail(for: s.status, say: s.say))
                    return
                }
            } catch is CancellationError {
                return
            } catch HomePC.Failure.notFound {
                forgetPending()
                phase = .failed(title: "今は作れませんでした", detail: "家の PC がこの頼みを見つけられませんでした（PC が再起動したのかもしれません）。もう一度送ってください。")
                return
            } catch HomePC.Failure.unauthorized {
                forgetPending()
                phase = .failed(title: "鍵が違います", detail: HomePC.Failure.unauthorized.errorDescription)
                return
            } catch {
                // 一時的に届かないだけのことが多い（アプリを閉じていた・電波）。2 分続いたら知らせる（頼みは覚えておき、次に開いたとき続きを待つ）
                let first = unreachableSince ?? Date()
                unreachableSince = first
                if Date().timeIntervalSince(first) > 120 {
                    phase = .failed(title: "家の PC につながりません", detail: "絵は家の PC で作られているかもしれません。つながったら「もう一度見る」を押してください。", recheckable: true)
                    return
                }
            }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    static func title(for status: String) -> String {
        switch status {
        case "login": "家の PC の Claude のログインが切れています"
        case "limit": "今日はもう作れません"
        case "bad": "送った写真を受け付けられませんでした"
        default: "今は作れませんでした"  // failed・timeout・知らない状態
        }
    }

    static func detail(for status: String, say: String?) -> String? {
        let base: String
        switch status {
        case "login": base = "家の PC で Claude にログインし直してから、もう一度送ってください。"
        case "limit": base = "Gemini の 1 日の上限に当たりました。あしたまた試してください。"
        case "bad": base = "写真の枚数（1〜4 枚）や、写真が開けるかを見直してください。"
        default: base = "少し時間をおいて、もう一度送ってください。"
        }
        // 家の PC の一言（say）があれば、それをそのまま出す（tc-pc の頼み）
        if let say, !say.isEmpty { return say }
        return base
    }
}

extension UIImage {
    /// 送る前に、長い辺 2048px まで縮めて JPEG にする（向きは描き直すときに正す）
    func jpegForUpload(maxSide: CGFloat = 2048) -> Data? {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return nil }
        let scale = min(1, maxSide / longest)
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
        return image.jpegData(compressionQuality: 0.85)
    }
}

// MARK: - 画面

struct TryOnView: View {
    @Environment(HomePC.self) private var pc
    @Environment(TryOnModel.self) private var model
    @State private var selfItem: PhotosPickerItem?
    @State private var refItems: [PhotosPickerItem] = []
    @State private var camera: CameraTarget?
    @State private var showCloset = false

    enum CameraTarget: String, Identifiable {
        case me, ref
        var id: String { rawValue }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                statusSection
                if !pc.isConfigured {
                    Section {
                        Label("「設定」で家の PC のアドレスと鍵を入れると、送れるようになります。", systemImage: "gearshape")
                    }
                }
                Section {
                    // 家の PC が自分の写真（K-TC3）に対応していれば、それを使うのが初め
                    if pc.hasRecs {
                        Toggle("「設定」の自分の写真を使う", isOn: $model.useMe)
                    }
                    if !model.usesMe(pc) {
                        if let me = model.selfPhoto {
                            HStack {
                                Thumb(image: me) { model.selfPhoto = nil }
                                Spacer()
                            }
                        }
                        PhotosPicker(selection: $selfItem, matching: .images) {
                            Label("ライブラリから選ぶ", systemImage: "photo.on.rectangle")
                        }
                        if CameraPicker.isAvailable {
                            Button { camera = .me } label: { Label("カメラで撮る", systemImage: "camera") }
                        }
                    }
                } header: {
                    Text("1 枚目: 自分の写真")
                } footer: {
                    Text(model.usesMe(pc)
                         ? "家の PC にしまってある自分の写真を使います（入れ替えは「設定」から）。"
                         : "顔と髪が見える写真にしてください。")
                }

                Section {
                    if !model.refPhotos.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(Array(model.refPhotos.enumerated()), id: \.offset) { index, image in
                                    Thumb(image: image) { model.refPhotos.remove(at: index) }
                                }
                            }
                        }
                    }
                    if model.refPhotos.count < TryOnModel.maxRefs {
                        PhotosPicker(selection: $refItems, maxSelectionCount: TryOnModel.maxRefs - model.refPhotos.count, matching: .images) {
                            Label("ライブラリから選ぶ", systemImage: "photo.on.rectangle")
                        }
                        if CameraPicker.isAvailable {
                            Button { camera = .ref } label: { Label("カメラで撮る", systemImage: "camera") }
                        }
                        // 家の PC が服の写真（K-TC2）に対応しているときだけ
                        if pc.hasPhotos {
                            Button { showCloset = true } label: { Label("クローゼットから選ぶ", systemImage: "hanger") }
                        }
                    }
                } header: {
                    Text("2 枚目から: 服や理想の写真（\(TryOnModel.maxRefs) 枚まで）")
                } footer: {
                    Text("商品の写真・なりたい髪やメイクの写真など。")
                }

                Section {
                    Picker("種類", selection: $model.kind) {
                        ForEach(TryOnKind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("頼みたいこと（なくても大丈夫です）", text: $model.ask, axis: .vertical)
                        .lineLimit(1...4)
                } header: {
                    Text("どんな絵にしますか")
                } footer: {
                    Text(model.kind.hint)
                }

                Section {
                    Button {
                        model.send(pc)
                    } label: {
                        Label("家の PC に送る", systemImage: "paperplane")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(!model.canSend(pc))
                } footer: {
                    Text("写真は、このボタンを押したときだけ家の PC に送ります。できるまで 4〜5 分ほどかかります。")
                }
            }
            .navigationTitle("試着")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("はじめから") { model.clearAll() }
                        .disabled(model.isBusy || (model.selfPhoto == nil && model.refPhotos.isEmpty))
                }
            }
            .onChange(of: selfItem) { _, item in
                guard let item else { return }
                Task {
                    if let image = await load(item) { model.selfPhoto = image }
                    selfItem = nil
                }
            }
            .onChange(of: refItems) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    for item in items {
                        if let image = await load(item), model.refPhotos.count < TryOnModel.maxRefs {
                            model.refPhotos.append(image)
                        }
                    }
                    refItems = []
                }
            }
            .fullScreenCover(item: $camera) { target in
                CameraPicker { image in
                    switch target {
                    case .me: model.selfPhoto = image
                    case .ref: if model.refPhotos.count < TryOnModel.maxRefs { model.refPhotos.append(image) }
                    }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showCloset) {
                ClosetPicker(limit: max(0, TryOnModel.maxRefs - model.refPhotos.count)) { images in
                    for image in images where model.refPhotos.count < TryOnModel.maxRefs {
                        model.refPhotos.append(image)
                    }
                }
            }
            .task { model.resumeIfNeeded(pc) }
        }
    }

    private func load(_ item: PhotosPickerItem) async -> UIImage? {
        guard let data = try? await item.loadTransferable(type: Data.self) else { return nil }
        return UIImage(data: data)
    }

    @ViewBuilder
    private var statusSection: some View {
        switch model.phase {
        case .idle:
            EmptyView()
        case .sending:
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("家の PC に送っています")
                }
            }
        case .waiting(_, let since, let status):
            Section {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(since))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(status == "running" ? "絵を作っています" : "順番を待っています")
                            .font(.headline)
                        // 1 回 4〜5 分ほど（2026-11-28 に家の PC で実測）。300 秒で 9 割まで進め、そのあとはゆっくり
                        ProgressView(value: min(0.97, elapsed < 300 ? elapsed / 300 * 0.9 : 0.9 + (elapsed - 300) / 4500))
                        Text("\(Int(elapsed) / 60) 分 \(String(format: "%02d", Int(elapsed) % 60)) 秒たちました（いつもは 4〜5 分ほどです）")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("ほかのアプリに移っても大丈夫です。戻ってきたら続きを待ちます。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        case .done(_, let images):
            Section {
                ForEach(Array(images.enumerated()), id: \.offset) { _, data in
                    ResultImage(data: data)
                }
                Button("閉じて、写真を選び直す") { model.dismissResult() }
            } header: {
                Text("できた絵")
            } footer: {
                Text("絵の丈や太さは当てになりません。サイズは帳簿の実寸で見てください。")
            }
        case .failed(let title, let detail, let recheckable):
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label(title, systemImage: "exclamationmark.triangle")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    if let detail { Text(detail).font(.subheadline) }
                }
                .padding(.vertical, 4)
                if recheckable && model.hasPending {
                    Button("もう一度見る") { model.recheck(pc) }
                }
                Button("閉じる") { model.dismissResult() }
            }
        }
    }
}

/// 選んだ写真の小さな見本（右上の × で外す）
struct Thumb: View {
    let image: UIImage
    let remove: () -> Void

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 88, height: 116)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6))
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .padding(4)
                .accessibilityLabel("この写真を外す")
            }
            .padding(.vertical, 4)
    }
}

/// できた絵 1 枚（写真に保存・共有）
struct ResultImage: View {
    let data: Data
    @State private var saved: String?

    var body: some View {
        if let image = UIImage(data: data) {
            VStack(spacing: 10) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                HStack {
                    Button {
                        Task { saved = await save() }
                    } label: {
                        Label("写真に保存", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("試着の絵", image: Image(uiImage: image))) {
                        Label("共有", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                }
                if let saved {
                    Text(saved).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func save() async -> String {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return "写真に保存する許可がありません。iPhone の「設定」→「トータルコーデ」→「写真」で許可してください。"
        }
        do {
            try await PHPhotoLibrary.shared().performChanges { [data] in
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            return "写真に保存しました。"
        } catch {
            return "保存できませんでした。"
        }
    }
}

/// カメラで撮る（UIImagePickerController）
struct CameraPicker: UIViewControllerRepresentable {
    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    let onPick: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onPick(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
