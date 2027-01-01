import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RootTabView: View {
    @State private var selection = 0
    @StateObject private var selfTest = SelfTestManager()
    @EnvironmentObject private var engineManager: EnginePackManager

    var body: some View {
        TabView(selection: $selection) {
            WorkspacesView()
                .tabItem {
                    Image(systemName: "square.grid.2x2")
                    Text("工作台")
                }
                .tag(0)

            PluginLibraryView()
                .tabItem {
                    Image(systemName: "puzzlepiece.extension")
                    Text("插件库")
                }
                .tag(1)

            InstalledAppsView()
                .tabItem {
                    Image(systemName: "iphone.and.arrow.forward")
                    Text("已装应用")
                }
                .tag(2)

            HistoryDiagnosticsView()
                .tabItem {
                    Image(systemName: "stethoscope")
                    Text("历史诊断")
                }
                .tag(3)

            SettingsView()
                .tabItem {
                    Image(systemName: "gearshape")
                    Text("设置")
                }
                .tag(4)
        }
        .accentColor(.whalePrimary)
        .environmentObject(selfTest)
        .onAppear {
            if !selfTest.hasRun && !selfTest.isRunning {
                selfTest.run(enginePath: engineManager.activeEnginePath, engineSHAOK: engineManager.activePack?.shaOK ?? false)
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var completion: (() -> Void)?

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            completion?()
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ShareButton: View {
    let url: URL
    var title: String = "分享文件"
    @State private var showingShare = false

    var body: some View {
        Button {
            showingShare = true
        } label: {
            Label(title, systemImage: "square.and.arrow.up")
        }
        .sheet(isPresented: $showingShare) {
            ShareSheet(items: [url])
        }
    }
}

struct FileImportButton: View {
    let title: String
    let systemImage: String
    let contentTypes: [UTType]
    let onImport: (URL) -> Void
    @State private var showingImporter = false

    init(
        title: String,
        systemImage: String = "folder",
        extensions: [String] = ["ipa", "tipa"],
        onImport: @escaping (URL) -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.contentTypes = extensions.compactMap { UTType(filenameExtension: $0) ?? UTType.data }
        self.onImport = onImport
    }

    var body: some View {
        Button {
            showingImporter = true
        } label: {
            Label(title, systemImage: systemImage)
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: contentTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { onImport(url) }
            case .failure:
                break
            }
        }
    }
}

extension View {
    func whaleNavigationTitle(_ title: String) -> some View {
        navigationTitle(title)
    }
}
