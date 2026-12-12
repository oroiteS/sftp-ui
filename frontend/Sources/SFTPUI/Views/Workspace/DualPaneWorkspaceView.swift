import SwiftUI

/// Main workspace body switching cleanly between Dual-Pane SFTP Browser (`HSplitView`) and Diff Compare mode.
public struct DualPaneWorkspaceView: View {
    @Bindable public var store: AppStore
    @Bindable public var tab: WorkspaceTabState

    /// Creates a `DualPaneWorkspaceView` for `tab`.
    public init(store: AppStore, tab: WorkspaceTabState) {
        self.store = store
        self.tab = tab
    }

    /// Renders either the dual-pane split view or the inline directory diff view.
    public var body: some View {
        Group {
            if tab.viewMode == .diff {
                DiffCompareView(store: store, tab: tab)
            } else {
                HSplitView {
                    PaneDropTarget(pane: FilePaneView(store: store, tab: tab, side: .local))
                        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                    PaneDropTarget(pane: FilePaneView(store: store, tab: tab, side: .remote))
                        .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}
