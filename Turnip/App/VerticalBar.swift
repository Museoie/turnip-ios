import SwiftUI
import UIKit

/// The system's vertical bar on iPhone Duo: the column along one side of the screen that holds the
/// status bar and, in apps built from the system's own bars, their toolbar items and tab bar
/// (Apple's "Prepare your app for iPhone Duo" and "Raise the bar with iPhone Duo" tech talks). It
/// shows on the outer display, and on the inner display in landscape, and reaches an app built with
/// the iOS 27.1 SDK as a safe-area inset on that one side only — 84 pt in the iOS 27.1 simulator,
/// against none on the other side — where every earlier iPhone held upright, the only way Turnip
/// runs, has no side inset at all. A build with an older SDK runs beside the column instead and
/// never sees it, so nothing here changes anything there.
///
/// Turnip's tab bar and Home's filter and settings controls are its own views, not the system's
/// bars, and the system only moves the bars of its own navigation containers into the column. So
/// `RootTabView` lays them out there itself, stacked as the guidance stacks the column — the
/// status bar at the top, the page's own controls under it, the tab bar at the foot — and keeps the
/// pager to the safe area beside it.
struct VerticalBar: Equatable {
    let edge: HorizontalEdge
    let width: CGFloat

    /// The narrowest side inset read as the vertical bar. A side inset that only rounds a corner or
    /// keeps clear of a camera is a few points; the bar's is 84.
    static let minimumWidth: CGFloat = 44

    /// The gap between the status UI's reserved region and the first control under it: about what
    /// the system leaves above its own bar items in the column.
    static let statusBarSpacing: CGFloat = 16
    /// How much further down the column a screen that runs the camera starts its controls. While
    /// the camera is on, the system puts its camera-in-use indicator, a capsule with a green dot,
    /// at the head of the column, above the time, and the status bar's glyphs move down under it:
    /// on a device the time and connection glyphs sat 25 pt lower on the camera than on the clip
    /// editor. The simulator has no camera to show the indicator, so whether the status UI's
    /// reserved region grows to take it in is unmeasured; the room is kept here on top of the
    /// region either way, with a few points to spare.
    static let cameraIndicatorClearance: CGFloat = 32

    init(edge: HorizontalEdge, width: CGFloat) {
        self.edge = edge
        self.width = width
    }

    /// The vertical bar the safe area reports, or nil without one: the side whose inset is at least
    /// `minimumWidth` wider than the other's. Insets that match on both sides are a margin, not a
    /// bar, and the two sides are read independently, never as one value doubled.
    init?(safeAreaInsets insets: EdgeInsets) {
        let difference = insets.trailing - insets.leading
        if difference >= Self.minimumWidth {
            self.init(edge: .trailing, width: insets.trailing)
        } else if -difference >= Self.minimumWidth {
            self.init(edge: .leading, width: insets.leading)
        } else {
            return nil
        }
    }

    /// The furthest down a column its controls start, as a share of its height. The status UI
    /// takes 174 pt of the outer display's 678 pt column, and more while it shows more. Regions
    /// reaching past this read as covering the column rather than heading it, so the controls
    /// stop here, still on screen and clear of the tab bar at the column's foot.
    static let controlsTopMaximumShare: CGFloat = 1.0 / 2.0

    /// How far down a column `columnSize` big its controls start: `statusBarSpacing` under the
    /// active occlusions that reach down from its top, given in the column's own coordinate space,
    /// and never past `controlsTopMaximumShare` of it. That is the status UI — whose region can be
    /// taller while it shows more, such as Maps' directions — and the outer display's camera cutout
    /// inside it. A region starting further down than the spacing under the ones above it leaves
    /// the controls room above it, so it's no part of the top.
    static func controlsTop(below occlusions: [CGRect], columnSize: CGSize) -> CGFloat {
        let crossing = occlusions
            .filter { !$0.isEmpty && $0.minX < columnSize.width && $0.maxX > 0 }
            .sorted { $0.minY < $1.minY }
        var covered: CGFloat = 0
        for region in crossing where region.minY < covered + statusBarSpacing {
            covered = max(covered, region.maxY)
        }
        return min(covered + statusBarSpacing, columnSize.height * controlsTopMaximumShare)
    }

    /// `controlsTop(below:columnSize:)` for the column `column` measures, from the regions the
    /// system reserves over it (`occlusionFrames`).
    static func controlsTop(in column: GeometryProxy) -> CGFloat {
        controlsTop(below: column.occlusionFrames, columnSize: column.size)
    }
}

