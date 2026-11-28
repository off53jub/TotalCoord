import SwiftUI

@main
struct TotalCoordApp: App {
    @State private var pc = HomePC()
    @State private var wardrobe = WardrobeStore()
    @State private var tryOn = TryOnModel()
    @State private var photos = PhotoStore()
    @State private var recs = RecsModel()
    @State private var router = Router()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(pc)
                .environment(wardrobe)
                .environment(tryOn)
                .environment(photos)
                .environment(recs)
                .environment(router)
        }
    }
}

struct ContentView: View {
    @Environment(HomePC.self) private var pc
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.page) {
            RecsView()
                .tabItem { Label("おすすめ", systemImage: "sparkles") }
                .tag(Router.Page.recs)
            WardrobeView()
                .tabItem { Label("クローゼット", systemImage: "hanger") }
                .tag(Router.Page.wardrobe)
            TryOnView()
                .tabItem { Label("試着", systemImage: "wand.and.stars") }
                .tag(Router.Page.tryOn)
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
                .tag(Router.Page.settings)
        }
        .onAppear {
            // 初めて開いたとき（家の PC の宛先と鍵がまだ無いとき）は、設定から
            if !pc.isConfigured { router.page = .settings }
        }
    }
}
