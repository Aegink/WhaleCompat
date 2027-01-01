import Foundation
import SwiftUI

@main
struct WhaleCompatApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var coordinator = ConversionCoordinator()
    @StateObject private var engineManager = EnginePackManager()
    @StateObject private var workspaceStore = WorkspaceStore()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(appState)
                .environmentObject(coordinator)
                .environmentObject(engineManager)
                .environmentObject(workspaceStore)
                .onAppear {
                    appState.bootstrap()
                    engineManager.bootstrap()
                    workspaceStore.bootstrap()
                    coordinator.recoverInterruptedTasks(workspaceStore: workspaceStore, appState: appState)
                }
        }
    }
}
