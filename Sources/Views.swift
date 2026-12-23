import SwiftUI

// MARK: - Theme

enum Theme {
    /// Neon chartreuse.
    static let accent = Color(red: 0.84, green: 1.0, blue: 0.0)
    static let deep = Color(red: 0.76, green: 0.97, blue: 0.0)
    static let brand = LinearGradient(colors: [Color(red: 0.92, green: 1.0, blue: 0.42), deep],
                                      startPoint: .top, endPoint: .bottom)
    /// Text and glyphs sitting on the accent; chartreuse is too bright for white.
    static let onAccent = Color(red: 0.08, green: 0.1, blue: 0.02)
    static let expandedRadius: CGFloat = 26

    static func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

// MARK: - Tooltips

/// Hover tooltips drawn in their own little window. AppKit's built-in tooltips are unreliable in a
/// panel that never activates its app, which is exactly what this widget is.
@MainActor
final class TooltipController {
    static let shared = TooltipController()
    private var panel: NSPanel?
    private var hosting: NSHostingView<TipBubble>?
    private var owner: UUID?
    private var clickMonitor: Any?

    func show(_ text: String, owner id: UUID) {
        let bubble = TipBubble(text: text)
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.level = .popUpMenu
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let h = NSHostingView(rootView: bubble)
            p.contentView = h
            panel = p
            hosting = h
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
                TooltipController.shared.hideAll()
                return event
            }
        }
        guard let panel, let hosting else { return }
        hosting.rootView = bubble
        let size = hosting.fittingSize
        let mouse = NSEvent.mouseLocation
        var origin = NSPoint(x: mouse.x + 12, y: mouse.y - size.height - 14)
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - size.width - 4)
            if origin.y < screen.minY + 4 { origin.y = mouse.y + 18 }
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        owner = id
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
    }

    func hide(owner id: UUID) {
        guard owner == id else { return }
        hideAll()
    }

    func hideAll() {
        owner = nil
        panel?.orderOut(nil)
    }
}

struct TipBubble: View {
    let text: String
    var body: some View {
        // Wrap at 240pt, but let short tips hug their text.
        let natural = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5)]).width
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.92))
            .multilineTextAlignment(.leading)
            .frame(width: min(240, ceil(natural) + 2), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(white: 0.11).opacity(0.96))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
            )
            .fixedSize()
            .environment(\.colorScheme, .dark)
    }
}

struct TipModifier: ViewModifier {
    let text: String
    @State private var id = UUID()
    @State private var pending: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                pending?.cancel()
                if inside {
                    let work = DispatchWorkItem { [id, text] in TooltipController.shared.show(text, owner: id) }
                    pending = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
                } else {
                    TooltipController.shared.hide(owner: id)
                }
            }
            .onDisappear {
                pending?.cancel()
                TooltipController.shared.hide(owner: id)
            }
    }
}

extension View {
    /// A hover tooltip that works in the widget's non-activating window.
    func tip(_ text: String) -> some View { modifier(TipModifier(text: text)) }
}

// MARK: - Root

struct WidgetView: View {
    @ObservedObject var store: DingStore
    var requestAudio: () -> Void

    var body: some View {
        Group {
            if store.collapsed {
                CollapsedBar(store: store)
            } else {
                ExpandedWidget(store: store, requestAudio: requestAudio)
            }
        }
        .environment(\.colorScheme, .dark)
        // Ding Detective has no Dock icon, so the widget itself offers a way out.
        .contextMenu {
            Button(store.collapsed ? "Expand" : "Collapse") { store.collapsed.toggle() }
            Toggle("Silent Mode", isOn: $store.silent)
            Button("Hide Widget") {
                NSApp.windows.first { $0 is WidgetPanel }?.orderOut(nil)
            }
            Divider()
            Button("Quit Ding Detective") { NSApp.terminate(nil) }
        }
    }
}

// MARK: - Glass

/// Smoked glass: a behind-window blur, darkened, with a soft top highlight and a hairline edge.
struct Glass<S: InsettableShape>: View {
    let shape: S
    var glow: Double = 0

