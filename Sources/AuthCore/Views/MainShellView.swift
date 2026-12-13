import AppKit
import SwiftUI

/// Collapsible sidebar + context-aware toolbar + Canvas/Page zoomable container.
struct MainShellView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession

    var body: some View {
        ZStack(alignment: .top) {
            shell
            if session.paletteScope != nil {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { session.closePalette() }
                    .transition(.opacity)
                CommandPaletteView(model: session.palette)
                    .padding(.top, 84)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
            if session.showUsageModal {
                Color.black.opacity(0.42)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { session.showUsageModal = false }
                    .transition(.opacity)
                UsageDashboardView(quotaService: controller.quotaService)
                    .environmentObject(controller)
                    .environmentObject(session)
                    .environmentObject(controller.agents)
                    .padding(.top, 72)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
            if let groupId = session.compareVariantGroupId {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { session.compareVariantGroupId = nil }
                    .transition(.opacity)
                VariantCompareView(groupId: groupId)
                    .environmentObject(controller)
                    .environmentObject(session)
                    .padding(.top, 56)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = controller.toast {
                ToastPill(toast: toast)
                    .id(toast.id)
                    .padding(.bottom, 96)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.14), value: session.paletteScope)
        .animation(.easeOut(duration: 0.16), value: session.showUsageModal)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: controller.toast)
        .background(Theme.canvasBackground)
        .ignoresSafeArea()
        .frame(minWidth: 960, minHeight: 640)
        .preferredColorScheme(controller.preferences.appearance.colorScheme)
        .background(WindowAccessor { session.window = $0 })
        .sheet(item: $session.focusGroup) { group in
            SelectedFocusView(group: group)
                .environmentObject(controller)
                .environmentObject(session)
        }
        .sheet(isPresented: $session.showReviewFlow) {
            LaunchReviewFlowView().environmentObject(controller).environmentObject(session)
        }
        .sheet(isPresented: $session.showComparisonSettings) {
            AgentComparisonSettings()
                .environmentObject(controller)
                .environmentObject(controller.agents)
        }
        .sheet(isPresented: $session.showCodexImport) {
            CodexImportView()
                .environmentObject(controller)
                .environmentObject(session)
        }
    }

    private var shell: some View {
        HStack(spacing: 0) {
            if session.sidebarVisible {
                HStack(spacing: 0) {
                    SidebarView()
                        .frame(width: Theme.sidebarWidth)
                    Rectangle().fill(Theme.divider).frame(width: 1)
                }
                .contentShape(Rectangle())
                .transition(.move(edge: .leading))
                .zIndex(25)
            }
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    TopBarView()
                        .frame(height: Theme.toolbarHeight)
                    Rectangle().fill(Theme.divider).frame(height: 1)
                }
                .zIndex(30)
                ZStack(alignment: .top) {
                    if let doc = session.activeCanvas {
                        // AppKit-level hit clip: cards panned above the canvas can never take top-bar clicks.
                        HitClippedView(camera: session.camera) {
                            ZoomContainerView(camera: session.camera, zoom: session.zoom, doc: doc)
                                .environmentObject(controller)
                                .environmentObject(session)
                                .environmentObject(controller.agents)
                        }
                    } else {
                        Theme.canvasBackground
                    }
                    if let p = controller.signInProvider { SignInBanner(provider: p) }
                    if controller.preferences.showPerformanceHUD && !session.isPageMode {
                        PerformanceHUDView(monitor: controller.resourceMonitor)
                            .padding(.top, 12)
                            .padding(.trailing, 14)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .allowsHitTesting(false)
                    }
                }
                .clipped()
                .contentShape(Rectangle())
                .zIndex(0)
            }
            if session.rightPaneVisible {
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.divider).frame(width: 1)
                    RightAuxiliaryPane()
                }
                .contentShape(Rectangle())
                .transition(.move(edge: .trailing))
                .zIndex(25)
            }
        }
    }
}

// MARK: - Zoom container (Canvas ↔ Page)

struct ZoomContainerView: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let camera: CanvasCamera
    @ObservedObject var zoom: ZoomState
    let doc: CanvasDocument

    var body: some View {
        GeometryReader { geo in
            let full = CGRect(origin: .zero, size: geo.size)
            let inPage = session.pageBlockId != nil
            let p = clamp(inPage && zoom.morphProgress.isFinite ? zoom.morphProgress : 0, 0, 1.05)
            let charge = clamp(inPage && zoom.exitCharge.isFinite ? zoom.exitCharge : 0, 0, 1)
            ZStack(alignment: .topLeading) {
                InfiniteCanvasView(camera: camera, doc: doc, interactive: !inPage && session.paletteScope == nil,
                                   isBackgroundedByPage: inPage && !zoom.isMorphing)
                    .scaleEffect(max(0.5, 1 + 0.04 * p * (1 - charge)))
                    .opacity(Double(clamp(lerp(1, 0.15, p) + 0.45 * charge * p, 0, 1)))
                    .allowsHitTesting(!inPage)

                if let id = session.pageBlockId {
                    ZStack {
                        BlockPageView(blockId: id)
                            .id(id)
                            .transition(glideTransition)
                    }
                    .modifier(PageMorph(progress: zoom.morphProgress, charge: zoom.exitCharge, from: zoom.cardRect, to: full))

                    ExitHint(charge: zoom.exitCharge)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 14)
                        .allowsHitTesting(false)

                    PageGestureHost(isEnabled: !zoom.isMorphing || zoom.morphProgress > 0.5,
                                    onCharge: { session.updateExitCharge($0) },
                                    onCommit: { session.commitExitCharge() },
                                    onSnapBack: { session.snapBackExitCharge() })
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .environment(\.inspectMarkdownFile, { path, line in
                session.inspectFile(path: path, line: line)
            })
        }
    }

    private var glideTransition: AnyTransition {
        let dx: CGFloat = 120
        return .asymmetric(
            insertion: .offset(x: zoom.glideForward ? dx : -dx).combined(with: .opacity),
            removal: .offset(x: zoom.glideForward ? -dx : dx).combined(with: .opacity))
    }
}

