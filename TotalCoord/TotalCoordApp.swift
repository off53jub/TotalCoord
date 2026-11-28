import SwiftUI

@main
struct TotalCoordApp: App {
    @State private var pc = HomePC()
    @State private var wardrobe = WardrobeStore()
    @State private var tryOn = TryOnModel()
    @State private var photos = PhotoStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(pc)
                .environment(wardrobe)
                .environment(tryOn)
                .environment(photos)
        }
    }
}

struct ContentView: View {
    @Environment(HomePC.self) private var pc
    @State private var tab: Page = .tryOn

    enum Page: Hashable { case wardrobe, tryOn, settings }

    var body: some View {
        TabView(selection: $tab) {
            WardrobeView()
                .tabItem { Label("クローゼット", systemImage: "hanger") }
                .tag(Page.wardrobe)
            TryOnView()
                .tabItem { Label("試着", systemImage: "wand.and.stars") }
                .tag(Page.tryOn)
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
                .tag(Page.settings)
        }
        .onAppear {
            // 初めて開いたとき（家の PC の宛先と鍵がまだ無いとき）は、設定から
            if !pc.isConfigured { tab = .settings }
        }
    }
}