extension GeometryProxy {
    /// The regions the system reserves over this view for what covers it, the status UI and a
    /// camera cutout among them, in the view's own coordinate space. None before iOS 27.1, which
    /// has neither the vertical bar nor the corner block, and none in a build with an SDK that
    /// predates the call: the build runs beside both and never sees them (`VerticalBar`). The
    /// call is declared from the iOS 27.1 SDK on, so it's compiled in only where SwiftUICore's
    /// module version is at least the iOS 27.2 SDK's 8.1.
    fileprivate var occlusionFrames: [CGRect] {
        #if canImport(SwiftUICore, _version: 8.1)
        if #available(iOS 27.1, *) {
            return reservedRegions(kind: .occlusion).map(\.frame)
        }
        #endif
        return []
    }
}

/// iPhone Duo's inner display held upright: no vertical bar, and the status UI a block in the top
/// trailing corner that reaches down to the top of the safe area, beside the root pages' nav bar
/// items rather than above them (669 by 951 pt in the iOS 27.2 simulator, a 144 by 82 pt block
/// over an 82 pt top inset). Every other iPhone reports its status bar as a strip spanning the
/// window above the safe area: 402 by 54 pt over a 62 pt inset on an iPhone 18 Pro.
///
/// In the iOS 27.2 simulator, the bars in the pager lay their trailing items under the block: a
/// page's bar laid out off screen, as the pager lays out the page beside the current one, or laid
/// out before the display turned upright, keeps them there, and so does a screen pushed onto the
/// Profile's stack. The bars of screens presented over the window lay theirs clear of it. So in
/// this shape `RootTabView` lays the root pages' top controls out itself, outside the pager, and
/// the pages leave theirs out (`rootTopControlsOutsidePages`); the Profile's pushed screens put
/// their trailing items in a row of their own under the bar (`statusCornerRow`).
struct StatusCorner: Equatable {
    /// How far the block reaches in from the window's trailing edge.
    let width: CGFloat

    /// The widest share of the window read as the block. A region wider than this leaves the
    /// row no room beside it, so the pages keep their bars' own items.
    static let maximumShare: CGFloat = 1.0 / 2.0

    /// The block among the active occlusions given in the window's coordinate space, or nil
    /// without one: a region inside the window touching its top and trailing edges, no wider than
    /// `maximumShare` of it, and reaching down to `safeAreaTop`.
    init?(occlusions: [CGRect], windowSize: CGSize, safeAreaTop: CGFloat) {
        let tolerance: CGFloat = 0.5
        let blocks = occlusions.filter {
            !$0.isEmpty && $0.minY <= tolerance && $0.minX < windowSize.width
                && $0.maxX >= windowSize.width - tolerance
                && $0.width <= windowSize.width * Self.maximumShare && $0.maxY >= safeAreaTop - tolerance
        }
        guard let leadingEdge = blocks.map(\.minX).min() else { return nil }
        width = windowSize.width - leadingEdge
    }

    /// `init(occlusions:windowSize:safeAreaTop:)` for the window `window` measures, which has to
    /// span the whole window: a view inside the safe area doesn't reach the block, and the
    /// system reports only the regions over a view.
    init?(in window: GeometryProxy, safeAreaTop: CGFloat) {
        self.init(occlusions: window.occlusionFrames, windowSize: window.size, safeAreaTop: safeAreaTop)
    }
}

/// Whether the root pages' tab bar sits in the vertical bar beside the pager (`VerticalBar`) rather
/// than over the page: a page reads it to leave out the room it would keep clear for the floating
/// tab bar.
private struct RootControlsInVerticalBarKey: EnvironmentKey {
    static let defaultValue = false
}

/// Whether `RootTabView` draws the root pages' top controls, Home's filter and the settings gear,
/// itself, outside the pager: down the vertical bar (`VerticalBar`), or beside the status UI's
/// corner block (`StatusCorner`). A page reads it to leave its own out.
private struct RootTopControlsOutsidePagesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var rootControlsInVerticalBar: Bool {
        get { self[RootControlsInVerticalBarKey.self] }
        set { self[RootControlsInVerticalBarKey.self] = newValue }
    }

    var rootTopControlsOutsidePages: Bool {
        get { self[RootTopControlsOutsidePagesKey.self] }
        set { self[RootTopControlsOutsidePagesKey.self] = newValue }
    }
}

