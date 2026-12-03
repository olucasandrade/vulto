import AppKit
import SwiftUI
import VultoCore

@MainActor
final class ActivityNotchPanel: NSPanel {
    private let host: ActivityNotchHostingView

    init(frame: CGRect, view: ActivityNotchView) {
        host = ActivityNotchHostingView(rootView: view)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        contentView = host
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(frame: CGRect, view: ActivityNotchView) {
        host.rootView = view
        if self.frame != frame { setFrame(frame, display: true) }
        if !isVisible || !isOnActiveSpace { orderFrontRegardless() }
    }

    static func placement() -> (frame: CGRect, sideWidth: CGFloat)? {
        for screen in NSScreen.screens where screen.safeAreaInsets.top >= 24 {
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
                  left.maxX < right.minX else { continue }
            let sideWidth = min(33, left.width, right.width)
            guard sideWidth >= 28 else { continue }

            let height = screen.safeAreaInsets.top
            let width = right.minX - left.maxX + 2 * sideWidth
            let frame = CGRect(x: left.maxX - sideWidth, y: screen.frame.maxY - height, width: width, height: height)
            return (frame, sideWidth)
        }
        return nil
    }
}

struct ActivityNotchView: View {
    let id: ActivityState.Item
    let appIcon: NSImage
    let statusSymbol: String
    let sideWidth: CGFloat
    let count: Int
    let summary: String
    let tooltip: String
    let open: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cue = 0

    var body: some View {
        Button(action: open) {
            HStack(spacing: 0) {
                ActivityMascot(fallback: appIcon)
                    .frame(width: 13, height: 13)
                    .clipped()
                    .padding(.leading, 5)
                    .frame(width: sideWidth)
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    Image(systemName: statusSymbol)
                        .font(.system(size: 13, weight: .medium))
                        .symbolEffect(.pulse.wholeSymbol, options: .repeating.speed(0.6),
                                      isActive: !reduceMotion && id.status == .running)
                        .symbolEffect(.pulse.wholeSymbol, value: cue)
                        .task(id: id.status) {
                            if !reduceMotion, id.status != .running { cue += 1 }
                        }
                    if count > 1 {
                        Text(count > 9 ? "9+" : count.formatted())
                            .font(.system(size: 8, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.70))
                    }
                }
                .foregroundStyle(statusColor)
                .padding(.trailing, 5)
                .frame(width: sideWidth)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { ActivityNotchShape().fill(.black) }
            .contentShape(ActivityNotchShape())
        }
        .id(id.id)
        .buttonStyle(.plain)
        .ignoresSafeArea()
        .help(tooltip)
        .accessibilityLabel(summary)
    }

    private var statusColor: Color {
        switch id.status {
        case .waiting: Color(red: 1, green: 0.79, blue: 0.42)
        case .ended(.failure): Color(red: 1, green: 0.51, blue: 0.48)
        case .ended(.success): Color(red: 0.58, green: 0.87, blue: 0.70)
        default: .white.opacity(0.83)
        }
    }
}

private struct ActivityMascot: View {
    let fallback: NSImage

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playing = false

    private static let wink = Bundle.main.url(forResource: "vulto-wink", withExtension: "gif")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        ActivityGIF(image: Self.wink ?? fallback, playing: playing && !reduceMotion)
            .allowsHitTesting(false)
            .task(id: reduceMotion) {
                guard !reduceMotion, Self.wink != nil else {
                    playing = false
                    return
                }
                playing = true
                // The bundled GIF loops, so stop AppKit playback after its three-second cycle.
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
                playing = false
            }
    }
}

private struct ActivityGIF: NSViewRepresentable {
    let image: NSImage
    let playing: Bool

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = false
        view.imageScaling = .scaleProportionallyUpOrDown
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if view.image !== image { view.image = image }
        if view.animates != playing { view.animates = playing }
    }

    static func dismantleNSView(_ view: NSImageView, coordinator: ()) {
        view.animates = false
    }
}

private struct ActivityNotchShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sideInset: CGFloat = 5
        let shoulder: CGFloat = 6
        let bottomRadius = min(12, rect.height / 2)
        let left = rect.minX + sideInset
        let right = rect.maxX - sideInset

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: right, y: rect.minY + shoulder),
                          control: CGPoint(x: right, y: rect.minY))
        path.addLine(to: CGPoint(x: right, y: rect.maxY - bottomRadius))
        path.addQuadCurve(to: CGPoint(x: right - bottomRadius, y: rect.maxY),
                          control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: left + bottomRadius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.maxY - bottomRadius),
                          control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: left, y: rect.minY + shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY),
                          control: CGPoint(x: left, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

private final class ActivityNotchHostingView: NSHostingView<ActivityNotchView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