    var body: some View {
        ZStack {
            BehindWindowBlur()
            Color.black.opacity(0.42)
            LinearGradient(colors: [.white.opacity(0.09), .clear], startPoint: .top, endPoint: .center)
            RadialGradient(colors: [Theme.accent.opacity(0.45 * glow), .clear],
                           center: .leading, startRadius: 0, endRadius: 220)
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom),
                lineWidth: 0.75)
        )
        .overlay(shape.strokeBorder(Theme.accent.opacity(0.85 * glow), lineWidth: 1.5))
    }
}

struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Fades a glow in when something dings, then lets it settle.
struct RingGlow: ViewModifier {
    let trigger: UUID?
    @Binding var glow: Double
    func body(content: Content) -> some View {
        content.onChange(of: trigger) { _, _ in
            withAnimation(.easeOut(duration: 0.18)) { glow = 1 }
            withAnimation(.easeInOut(duration: 1.8).delay(0.5)) { glow = 0 }
        }
    }
}

// MARK: - Collapsed capsule

struct CollapsedBar: View {
    @ObservedObject var store: DingStore
    @State private var glow = 0.0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 11) {
                if let ding = store.latestHeard {
                    Button { store.open(ding) } label: {
                        HStack(spacing: 11) {
                            BadgedIcon(ding: ding, size: 36, ringing: store.lastHeardID)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ding.isIdentified ? ding.appName : "System sound")
                                    .font(Theme.rounded(13.5, .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(ding.summary ?? ding.site ?? (ding.isIdentified ? "Made a sound" : "Played by macOS"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.white.opacity(0.58))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .tip(ding.isIdentified ? "Latest ding: \(ding.appName). Click to open \(ding.site ?? "it")."
                                           : "Latest ding: a sound macOS played for a notification. It gets matched to an app once the notification shows up.")

                    Text(shortRelative(ding.date, now: context.date))
                        .font(Theme.rounded(11, .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.45))
                        .fixedSize()
                    let urgent = store.needs.filter { $0.ding.triage == .now }.count
                    if urgent > 0 {
                        Button { store.tab = .needs; store.collapsed = false } label: { CountBadge(count: urgent) }
                            .buttonStyle(.plain)
                            .tip("\(urgent) \(urgent == 1 ? "thing needs" : "things need") you now. Click to see.")
                    }
                    if store.silent { SilentToggle(store: store) }
                } else {
                    BrandMark(size: 36, ringing: store.lastHeardID)
                        .tip("Ding Detective is listening. The next ding shows up here. Right-click for options.")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Ding Detective").font(Theme.rounded(13.5, .semibold)).foregroundStyle(.white)
                        LiveLabel(text: store.silent ? "Silent · still logging" : "Listening")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if store.silent { SilentToggle(store: store) }
                }
                CircleButton(symbol: "chevron.down", help: "Expand to the full widget: feed, per-app counts and ignored apps") { store.collapsed = false }
            }
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Glass(shape: Capsule(style: .continuous), glow: glow))
        }
        .modifier(RingGlow(trigger: store.lastHeardID, glow: $glow))
    }
}

// MARK: - Expanded card