/// The vertical bar a screen past the root lays its top controls down, or nil anywhere else
/// (`VerticalBar`). Set where the bar is measured: by `RootTabView` for the pages and the camera,
/// and by the expansion containers for the screens they present, which cover the whole window
/// (`measuresVerticalBar`).
private struct VerticalBarKey: EnvironmentKey {
    static var defaultValue: VerticalBar? { nil }
}

extension EnvironmentValues {
    var verticalBar: VerticalBar? {
        get { self[VerticalBarKey.self] }
        set { self[VerticalBarKey.self] = newValue }
    }
}

/// A screen's top controls laid down iPhone Duo's vertical bar instead (`VerticalBar`): stacked
/// from under the status bar, the way `RootTabView` stacks the root pages' controls there and the
/// system stacks its own bar items. Fills its container and reaches past the safe area into the
/// bar's side, so it goes over a screen whose own frame spans the window; only the controls take
/// touches.
struct VerticalBarColumn<Content: View>: View {
    let bar: VerticalBar
    /// Room kept under `VerticalBar.controlsTop(in:)` before the first control: the camera's
    /// `VerticalBar.cameraIndicatorClearance`, none elsewhere.
    var extraTop: CGFloat = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        let side: Edge.Set = bar.edge == .leading ? .leading : .trailing
        // Measures the column itself, which reaches the top of the window, for the status UI's
        // region over it.
        GeometryReader { column in
            VStack(spacing: 12) {
                content()
            }
            .frame(width: column.size.width)
            .padding(.top, VerticalBar.controlsTop(in: column) + extraTop)
        }
        .frame(width: bar.width)
        .frame(
            maxWidth: .infinity, maxHeight: .infinity,
            alignment: bar.edge == .leading ? .topLeading : .topTrailing)
        // The window's whole height whatever the screen keeps clear at its foot, the keyboard
        // included: the controls start no further down than a share of the column's height, which
        // a column cut short there would pull up under the status UI.
        .ignoresSafeArea(.all, edges: side.union(.vertical))
    }
}

/// Where a screen pushed from the Profile hands its top controls on iPhone Duo, for `RootTabView`
/// to lay down the vertical bar. The Profile's pages keep to the safe area beside the bar, so a
/// screen pushed there can't reach the column itself; the root draws it for whichever screen still
/// up appeared last, and the screen hands its controls over again whenever they change. Every
/// screen up holds its controls here, not only the last: a screen that appears and disappears
/// again with no appearance of the one above it, as the one under a cancelled swipe back does,
/// hands the column back to that one.
@MainActor
final class VerticalBarSlot: ObservableObject {
    @Published private(set) var controls: AnyView?
    /// The screens up, each with its controls, in the order they appeared.
    private var holders: [(owner: UUID, controls: AnyView)] = []

    /// The screen whose controls the column draws: the last of those up to appear.
    var owner: UUID? { holders.last?.owner }

    /// `owner`'s controls take the column: the screen has just appeared.
    func show(_ controls: AnyView, for owner: UUID) {
        holders.removeAll { $0.owner == owner }
        holders.append((owner, controls))
        self.controls = controls
    }

    /// `owner`'s controls changed: redrawn only while they hold the column, so a screen still
    /// under a pushed one can't take it back, and kept for when they hold it again.
    func update(_ controls: AnyView, for owner: UUID) {
        guard let index = holders.firstIndex(where: { $0.owner == owner }) else { return }
        holders[index].controls = controls
        if index == holders.indices.last {
            self.controls = controls
        }
    }

    /// `owner` disappeared, and the screen that appeared last of those still up takes the column.
    /// On a push or a pop the system can tell the arriving screen before the leaving one, which
    /// keeps the column either way.
    func clear(for owner: UUID) {
        let held = self.owner == owner
        holders.removeAll { $0.owner == owner }
        if held {
            controls = holders.last?.controls
        }
    }
}

/// iPhone Duo's shape as the screens the Profile pushes read it, written by `RootTabView`: the
/// vertical bar (`VerticalBar`) and the status UI's corner block (`StatusCorner`), each nil outside
/// its shape, and the slot they hand their top controls to for the bar's column. Handed to each
/// screen as an object rather than as environment values: in the iOS 27.2 simulator a screen
/// pushed onto the Profile's stack reads those values on its first render only, and the keys'
/// defaults on every render after, so one pushed folded would draw its own bar items and leave
/// the column empty.
@MainActor
final class ProfileScreenShape: ObservableObject {
    struct Value: Equatable {
        var verticalBar: VerticalBar?
        var statusCorner: StatusCorner?
    }

