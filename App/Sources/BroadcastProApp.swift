import SwiftUI

@main
struct BroadcastProApp: App {
    @StateObject private var engine = BroadcastEngine()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
                .onAppear {
                    engine.preparePreview()
                    engine.autostartIfRequested()
                }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { engine.appDidBecomeActive() }
        }
    }
}