struct ExpandedWidget: View {
    @ObservedObject var store: DingStore
    var requestAudio: () -> Void
    @State private var glow = 0.0
    @Namespace private var tabs

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 14) {
                header(now: context.date)
                // Needs you opens with its own summary instead.
                if store.tab != .needs { HeroCard(store: store, now: context.date) }
                tabBar
                Group {
                    switch store.tab {
                    case .needs: NeedsView(store: store, now: context.date)
                    case .feed: FeedView(store: store, now: context.date)
                    case .catalogue: CatalogueView(store: store, now: context.date) { store.tab = .feed }
                    case .ignored: IgnoredView(store: store)
                    }
                }
                .frame(maxHeight: .infinity)
                PermissionCallout(store: store, requestAudio: requestAudio)
            }
            .padding(16)
            .background(Glass(shape: RoundedRectangle(cornerRadius: Theme.expandedRadius, style: .continuous), glow: glow))
        }
        .modifier(RingGlow(trigger: store.lastHeardID, glow: $glow))
    }

    private func header(now: Date) -> some View {
        HStack(spacing: 10) {
            BrandMark(size: 30, ringing: store.lastHeardID)
                .tip("Ding Detective tells you which app or website made each notification sound. Right-click anywhere on the widget for more options.")
            VStack(alignment: .leading, spacing: 1) {
                Text("Ding Detective").font(Theme.rounded(14.5, .semibold)).foregroundStyle(.white)
                let today = store.dings.filter { $0.heard && Calendar.current.isDateInToday($0.date) }.count
                let state = store.silent ? "Silent" : "Listening"
                LiveLabel(text: today == 0 ? state : "\(state) · \(today) today")
                    .tip(store.silent
                         ? "Silent mode is on: dings are muted as they play, but still caught and logged here."
                         : "Listening for dings. The count is how many sounds were caught today.")
            }
            Spacer()
            SilentToggle(store: store)
            CircleButton(symbol: "chevron.up", help: "Collapse to a slim bar that shows just the latest ding") { store.collapsed = true }
        }
    }

    private var tabBar: some View {
        let needs = store.needs.count
        return HStack(spacing: 2) {
            ForEach(WidgetTab.allCases, id: \.self) { item in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { store.tab = item }
                } label: {
                    HStack(spacing: 5) {
                        Text(item.rawValue).fixedSize()
                        if item == .needs && needs > 0 { CountBadge(count: needs) }
                    }
                    .font(Theme.rounded(12, .semibold))
                    .foregroundStyle(.white.opacity(store.tab == item ? 1 : 0.5))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background {
                        if store.tab == item {
                            Capsule().fill(.white.opacity(0.14))
                                .matchedGeometryEffect(id: "tab", in: tabs)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .tip(item.explanation)
                if item != WidgetTab.allCases.last { Spacer(minLength: 0) }
            }
        }
        .padding(3)
        .background(Capsule().fill(.white.opacity(0.06)))
    }
}

enum WidgetTab: String, CaseIterable {
    case needs = "Needs you", feed = "Feed", catalogue = "By app", ignored = "Ignored"

    var explanation: String {
        switch self {
        case .needs: return "Notifications from the last 24 hours that look like they need you, sorted on this Mac. Nothing is sent anywhere."
        case .feed: return "Every ding, newest first. Click one to jump to where it came from."
        case .catalogue: return "How often each app dings, with a bar chart of the last 24 hours. Click an app to see only its dings."
        case .ignored: return "Apps Ding Detective skips completely. Add more, or start tracking one again."
        }
    }
}

struct CountBadge: View {
    let count: Int
    var body: some View {
        Text("\(count)")
            .font(Theme.rounded(10, .bold).monospacedDigit())
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Theme.brand))
            .fixedSize()
    }
}

// MARK: - Needs you

struct NeedsView: View {
    @ObservedObject var store: DingStore
    let now: Date

    var body: some View {
        let items = store.needs
        if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle").font(.system(size: 26)).foregroundStyle(Theme.accent)
                Text("Nothing needs you").font(Theme.rounded(14, .semibold)).foregroundStyle(.white)
                Text("Sounds without any text can't be sorted. They're in the Feed.")
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    if let summary = store.needsSummary {
                        Text(summary)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.accent.opacity(0.1)))
                            .tip("Written on this Mac from the items below. It can get details wrong, so check the item itself.")
                            .padding(.bottom, 8)
                    }
                    section("Now", items.filter { $0.ding.triage == .now })
                    section("Later", items.filter { $0.ding.triage != .now })
                    if !OnDeviceModel.isAvailable {
                        Text("Turn on Apple Intelligence in System Settings for better sorting.")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                            .padding(8)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [NeedsItem]) -> some View {
        if !items.isEmpty {
            Text(title.uppercased())
                .font(Theme.rounded(9.5, .bold)).tracking(0.8)
                .foregroundStyle(title == "Now" ? Theme.accent : .white.opacity(0.38))
                .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
            ForEach(items) { NeedsRow(store: store, item: $0, now: now) }
        }
    }
}

struct NeedsRow: View {
    @ObservedObject var store: DingStore
    let item: NeedsItem
    let now: Date
    @State private var hover = false

