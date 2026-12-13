import AppKit
import SwiftUI

/// A second canvas inside the right pane, driven by its own embedded `WindowSession`
/// (own camera, selection and page state; documents/streaming shared with every window).
struct RightSplitCanvasPane: View {
    @EnvironmentObject var controller: WorkspaceController
    @ObservedObject var split: WindowSession

    var body: some View {
        Group {
            if let doc = split.activeCanvas {
                HitClippedView(camera: split.camera) {
                    ZoomContainerView(camera: split.camera, zoom: split.zoom, doc: doc)
                        .environmentObject(controller)
                        .environmentObject(split)
                        .environmentObject(controller.agents)
                }
            } else {
                Text("This canvas is no longer available.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environmentObject(split)
        .clipped()
        .background(Theme.canvasBackground)
    }
}

/// Header actions for the split canvas: title, swap, pop out, fit, close.
struct SplitHeaderActions: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    @ObservedObject var split: WindowSession

    var body: some View {
        HStack(spacing: 2) {
            if let doc = split.activeCanvas {
                Text(doc.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .frame(maxWidth: 120)
                    .padding(.trailing, 4)
            }
            icon("arrow.left.arrow.right", "Swap with Main Canvas") { session.swapSplitWithMain() }
            icon("macwindow.badge.plus", "Open in New Window") {
                if let id = split.activeCanvasId {
                    session.closeSplit()
                    AppDelegate.shared?.openCanvasInNewWindow(id)
                }
            }
            icon("viewfinder", "Fit All") { split.fitAll() }
            icon("rectangle.badge.xmark", "Close Split") { session.closeSplit() }
        }
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11.5, weight: .medium)).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.textSecondary)
        .help(help)
    }
}
