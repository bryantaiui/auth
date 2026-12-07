import AppKit
import SwiftUI

/// Collapsible sidebar + context-aware toolbar + Canvas/Page zoomable container.
struct MainShellView: View {
    @EnvironmentObject var controller: WorkspaceController

    var body: some View {
        ZStack(alignment: .top) {
            shell
            if controller.paletteScope != nil {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { controller.closePalette() }
                    .transition(.opacity)
                CommandPaletteView(model: controller.palette)
                    .padding(.top, 84)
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
        .animation(.easeOut(duration: 0.14), value: controller.paletteScope)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: controller.toast)
        .background(Theme.canvasBackground)
        .ignoresSafeArea()
        .frame(minWidth: 960, minHeight: 640)
        .preferredColorScheme(controller.preferences.appearance.colorScheme)
    }

    private var shell: some View {
        HStack(spacing: 0) {
            if controller.preferences.sidebarVisible {
                SidebarView()
                    .frame(width: Theme.sidebarWidth)
                    .transition(.move(edge: .leading))
                Rectangle().fill(Theme.divider).frame(width: 1)
            }
            VStack(spacing: 0) {
                TopBarView(camera: controller.camera)
                    .frame(height: Theme.toolbarHeight)
                Rectangle().fill(Theme.divider).frame(height: 1)
                ZStack(alignment: .top) {
                    if let doc = controller.activeCanvas {
                        ZoomContainerView(camera: controller.camera, zoom: controller.zoom, doc: doc)
                    } else {
                        Theme.canvasBackground
                    }
                    if let p = controller.signInProvider { SignInBanner(provider: p) }
                }
            }
            if controller.preferences.terminalVisible {
                Rectangle().fill(Theme.divider).frame(width: 1)
                RightTerminalPane(model: controller.terminal)
                    .transition(.move(edge: .trailing))
            }
        }
    }
}

// MARK: - Zoom container (Canvas ↔ Page)

struct ZoomContainerView: View {
    @EnvironmentObject var controller: WorkspaceController
    @ObservedObject var camera: CanvasCamera
    @ObservedObject var zoom: ZoomState
    let doc: CanvasDocument

    var body: some View {
        GeometryReader { geo in
            let full = CGRect(origin: .zero, size: geo.size)
            let inPage = controller.pageBlockId != nil
            let p = clamp(inPage && zoom.morphProgress.isFinite ? zoom.morphProgress : 0, 0, 1.05)
            let charge = clamp(inPage && zoom.exitCharge.isFinite ? zoom.exitCharge : 0, 0, 1)
            ZStack(alignment: .topLeading) {
                InfiniteCanvasView(camera: camera, doc: doc, interactive: !inPage && controller.paletteScope == nil)
                    .scaleEffect(max(0.5, 1 + 0.04 * p * (1 - charge)))
                    .opacity(Double(clamp(lerp(1, 0.15, p) + 0.45 * charge * p, 0, 1)))
                    .allowsHitTesting(!inPage)

                if let id = controller.pageBlockId {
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
                                    onCharge: { controller.updateExitCharge($0) },
                                    onCommit: { controller.commitExitCharge() },
                                    onSnapBack: { controller.snapBackExitCharge() })
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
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
            .shadow(color: .black.opacity(0.25 * Double(max(c, 1 - p))), radius: 24, y: 8)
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
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Theme.cardBorder))
        .opacity(Double(clamp(charge * 3, 0, 1)))
        .scaleEffect(0.9 + 0.1 * clamp(charge * 3, 0, 1))
    }
}

struct SignInBanner: View {
    @EnvironmentObject var controller: WorkspaceController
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