    private var ding: Ding { item.ding }
    private var isNow: Bool { ding.triage == .now }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            AppIcon(ding: ding, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ding.title ?? ding.appName)
                        .font(Theme.rounded(12.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                    if item.ids.count > 1 {
                        Text("\(item.ids.count)").font(Theme.rounded(10.5, .bold)).foregroundStyle(.white.opacity(0.45))
                            .tip("\(item.ids.count) notifications in this conversation")
                    }
                    Spacer(minLength: 4)
                    if !hover {
                        Text(shortRelative(ding.date, now: now))
                            .font(Theme.rounded(11, .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
                Text([ding.subtitle, ding.body].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.62)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 7).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(hover ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { store.open(ding) }
        .tip(openHint)
        .overlay(alignment: .topTrailing) {
            if hover {
                HStack(spacing: 4) {
                    CircleButton(symbol: "checkmark", help: "Done: take it off this list") { act { store.markDone(item.ids) } }
                    CircleButton(symbol: isNow ? "arrow.down" : "arrow.up",
                                 help: isNow ? "This can wait: move to Later, and sort similar ones that way"
                                             : "This is urgent: move to Now, and sort similar ones that way") {
                        act { store.correct(item.ids, to: isNow ? .later : .now) }
                    }
                    CircleButton(symbol: "xmark", help: "Doesn't need me: remove it, and sort similar ones that way") {
                        act { store.correct(item.ids, to: .ignore) }
                    }
                }
                .padding(4)
                .background(Capsule().fill(Color(white: 0.2)))
                .padding(4)
            }
        }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    private var openHint: String {
        let why = ding.triageReason.flatMap { $0.isEmpty ? nil : " Sorted here because: \($0.lowercased())." } ?? ""
        return openDescription(ding) + why
    }

    private func act(_ change: () -> Void) {
        withAnimation(.easeOut(duration: 0.2)) { change() }
    }
}

/// What clicking a ding will do, in a sentence.
func openDescription(_ ding: Ding) -> String {
    if ding.link != nil {
        if ding.site == "mail.superhuman.com" { return "Click to find this email in Superhuman." }
        return "Click to open this conversation in \(ding.appName)."
    }
    return ding.isIdentified ? "Click to open \(ding.site ?? ding.appName)." : "macOS played this sound for a notification."
}

// MARK: - Hero

struct HeroCard: View {
    @ObservedObject var store: DingStore
    let now: Date
    @State private var hover = false

    var body: some View {
        if let ding = store.latestHeard {
            let tint = AppResolver.shared.tint(for: ding.bundleID, path: ding.appPath)
            Button { store.open(ding) } label: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        AppIcon(ding: ding, size: 46)
                            .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("LATEST DING · \(relative(ding.date, now: now).uppercased())")
                                .font(Theme.rounded(9.5, .bold)).tracking(0.6)
                                .foregroundStyle(.white.opacity(0.55))
                            Text(ding.isIdentified ? ding.appName : "A system sound")
                                .font(Theme.rounded(19, .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    Text(ding.summary ?? (ding.isIdentified ? "Made a sound." : "Played by macOS. Waiting for the notification behind it…"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if ding.isIdentified {
                        HStack(spacing: 5) {
                            Text(store.canOpenSite(ding) ? "Open \(ding.site ?? "")" : "Open \(ding.appName)")
                                .lineLimit(1)
                            Image(systemName: "arrow.up.right")
                        }
                        .font(Theme.rounded(11.5, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(Capsule().fill(.white.opacity(hover ? 0.24 : 0.15)))
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    ZStack {
                        Color.white.opacity(0.06)
                        // A glow of the app's colour rising from behind its icon.
                        RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0.18), .clear],
                                       center: UnitPoint(x: 0.12, y: 0.2), startRadius: 0, endRadius: 260)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(.white.opacity(0.1), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .tip(ding.isIdentified
                 ? (store.canOpenSite(ding) ? "The most recent ding came from \(ding.site ?? "this site") in \(ding.appName). Click to open it."
                                            : "The most recent ding came from \(ding.appName). Click to open it.")
                 : "macOS played this sound for a notification; it gets matched to the app once the notification shows up.")
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.15), value: hover)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "ear.badge.waveform")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Theme.brand)
                Text("Waiting for the next ding")
                    .font(Theme.rounded(14, .semibold)).foregroundStyle(.white)
                Text("You'll see which app it was, what it said, and a link straight back to it.")
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
            }
            .padding(18)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.06)))
        }
    }
}

// MARK: - Feed

struct FeedView: View {
    @ObservedObject var store: DingStore
    let now: Date

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                if let filter = store.appFilter {
                    Chip(title: store.dings.first { $0.bundleID == filter }?.appName ?? filter,
                         symbol: "xmark", on: true) { store.appFilter = nil }
                        .tip("Showing only this app's dings. Click to show every app again.")
                }
                Spacer()
                Chip(title: "Sounds only", symbol: "waveform", on: store.soundsOnly) {
                    withAnimation(.easeInOut(duration: 0.2)) { store.soundsOnly.toggle() }
                }
                .tip(store.soundsOnly
                     ? "Showing only dings that made a sound. Click to also show silent notifications."
                     : "Hide notifications that arrived silently and show only the ones that made a sound.")
            }
            let dings = Array(store.visibleDings.prefix(300))
            if dings.isEmpty {
                EmptyState(symbol: "bell.slash", text: store.soundsOnly ? "No sounds yet" : "Nothing yet")
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: []) {
                        ForEach(sections(dings), id: \.title) { section in
                            Text(section.title.uppercased())
                                .font(Theme.rounded(9.5, .bold)).tracking(0.8)
                                .foregroundStyle(.white.opacity(0.38))
                                .padding(.horizontal, 8)
                                .padding(.top, section.title == sections(dings).first?.title ? 0 : 10)
                                .padding(.bottom, 2)
                            ForEach(section.dings) { ding in
                                DingRow(store: store, ding: ding, now: now)
                            }
                        }
                    }
                }
            }
        }
    }

    private struct Section { let title: String; let dings: [Ding] }

    private func sections(_ dings: [Ding]) -> [Section] {
        let calendar = Calendar.current
        var order: [String] = []
        var grouped: [String: [Ding]] = [:]
        for ding in dings {
            let title: String
            if now.timeIntervalSince(ding.date) < 3600 { title = "Last hour" }
            else if calendar.isDateInToday(ding.date) { title = "Earlier today" }
            else if calendar.isDateInYesterday(ding.date) { title = "Yesterday" }
            else { title = "Older" }
            if grouped[title] == nil { order.append(title) }
            grouped[title, default: []].append(ding)
        }
        return order.map { Section(title: $0, dings: grouped[$0]!) }
    }
}