/// Morphs the full-size page from the card rect (progress 0) to the viewport (progress 1), and
/// applies the rubber-band exit charge (scale-down + rounded corners).
struct PageMorph: ViewModifier, Animatable {
    var progress: CGFloat
    var charge: CGFloat
    let from: CGRect
    let to: CGRect

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, charge) }
        set { progress = newValue.first; charge = newValue.second }
    }

    struct Geometry {
        let rect: CGRect
        let contentScale: CGFloat
        let chargeScale: CGFloat
        let radius: CGFloat
        let opacity: Double
    }

    static func compute(progress: CGFloat, charge: CGFloat, from: CGRect, to: CGRect) -> Geometry {
        let p = clamp(progress.isFinite ? progress : 0, 0, 1.05)
        let c = clamp(charge.isFinite ? charge : 0, 0, 1)
        let safeToW = max(to.width.isFinite ? to.width : 1, 1)
        let safeToH = max(to.height.isFinite ? to.height : 1, 1)
        let safeTo = CGRect(x: 0, y: 0, width: safeToW, height: safeToH)
        let source = (from.width.isFinite && from.height.isFinite && from.minX.isFinite && from.minY.isFinite && from.width > 1 && from.height > 1)
            ? from
            : CGRect(x: safeToW / 2 - TreeLayoutEngine.cardWidth / 2,
                     y: safeToH / 2 - TreeLayoutEngine.cardHeight / 2,
                     width: TreeLayoutEngine.cardWidth,
                     height: TreeLayoutEngine.cardHeight)
        let rect = lerpRect(source, safeTo, p)
        let contentScale = max(0.05, lerp(source.width / safeToW, 1, p))
        let chargeScale = max(0.5, 1 - 0.09 * pow(c, 0.85))
        let radius = max(0, lerp(Theme.cardRadius, 0, clamp(p, 0, 1)) + 18 * c)
        let opacity = Double(clamp(0.2 + p * 1.6, 0, 1))
        return Geometry(rect: rect, contentScale: contentScale, chargeScale: chargeScale, radius: radius, opacity: opacity)
    }

    func body(content: Content) -> some View {
        let g = Self.compute(progress: progress, charge: charge, from: from, to: to)
        let p = clamp(progress.isFinite ? progress : 0, 0, 1)
        let c = clamp(charge.isFinite ? charge : 0, 0, 1)
        return content
            .frame(width: max(to.width, 1), height: max(to.height, 1))
            .scaleEffect(g.contentScale, anchor: .topLeading)
            .frame(width: max(g.rect.width, 1), height: max(g.rect.height, 1), alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: g.radius, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: g.radius, style: .continuous)
                    .fill(Theme.canvasBackground)
                    .shadow(color: .black.opacity(0.25 * Double(max(c, 1 - p))), radius: 24, y: 8)
            )
            .scaleEffect(g.chargeScale, anchor: .center)
            .offset(x: g.rect.minX, y: g.rect.minY)
            .opacity(g.opacity)
    }
}

/// Calm pill + progress ring shown while pinching out of a page.
struct ExitHint: View {
    let charge: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().stroke(Theme.textTertiary.opacity(0.3), lineWidth: 2.5)
                Circle().trim(from: 0, to: charge)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 16, height: 16)
            Text(charge >= 1 ? "Release to view Canvas" : "Keep pinching to zoom out to Canvas")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(Theme.popoverBackground.opacity(0.94)))
        .overlay(Capsule().strokeBorder(Theme.cardBorder))
        .opacity(Double(clamp(charge * 3, 0, 1)))
        .scaleEffect(0.9 + 0.1 * clamp(charge * 3, 0, 1))
    }
}

struct SignInBanner: View {
    @EnvironmentObject var controller: WorkspaceController
    @EnvironmentObject var session: WindowSession
    let provider: AgentProvider

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(Theme.warning)
            Text("\(provider.displayName) needs you to sign in.").font(.system(size: 12.5, weight: .medium))
            Button("Sign in…") { controller.signIn(provider) }.buttonStyle(.borderedProminent).controlSize(.small)
            Button("Dismiss") { controller.signInProvider = nil }.buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Theme.warning.opacity(0.4)))
        .padding(.top, 12)
    }
}

/// Hands the hosting `NSWindow` to the session (key-window routing of menus and shortcuts).
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ nsView: Probe, context: Context) { nsView.onWindow = onWindow }
}