    @Published private(set) var value = Value()
    /// Where the screen hands its top controls, which `RootTabView` lays down the vertical bar
    /// while there is one.
    let controls = VerticalBarSlot()

    var verticalBar: VerticalBar? { value.verticalBar }
    var statusCorner: StatusCorner? { value.statusCorner }

    /// The shape changed, or the window was first measured.
    func update(_ newValue: Value) {
        guard newValue != value else { return }
        value = newValue
    }
}

extension View {
    /// With the status UI's corner block (`corner` set), a pushed screen's trailing bar items in a
    /// row of the screen's own, directly under the bar and at its trailing edge, where a bar-less
    /// screen's row sits in that shape: the bar would lay them under the block (`StatusCorner`).
    /// Under the bar, not level with its title: the title is centered, so beside it there's room
    /// for one control short of the block, not two. Nothing without the block, where the items
    /// stay in the bar.
    func statusCornerRow<Controls: View>(
        _ corner: StatusCorner?, @ViewBuilder controls: () -> Controls
    ) -> some View {
        let built = controls()
        return safeAreaInset(edge: .top, spacing: 0) {
            if corner != nil {
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    built
                }
                .screenHeaderItemPlacement(hangsFromStatusBar: false)
            }
        }
    }

    /// Hands this view iPhone Duo's vertical bar as `\.verticalBar`, read from the safe area around
    /// it, for a view whose own frame reaches past the safe area, as the expansion containers' do:
    /// a `GeometryReader` inside one reports no inset on a side it reaches past, so a bar read there
    /// is always nil.
    func measuresVerticalBar() -> some View {
        GeometryReader { safeArea in
            self.environment(\.verticalBar, VerticalBar(safeAreaInsets: safeArea.safeAreaInsets))
        }
        // The keyboard's inset is never at a side, so it can't make or change the bar; ignored, so
        // the keyboard coming up doesn't resize this.
        .ignoresSafeArea(.keyboard)
    }

    /// On iPhone Duo (`bar` set), lays a screen's top controls down the vertical bar over the
    /// screen (`VerticalBarColumn`), for a screen whose frame spans the window: the camera, and the
    /// screens the expansion containers present. Nothing anywhere else, where the screen keeps them
    /// along its top edge itself.
    func verticalBarColumn<Controls: View>(
        _ bar: VerticalBar?, extraTop: CGFloat = 0, @ViewBuilder controls: () -> Controls
    ) -> some View {
        let built = controls()
        return overlay {
            if let bar {
                VerticalBarColumn(bar: bar, extraTop: extraTop) { built }
            }
        }
    }

    /// Hands a screen the Profile pushed's top controls to `slot` (`ProfileScreenShape.controls`),
    /// which `RootTabView` lays down iPhone Duo's vertical bar while there is one. Handed over in
    /// every shape, so the bar arriving while the screen is up finds them there. The controls are
    /// handed over as built, so `refreshingOn` is everything they show, and they are built from it:
    /// a change hands them over again, built from the new value. They're never built from the
    /// screen's own state, which an `onChange` action can see from an earlier render.
    func verticalBarSlotControls<Key: Equatable, Controls: View>(
        in slot: VerticalBarSlot, refreshingOn key: Key, @ViewBuilder _ controls: @escaping (Key) -> Controls
    ) -> some View {
        modifier(VerticalBarSlotControls(slot: slot, key: key, controls: controls))
    }

    /// `verticalBarSlotControls(in:refreshingOn:_:)` for controls that show nothing that changes.
    func verticalBarSlotControls<Controls: View>(
        in slot: VerticalBarSlot, @ViewBuilder _ controls: @escaping () -> Controls
    ) -> some View {
        verticalBarSlotControls(in: slot, refreshingOn: true) { _ in controls() }
    }
}

private struct VerticalBarSlotControls<Key: Equatable, Controls: View>: ViewModifier {
    /// Held, not observed: only the column draws what it holds.
    let slot: VerticalBarSlot
    let key: Key
    let controls: (Key) -> Controls
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { slot.show(AnyView(controls(key)), for: owner) }
            .onChange(of: key) { newKey in slot.update(AnyView(controls(newKey)), for: owner) }
            .onDisappear { slot.clear(for: owner) }
    }
}