struct DingRow: View {
    @ObservedObject var store: DingStore
    let ding: Ding
    let now: Date
    @State private var hover = false

    var body: some View {
        HStack(spacing: 11) {
            AppIcon(ding: ding, size: 30)
                .opacity(ding.heard ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ding.isIdentified ? ding.appName : "System sound")
                        .font(Theme.rounded(12.5, .semibold))
                        .foregroundStyle(.white.opacity(ding.heard ? 1 : 0.6))
                        .lineLimit(1)
                    if let site = ding.site {
                        Text(site).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
                    }
                }
                Text(ding.summary ?? (ding.heard ? "Made a sound" : "Silent notification"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hover {
                HStack(spacing: 4) {
                    if ding.summary != nil, ding.notificationRec != nil {
                        CircleButton(symbol: "flag", help: "This needs me: add it to Needs you, and sort similar ones that way") {
                            store.correct([ding.id], to: .now)
                        }
                    }
                    CircleButton(symbol: "arrow.up.right", help: openDescription(ding)) { store.open(ding) }
                    CircleButton(symbol: "bell.slash", help: "Open macOS notification settings for \(ding.appName), to turn its sounds or banners off at the source") {
                        Permissions.openNotificationSettings(for: ding.bundleID)
                    }
                    if ding.isIdentified {
                        CircleButton(symbol: "eye.slash", help: "Ignore \(ding.appName): stop logging its dings") {
                            store.ignore(ding.bundleID)
                        }
                    }
                }
                .transition(.opacity)
            } else {
                HStack(spacing: 6) {
                    if ding.silenced == true {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.accent.opacity(0.8))
                            .tip("Muted by silent mode")
                    } else if ding.heard {
                        Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            .shadow(color: Theme.accent.opacity(0.8), radius: 3)
                            .tip("Made a sound")
                    }
                    Text(shortRelative(ding.date, now: now))
                        .font(Theme.rounded(11, .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
        }
        .padding(.vertical, 7).padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.white.opacity(hover ? 0.07 : 0))
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .onTapGesture { store.open(ding) }
        .tip(tooltip)
    }

    private var tooltip: String {
        var lines = [ding.date.formatted(date: .abbreviated, time: .standard), openDescription(ding)]
        if let t = ding.title { lines.append(t) }
        if let s = ding.subtitle { lines.append(s) }
        if let b = ding.body { lines.append(b) }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Catalogue

struct CatalogueView: View {
    @ObservedObject var store: DingStore
    let now: Date
    var showFeed: () -> Void

    var body: some View {
        let stats = store.stats
        if stats.isEmpty {
            EmptyState(symbol: "square.stack", text: "No dings catalogued yet")
        } else {
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(stats) { stat in
                        CatalogueRow(store: store, stat: stat, now: now) {
                            store.appFilter = stat.bundleID
                            showFeed()
                        }
                    }
                }
            }
        }
    }
}

struct CatalogueRow: View {
    @ObservedObject var store: DingStore
    let stat: AppStat
    let now: Date
    var select: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: AppResolver.shared.icon(for: stat.bundleID, path: stat.path))
                .resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(stat.name).font(Theme.rounded(12.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                HStack(spacing: 4) {
                    Text("\(stat.today)").font(Theme.rounded(11, .bold)).foregroundStyle(Theme.accent)
                    Text("today · \(stat.total) total")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                }
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hover {
                HStack(spacing: 4) {
                    CircleButton(symbol: "arrow.up.right", help: "Open \(stat.name)") {
                        if let path = stat.path { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    }
                    CircleButton(symbol: "bell.slash", help: "Open macOS notification settings for \(stat.name), to turn its sounds or banners off at the source") {
                        Permissions.openNotificationSettings(for: stat.bundleID)
                    }
                    CircleButton(symbol: "eye.slash", help: "Ignore \(stat.name): stop logging its dings") { store.ignore(stat.bundleID) }
                }
                .transition(.opacity)
            } else {
                Sparkbars(values: stat.hourly)
            }
        }
        .padding(.vertical, 7).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(hover ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .onTapGesture(perform: select)
        .tip("Show only \(stat.name) · last dinged \(relative(stat.last, now: now))")
    }
}

/// Last 24 hours, one bar per hour.
struct Sparkbars: View {
    let values: [Int]
    var body: some View {
        let peak = max(1, values.max() ?? 1)
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(values.indices, id: \.self) { i in
                Capsule()
                    .fill(Theme.brand)
                    .frame(width: 2.5, height: max(4, 20 * CGFloat(values[i]) / CGFloat(peak)))
                    .opacity(values[i] > 0 ? 1 : 0)
            }
        }
        .frame(height: 20, alignment: .bottom)
        .background(alignment: .bottom) {
            Capsule().fill(.white.opacity(0.1)).frame(height: 1)
        }
        .tip("Last 24 hours")
    }
}

// MARK: - Ignored apps

/// Apps whose dings Ding Detective skips entirely: not logged, not listened to, not muted.
struct IgnoredView: View {
    @ObservedObject var store: DingStore

    private var ignoredApps: [AppInfo] {
        store.ignored
            .filter { $0 != "com.cheapassjimmy.dingdetective" }
            .map { AppResolver.shared.app(forBundleID: $0) }
            // Built-in defaults for apps that aren't installed are just noise here.
            .filter { $0.path != nil || !DingStore.defaultIgnored.contains($0.bundleID) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The noisiest apps still being tracked, as one-click candidates.
    private var suggestions: [AppStat] {
        Array(store.stats.filter { $0.total >= 3 }.prefix(3))
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                Button(action: pickApps) {
                    HStack(spacing: 10) {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Theme.brand))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Ignore an app…").font(Theme.rounded(12.5, .semibold)).foregroundStyle(.white)
                            Text("Pick any installed app, even one that hasn't dinged yet")
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 7).padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tip("Choose apps from your Applications folder. Their dings won't be logged, listened to, or muted.")

                if !suggestions.isEmpty {
                    sectionTitle("Noisiest right now")
                    ForEach(suggestions) { stat in
                        IgnoredRow(name: stat.name, detail: "\(stat.today) today · \(stat.total) total",
                                   bundleID: stat.bundleID, path: stat.path,
                                   symbol: "eye.slash", help: "Ignore \(stat.name): stop logging its dings") {
                            withAnimation(.easeOut(duration: 0.2)) { store.ignore(stat.bundleID) }
                        }
                    }
                }

                sectionTitle("Ignored")
                if ignoredApps.isEmpty {
                    Text("Nothing ignored. Every app's dings are tracked.")
                        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.45))
                        .padding(.horizontal, 8).padding(.vertical, 6)
                }
                ForEach(ignoredApps, id: \.bundleID) { app in
                    IgnoredRow(name: app.name,
                               detail: DingStore.defaultIgnored.contains(app.bundleID) ? "Ignored by default (media & calls)" : "Ignored",
                               bundleID: app.bundleID, path: app.path,
                               symbol: "eye", help: "Track \(app.name) again: its dings will be logged from now on") {
                        withAnimation(.easeOut(duration: 0.2)) { _ = store.ignored.remove(app.bundleID) }
                    }
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(Theme.rounded(9.5, .bold)).tracking(0.8)
            .foregroundStyle(.white.opacity(0.38))
            .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 2)
    }

    private func pickApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Ignore"
        panel.message = "Choose apps whose dings Ding Detective should ignore"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { store.ignore(id) }
        }
    }
}

