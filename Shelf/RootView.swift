import SwiftUI
import UIKit

struct RootView: View {
    @Environment(ShelfModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.isRestoring {
                ProgressView("Opening Shelf")
                    .controlSize(.large)
            } else if model.accounts.isEmpty {
                LoginView()
            } else {
                MainTabView()
            }
        }
        .task {
            await model.restoreIfNeeded()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10 * 60 * 1_000_000_000)
                await model.refreshTokensQuietly()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await model.syncDownloadProgressToServer()
            }
        }
        .fullScreenCover(item: Bindable(model).activeReader) { launch in
            ReaderScreen(launch: launch)
        }
        .fullScreenCover(item: Bindable(model).activeAudiobook) { launch in
            AudiobookPlayerView(launch: launch)
        }
    }
}

private enum MainTab: Hashable {
    case library
    case search
    case downloads
    case settings
}

struct MainTabView: View {
    @Environment(ShelfModel.self) private var model
    @State private var selectedTab: MainTab = .library

    private var showsSearch: Bool {
        model.hasKavitaAccounts || model.hasAudiobookshelfAccounts
    }

    private var showsDownloads: Bool {
        model.hasKavitaAccounts || model.hasAudiobookshelfAccounts
    }

    private var tabOrder: [MainTab] {
        var order: [MainTab] = [.library]
        if showsSearch { order.append(.search) }
        if showsDownloads { order.append(.downloads) }
        order.append(.settings)
        return order
    }

    var body: some View {
        TabView(selection: tabSelection) {
            HomeView()
                .tabItem {
                    Label(
                        model.hasKavitaAccounts ? "Library" : "Listen",
                        systemImage: model.hasKavitaAccounts ? "books.vertical" : "headphones"
                    )
                }
                .tag(MainTab.library)

            if showsSearch {
                SearchView()
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    .tag(MainTab.search)
            }

            if showsDownloads {
                DownloadsView()
                    .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
                    .tag(MainTab.downloads)
            }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(MainTab.settings)
        }
        .background {
            TabBarReselectObserver(tabOrder: tabOrder) { tab in
                if tab == .search {
                    model.requestSearchFocus()
                }
            }
        }
    }

    private var tabSelection: Binding<MainTab> {
        Binding(
            get: { selectedTab },
            set: { newValue in
                if newValue == .search, selectedTab == .search {
                    model.requestSearchFocus()
                }
                selectedTab = newValue
            }
        )
    }
}

/// Detects a second tap on the already-selected tab via UIKit’s tab bar delegate.
private struct TabBarReselectObserver: UIViewControllerRepresentable {
    var tabOrder: [MainTab]
    var onReselect: (MainTab) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(tabOrder: tabOrder, onReselect: onReselect)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        context.coordinator.anchor
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.tabOrder = tabOrder
        context.coordinator.onReselect = onReselect
        context.coordinator.attachIfNeeded()
    }

    final class Coordinator: NSObject, UITabBarControllerDelegate {
        var tabOrder: [MainTab]
        var onReselect: (MainTab) -> Void
        let anchor = UIViewController()
        private weak var observedTabBar: UITabBarController?

        init(tabOrder: [MainTab], onReselect: @escaping (MainTab) -> Void) {
            self.tabOrder = tabOrder
            self.onReselect = onReselect
        }

        func attachIfNeeded() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let tab = self.findTabBarController(from: self.anchor) else { return }
                if self.observedTabBar !== tab {
                    tab.delegate = self
                    self.observedTabBar = tab
                }
            }
        }

        func tabBarController(
            _ tabBarController: UITabBarController,
            shouldSelect viewController: UIViewController
        ) -> Bool {
            if tabBarController.selectedViewController == viewController,
               let index = tabBarController.viewControllers?.firstIndex(of: viewController),
               tabOrder.indices.contains(index) {
                onReselect(tabOrder[index])
            }
            return true
        }

        private func findTabBarController(from controller: UIViewController) -> UITabBarController? {
            var current: UIViewController? = controller
            while let c = current {
                if let tab = c as? UITabBarController { return tab }
                if let tab = c.tabBarController { return tab }
                current = c.parent
            }
            var responder: UIResponder? = controller.view
            while let r = responder {
                if let tab = r as? UITabBarController { return tab }
                responder = r.next
            }
            return nil
        }
    }
}
