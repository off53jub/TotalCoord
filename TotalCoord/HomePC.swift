import Foundation
import Observation
import Security

/// 家の PC（LifeLog PC）とのやり取り。取り決めは K-TC（README の「家の PC との約束」）。
///
/// つなぎ方は LifeLog アプリ（Applewatch リポジトリの LifeLog/HomePC.swift）と同じ:
/// - 宛先は家の Wi-Fi の中の住所（192.168.…）か Tailscale の住所（〜.ts.net・100.…）。ポートを書かなければ 47615 を補う。http で送る。
/// - 鍵はオーナーの Bearer の鍵（LifeLog の設定の「合言葉」と同じもの）。iPhone のキーチェーンにだけ置く（この端末だけ・最初のロック解除のあと）。
/// 写真は送るボタンを押したときだけ送る。写真・鍵は記録（ログ）に出さない。
@MainActor
@Observable
final class HomePC {
    static let port = 47615

    var address = UserDefaults.standard.string(forKey: "homePCAddress") ?? "" {
        didSet { UserDefaults.standard.set(address, forKey: "homePCAddress") }
    }
    /// モバイル通信でも送る（外にいるとき。初めはオン）
    var useCellular = UserDefaults.standard.object(forKey: "homePCCellular") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useCellular, forKey: "homePCCellular") }
    }
    private(set) var hasKey = KeyStore.read() != nil

    var isConfigured: Bool { !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && hasKey }

    func setKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { KeyStore.delete() } else { KeyStore.save(trimmed) }
        hasKey = KeyStore.read() != nil
    }

    enum Failure: LocalizedError {
        case notConfigured, badAddress, unauthorized, notFound, unreachable, server(String)
        var errorDescription: String? {
            switch self {
            case .notConfigured: "家の PC のアドレスと鍵が入っていません。「設定」で入れてください。"
            case .badAddress: "アドレスの書き方が違います（例: my-pc.tail1234.ts.net）。"
            case .unauthorized: "鍵が違います。LifeLog アプリの設定に入れた「合言葉」と同じものを入れてください。"
            case .notFound: "家の PC がまだこの機能に対応していないようです（LifeLog PC を新しくしてください）。"
            case .unreachable: "家の PC につながりません。PC が起きているか、Tailscale がつながっているかを見てください。"
            case .server(let reason): "家の PC で受け付けられませんでした（\(reason)）。"
            }
        }
    }

    // MARK: - 取り決め K-TC

    /// 家の PC ができること（GET /hello の features）。"style"＝K-TC、"style-photo"＝服の写真（K-TC2）
    private(set) var features = Set(UserDefaults.standard.stringArray(forKey: "homePCFeatures") ?? [])
    /// 家の PC が服の写真（K-TC2）に対応している
    var hasPhotos: Bool { features.contains("style-photo") }
    /// 家の PC がおすすめ・自分の写真（K-TC3）に対応している
    var hasRecs: Bool { features.contains("style-recs") }

    /// GET /hello（つながるか確かめる。数秒で諦める）。features を覚える
    func hello() async throws {
        let data = try await send(try request("hello"), timeout: 8)
        struct Hello: Decodable { let features: [String]? }
        guard let list = (try? JSONDecoder().decode(Hello.self, from: data))?.features else { return }
        features = Set(list)
        UserDefaults.standard.set(list, forKey: "homePCFeatures")
        // K-TC に対応した家の PC は features に "style" を入れる
        if !list.contains("style") { throw Failure.notFound }
    }

    /// GET /style/wardrobe → 母艦の private/style/wardrobe.json そのまま
    func wardrobe() async throws -> Data {
        do {
            return try await send(try request("style/wardrobe"), timeout: 20)
        } catch Failure.notFound {
            throw Failure.server("服の帳簿がまだ家の PC にありません")
        }
    }

    /// POST /style/tryon（multipart: kind・ask・photo を順に 1〜4 枚）→ {"id","status":"queued"}
    /// useMe: 1 枚目に家の PC の自分の写真を使う（use_me=1。photo は 2 枚目からのものだけ）。
    /// recImage・wardrobeIDs: おすすめの商品の写真（rec_image）と、合わせる手持ち（wardrobe_id。K-TC3）
    func startTryOn(kind: TryOnKind, ask: String, photos: [Data], useMe: Bool = false,
                    recImage: String? = nil, wardrobeIDs: [String] = []) async throws -> String {
        var req = try request("style/tryon")
        req.httpMethod = "POST"
        let boundary = "tc-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var fields = [("kind", kind.rawValue)]
        // 家の PC は 500 字まで受け付ける
        let trimmed = String(ask.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        if !trimmed.isEmpty { fields.append(("ask", trimmed)) }
        if useMe { fields.append(("use_me", "1")) }
        if let recImage { fields.append(("rec_image", recImage)) }
        for id in wardrobeIDs.prefix(2) { fields.append(("wardrobe_id", id)) }
        req.httpBody = Self.multipart(boundary: boundary, fields: fields, photos: photos)
        let data = try await send(req, timeout: 90)
        struct Reply: Decodable { let id: String }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw Failure.server("返事が読めませんでした")
        }
        return reply.id
    }

    /// GET /style/tryon/<id>
    func tryOnStatus(_ id: String) async throws -> TryOnStatus {
        let data = try await send(try request("style/tryon/\(id)"), timeout: 15)
        guard let status = try? JSONDecoder().decode(TryOnStatus.self, from: data) else {
            throw Failure.server("返事が読めませんでした")
        }
        return status
    }

    /// GET /style/tryon/<id>/image/<n>（n は 1 から）→ JPEG
    func tryOnImage(_ id: String, number: Int) async throws -> Data {
        try await send(try request("style/tryon/\(id)/image/\(number)"), timeout: 60)
    }

    // MARK: - 服の写真（K-TC2。features に "style-photo" があるときだけ使う）

    /// GET /style/photo/<id> → JPEG
    func photo(_ id: String) async throws -> Data {
        try await send(try request("style/photo/\(id)"), timeout: 30)
    }

    /// POST /style/photo/<id>/judge {"ok":true|false}（お店の写真が合っているか）
    func judgePhoto(_ id: String, ok: Bool) async throws {
        var req = try request("style/photo/\(id)/judge")
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["ok": ok])
        _ = try await send(req, timeout: 20)
    }

    /// POST /style/photo/<id>（multipart の photo 1 枚。撮って足す）
    func addPhoto(_ id: String, jpeg: Data) async throws {
        var req = try request("style/photo/\(id)")
        req.httpMethod = "POST"
        let boundary = "tc-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.multipart(boundary: boundary, fields: [], photos: [jpeg])
        _ = try await send(req, timeout: 60)
    }

    // MARK: - おすすめ・自分の写真（K-TC3。features に "style-recs" があるときだけ使う）

    /// GET /style/recs → {"state","say","generated_at","ideas":[…]}
    func recs() async throws -> Data {
        try await send(try request("style/recs"), timeout: 20)
    }

    /// GET /style/recs/image/<file> → JPEG
    func recImage(_ file: String) async throws -> Data {
        try await send(try request("style/recs/image/\(file)"), timeout: 30)
    }

    /// POST /style/recs/judge {"idea_id","product_id","ok"}（いい＝true・いらない＝false）
    func judgeRec(ideaID: String, itemID: String, ok: Bool) async throws {
        _ = try await postJSON("style/recs/judge", ["idea_id": ideaID, "product_id": itemID, "ok": ok])
    }

    /// POST /style/recs/refresh {"taste":"cool|cute|both"}（作り直す）
    func refreshRecs(taste: String) async throws {
        _ = try await postJSON("style/recs/refresh", ["taste": taste])
    }

    /// GET /style/me → {"exists":true|false}（自分の写真があるか。写真そのものは返さない）
    func me() async throws -> Data {
        try await send(try request("style/me"), timeout: 15)
    }

    /// POST /style/me（multipart の photo 1 枚。自分の写真を入れ替える）
    func setMe(jpeg: Data) async throws {
        var req = try request("style/me")
        req.httpMethod = "POST"
        let boundary = "tc-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.multipart(boundary: boundary, fields: [], photos: [jpeg])
        _ = try await send(req, timeout: 60)
    }

    private func postJSON(_ path: String, _ object: [String: Any]) async throws -> Data {
        var req = try request(path)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: object)
        return try await send(req, timeout: 20)
    }

    // MARK: - 中の仕組み

    nonisolated static func multipart(boundary: String, fields: [(String, String)], photos: [Data]) -> Data {
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data(value.utf8))
            body.append(Data("\r\n".utf8))
        }
        for (i, photo) in photos.enumerated() {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"photo\(i + 1).jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            body.append(photo)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    nonisolated static func baseURL(_ address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["http://", "https://"] where text.lowercased().hasPrefix(prefix) { text.removeFirst(prefix.count) }
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.contains(":") { text += ":\(port)" }
        return URL(string: "http://" + text)
    }

    private func request(_ path: String) throws -> URLRequest {
        guard let key = KeyStore.read(), !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.notConfigured
        }
        guard let base = Self.baseURL(address) else { throw Failure.badAddress }
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return req
    }

    private func send(_ req: URLRequest, timeout: TimeInterval) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = useCellular
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Failure.unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200...299: return data
        case 401, 403: throw Failure.unauthorized
        case 404: throw Failure.notFound
        default:
            let reason = (try? JSONDecoder().decode([String: String].self, from: data))?["error"] ?? "HTTP \(status)"
            throw Failure.server(reason)
        }
    }
}

/// 家の PC の鍵（キーチェーン。この端末だけ）
private enum KeyStore {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.off53jub.totalcoord",
            kSecAttrAccount as String: "home-pc-key",
        ]
    }

    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String) {
        delete()
        var q = query
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