struct IgnoredRow: View {
    let name: String
    let detail: String
    let bundleID: String
    let path: String?
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: AppResolver.shared.icon(for: bundleID, path: path))
                .resizable().frame(width: 30, height: 30)
                .opacity(symbol == "eye" ? 0.6 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(Theme.rounded(12.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
            }
            Spacer(minLength: 4)
            CircleButton(symbol: symbol, help: help, action: action)
        }
        .padding(.vertical, 7).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(hover ? 0.07 : 0)))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

// MARK: - Permissions

/// Only shows up when something is missing.
struct PermissionCallout: View {
    @ObservedObject var store: DingStore
    var requestAudio: () -> Void

    var body: some View {
        if !store.preciseAudio {
            callout(store.silent ? "Silent mode needs sound access to mute dings"
                                 : "Turn on sound access to hear notification banners",
                    action: "Enable", perform: requestAudio)
        } else if !store.notificationAccess {
            callout("Allow Full Disk Access to see what notifications said", action: "Allow",
                    perform: Permissions.openFullDiskAccessSettings)
        }
    }

    private func callout(_ text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
            Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
            Spacer(minLength: 4)
            Button(action: perform) {
                Text(action).font(Theme.rounded(11, .semibold)).foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Theme.brand))
            }
            .buttonStyle(.plain)
            .tip(action == "Enable"
                 ? "Asks macOS for System Audio Recording, so Ding Detective can hear (and in silent mode, mute) notification banner sounds. It never uses the microphone."
                 : "Opens Privacy & Security → Full Disk Access. Add Ding Detective there so it can read what each notification said.")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.accent.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.accent.opacity(0.25), lineWidth: 0.75))
    }
}

