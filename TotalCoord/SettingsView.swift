import PhotosUI
import UIKit
import SwiftUI

/// 設定の「自分の写真」（K-TC3。家の PC の GET・POST /style/me）。試着の 1 枚目とおすすめの試着に使う
struct MeSection: View {
    @Environment(HomePC.self) private var pc
    @State private var status: MeStatus?
    @State private var checked = false
    @State private var busy = false
    @State private var message: String?
    @State private var picked: PhotosPickerItem?
    @State private var showCamera = false

    var body: some View {
        Section {
            if !checked {
                HStack { Text("確かめています"); Spacer(); ProgressView() }
            } else if status?.has == true {
                Label("家の PC に入っています", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
                if let at = status?.updatedAt, !at.isEmpty {
                    Text("入れた日時: \(at)").font(.footnote).foregroundStyle(.secondary)
                }
            } else if status?.has == false {
                Label("まだ入っていません", systemImage: "person.crop.square")
                    .foregroundStyle(.orange)
            } else {
                Label("家の PC に確かめられませんでした", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            PhotosPicker(selection: $picked, matching: .images) {
                Label(status?.has == true ? "ライブラリから選んで入れ替える" : "ライブラリから選んで入れる", systemImage: "photo.on.rectangle")
            }
            .disabled(busy)
            if CameraPicker.isAvailable {
                Button { showCamera = true } label: {
                    Label(status?.has == true ? "撮って入れ替える" : "撮って入れる", systemImage: "camera")
                }
                .disabled(busy)
            }
            if busy {
                HStack(spacing: 10) { ProgressView(); Text("家の PC に送っています") }
            }
            if let message {
                Text(message).font(.footnote)
            }
        } header: {
            Text("自分の写真")
        } footer: {
            Text("顔と髪が見える、今の自分の写真を 1 枚。家の PC にしまい、試着の絵を作るときだけ Gemini に渡します。")
        }
        .task { await reload() }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    await upload(image)
                }
                picked = nil
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in Task { await upload(image) } }
                .ignoresSafeArea()
        }
    }

    private func reload() async {
        status = await MeStatus.fetch(pc)
        checked = true
    }

    private func upload(_ image: UIImage) async {
        guard let jpeg = image.jpegForUpload() else { return }
        busy = true
        defer { busy = false }
        do {
            try await pc.setMe(jpeg: jpeg)
            message = "自分の写真を家の PC に入れました。"
            await reload()
        } catch {
            message = error.localizedDescription
        }
    }
}

struct SettingsView: View {
    @Environment(HomePC.self) private var pc
    @State private var keyText = ""
    @State private var checking = false
    @State private var result: String?
    @State private var resultOK = false

    var body: some View {
        @Bindable var pc = pc
        NavigationStack {
            Form {
                Section {
                    TextField("例: my-pc.tail1234.ts.net", text: $pc.address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    if !pc.address.trimmingCharacters(in: .whitespaces).isEmpty, HomePC.baseURL(pc.address) == nil {
                        Text("アドレスの書き方が違います。").font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text("家の PC のアドレス")
                } footer: {
                    Text("LifeLog アプリの設定の「家の PC」の宛先と同じものです。Tailscale の住所（〜.ts.net か 100.…）なら、外からもつながります。家の Wi-Fi の中だけなら 192.168.… の番号でも使えます。ポートを書かなければ \(String(HomePC.port)) を使います。")
                }

                Section {
                    SecureField(pc.hasKey ? "入っています（変えるときだけ入れてください）" : "鍵を入れてください", text: $keyText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("鍵をしまう") {
                        pc.setKey(keyText)
                        keyText = ""
                        result = pc.hasKey ? "鍵をしまいました。" : "鍵を消しました。"
                        resultOK = pc.hasKey
                    }
                    .disabled(keyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if pc.hasKey {
                        Button("鍵を消す", role: .destructive) {
                            pc.setKey("")
                            result = "鍵を消しました。"
                            resultOK = false
                        }
                    }
                } header: {
                    Text("家の PC の鍵")
                } footer: {
                    Text("LifeLog アプリの設定に入れた「合言葉」（オーナーの鍵）と同じものです。この iPhone のキーチェーンにだけしまい、ほかには送りません。")
                }

                Section {
                    Toggle("モバイル通信でも使う", isOn: $pc.useCellular)
                    Button {
                        Task { await check() }
                    } label: {
                        HStack {
                            Text("つながるか確かめる")
                            if checking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!pc.isConfigured || checking)
                    if let result {
                        Label(result, systemImage: resultOK ? "checkmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(resultOK ? .green : .orange)
                            .font(.subheadline)
                    }
                }

                if pc.hasRecs {
                    MeSection()
                }

                Section("写真の扱い") {
                    Text("自分の写真と、服・理想の写真は、「試着」で送るボタンを押したときだけ家の PC に送ります。家の PC は、絵を作るときに Gemini に渡します。アプリの中には、選んだ写真とできた絵を、画面を開いているあいだだけ持ちます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    LabeledContent("版", value: Self.version)
                }
            }
            .navigationTitle("設定")
        }
    }

    private func check() async {
        checking = true
        defer { checking = false }
        do {
            try await pc.hello()
            result = pc.hasPhotos ? "家の PC につながりました（服の写真にも対応しています）。" : "家の PC につながりました。"
            resultOK = true
        } catch {
            result = error.localizedDescription
            resultOK = false
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short)（\(build)）"
    }
}
