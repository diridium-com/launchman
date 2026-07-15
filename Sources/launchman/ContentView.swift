import SwiftUI
import LaunchdKit

struct ContentView: View {
    @State private var store = ServiceStore()

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
        } content: {
            ServiceListView(store: store)
        } detail: {
            ServiceDetailView(store: store)
        }
        .frame(minWidth: 940, minHeight: 580)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let lastRefresh = store.lastRefresh {
                    Text("Updated \(Text(lastRefresh, style: .relative)) ago")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if store.isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
                Button {
                    Task { await store.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(store.isLoading)
                .help("Reload plists and launchd state")
            }
        }
        .onChange(of: store.selectedSection) {
            store.pruneSelection()
        }
        .task {
            await store.refresh()
        }
    }
}