// MARK: - Bits

/// The app icon's chartreuse bell tile. Wiggles whenever `ringing` changes.
struct BrandMark: View {
    let size: CGFloat
    var ringing: UUID?
    @State private var angle: Double = 0

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(Theme.brand)
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .strokeBorder(.white.opacity(0.45), lineWidth: 0.5)
            )
            .overlay(
                Image(systemName: "bell.and.waves.left.and.right.fill")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Theme.onAccent)
                    .rotationEffect(.degrees(angle), anchor: .top)
            )
            .shadow(color: Theme.deep.opacity(0.45), radius: size * 0.15, y: size * 0.05)
            .modifier(Wiggle(trigger: ringing, angle: $angle))
    }
}

/// An app icon wearing a little chartreuse bell badge, so the capsule still reads as Ding Detective.
struct BadgedIcon: View {
    let ding: Ding
    let size: CGFloat
    var ringing: UUID?
    @State private var angle: Double = 0

    var body: some View {
        AppIcon(ding: ding, size: size)
            .overlay(alignment: .bottomTrailing) {
                Circle()
                    .fill(Theme.brand)
                    .frame(width: size * 0.42, height: size * 0.42)
                    .overlay(
                        Image(systemName: "bell.fill")
                            .font(.system(size: size * 0.21, weight: .bold))
                            .foregroundStyle(Theme.onAccent)
                            .rotationEffect(.degrees(angle), anchor: .top)
                    )
                    .overlay(Circle().strokeBorder(.black.opacity(0.55), lineWidth: 1.5))
                    .offset(x: size * 0.1, y: size * 0.08)
            }
            .modifier(Wiggle(trigger: ringing, angle: $angle))
    }
}

struct Wiggle: ViewModifier {
    let trigger: UUID?
    @Binding var angle: Double
    func body(content: Content) -> some View {
        content.onChange(of: trigger) { _, _ in
            Task { @MainActor in
                for target in [18.0, -14, 10, -6, 3, 0] {
                    withAnimation(.easeInOut(duration: 0.08)) { angle = target }
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
        }
    }
}

struct LiveLabel: View {
    let text: String
    @State private var pulse = false
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.accent).frame(width: 6, height: 6)
                .shadow(color: Theme.accent.opacity(pulse ? 0.9 : 0.2), radius: pulse ? 4 : 1)
                .animation(.easeInOut(duration: 1.4).repeatForever(), value: pulse)
            Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
        }
        .onAppear { pulse = true }
    }
}

/// Speaker button that turns silent mode on and off; lit up while dings are being muted.
struct SilentToggle: View {
    @ObservedObject var store: DingStore
    @State private var hover = false

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { store.silent.toggle() }
        } label: {
            Image(systemName: store.silent ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(store.silent ? AnyShapeStyle(Theme.onAccent) : AnyShapeStyle(.white.opacity(hover ? 1 : 0.7)))
                .frame(width: 24, height: 24)
                .background(Circle().fill(store.silent ? AnyShapeStyle(Theme.brand)
                                                       : AnyShapeStyle(.white.opacity(hover ? 0.2 : 0.1))))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .tip(store.silent ? "Silent mode is on: dings are muted but still logged. Click to turn it off."
                           : "Silent mode: mute dings but keep logging them")
    }
}

/// Small round button used for collapse / expand and row actions.
struct CircleButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(hover ? 1 : 0.7))
                .frame(width: 24, height: 24)
                .background(Circle().fill(.white.opacity(hover ? 0.2 : 0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .tip(help)
    }
}

struct Chip: View {
    let title: String
    let symbol: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .bold))
                Text(title).font(Theme.rounded(11, .semibold)).lineLimit(1)
            }
            .foregroundStyle(on ? AnyShapeStyle(Theme.onAccent) : AnyShapeStyle(.white.opacity(0.55)))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(on ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.white.opacity(0.06))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct EmptyState: View {
    let symbol: String
    let text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(.white.opacity(0.3))
            Text(text).font(Theme.rounded(12, .medium)).foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AppIcon: View {
    let ding: Ding
    let size: CGFloat
    var body: some View {
        if ding.isIdentified {
            Image(nsImage: AppResolver.shared.icon(for: ding.bundleID, path: ding.appPath))
                .resizable().frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(.white.opacity(0.12))
                .frame(width: size * 0.84, height: size * 0.84)
                .overlay(Image(systemName: "waveform").font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8)))
                .frame(width: size, height: size)
        }
    }
}

func relative(_ date: Date, now: Date) -> String {
    let s = Int(now.timeIntervalSince(date))
    if date == .distantPast { return "—" }
    if s < 5 { return "now" }
    if s < 60 { return "\(s)s ago" }
    if s < 3600 { return "\(s / 60)m ago" }
    if s < 86_400 { return "\(s / 3600)h ago" }
    return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
}

/// Compact form for tight spots: "now", "12s", "4m", "3h", "Mon".
func shortRelative(_ date: Date, now: Date) -> String {
    let s = Int(now.timeIntervalSince(date))
    if s < 5 { return "now" }
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86_400 { return "\(s / 3600)h" }
    return date.formatted(.dateTime.weekday(.abbreviated))
}
