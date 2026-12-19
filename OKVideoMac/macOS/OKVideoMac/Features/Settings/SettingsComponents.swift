import AppKit
import AndroidRuntimeKit
import OKVideoCore
import OKVideoPersistence
import SwiftUI
import UniformTypeIdentifiers

/// Header, fixed controls and scrolling content must share the same leading
/// edge and width cap, even when the detail pane grows beyond the cards.
enum SettingsLayout {
    static let columnWidth: CGFloat = 820
    static let margin: CGFloat = 20
    static let textInset: CGFloat = 12
    static let disclosureDuration: TimeInterval = 0.16
}

extension View {
    func settingsRowInset() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsLayout.textInset)
    }

    func settingsColumn() -> some View {
        padding(.horizontal, SettingsLayout.margin)
            .frame(maxWidth: SettingsLayout.columnWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Delegate tracking, keyboard activation and accessibility to the native
/// borderless style. Pickers and switches retain their own rendering.
struct SettingsActionStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(.borderless)
            .foregroundStyle(isEnabled
                ? (configuration.role == .destructive ? Color.red : Color.accentColor)
                : Color(nsColor: .disabledControlTextColor))
    }
}

/// Read the native clip view rather than publishing geometry on every scroll tick.
/// Each page owns a separate marker, including the three data tabs.
private struct SettingsScrollMarker: NSViewRepresentable {
    let position: SettingsScrollPosition
    let restore: Bool

    func makeNSView(context: Context) -> Marker { Marker(position, restore: restore) }
    func updateNSView(_ view: Marker, context: Context) {}
    static func dismantleNSView(_ view: Marker, coordinator: ()) { view.stop() }

    final class Marker: NSView {
        let position: SettingsScrollPosition
        private var restore: Bool
        private weak var clip: NSClipView?
        private var pending = false

        init(_ position: SettingsScrollPosition, restore: Bool) {
            self.position = position
            self.restore = restore
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stop() } else { schedule() }
        }
        override func layout() { super.layout(); schedule() }

        private func schedule() {
            guard clip == nil, !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                guard self.window != nil, let scroll = self.enclosingScrollView,
                      let document = scroll.documentView, document.bounds.height > 0,
                      scroll.contentView.bounds.height > 0 else { return }
                let clip = scroll.contentView
                self.clip = clip
                if self.restore {
                    self.restore = false
                    let limit = document.bounds.height - clip.bounds.height
                    let offset = self.position.restored(limit: limit)
                    let y = document.isFlipped ? document.bounds.minY + offset : document.bounds.minY + limit - offset
                    if limit > 0 && abs(clip.bounds.minY - y) > 0.5 {
                        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
                        scroll.reflectScrolledClipView(clip)
                    }
                }
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(self.save),
                    name: NSView.boundsDidChangeNotification, object: clip)
                self.save()
            }
        }
        @objc private func save() {
            guard window != nil, let clip, let document = clip.documentView, clip.bounds.height > 0 else { return }
            let offset = document.isFlipped ? clip.bounds.minY - document.bounds.minY
                : document.bounds.maxY - clip.bounds.maxY
            position.record(offset, limit: document.bounds.height - clip.bounds.height)
        }
        func stop() {
            if let clip {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
            }
            clip = nil
        }
    }
}

struct SettingsPage<Content: View>: View {
    @EnvironmentObject private var navigation: SettingsNavigationState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let subtitle: String
    let remembersPosition: Bool
    let content: Content
    init(title: String, subtitle: String, remembersPosition: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.remembersPosition = remembersPosition
        self.content = content()
    }
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, SettingsLayout.textInset).padding(.bottom, 2)
                    content
                }
                .padding(.top, 4).padding(.bottom, 20)
                .settingsColumn()
                .background {
                    if remembersPosition {
                        let position = navigation.scrollPosition
                        SettingsScrollMarker(position: position, restore: navigation.focus == nil)
                            .id(ObjectIdentifier(position))
                            .accessibilityHidden(true)
                    }
                }
            }
            .task(id: navigation.focus?.id) {
                guard remembersPosition, let focus = navigation.focus else { return }
                // During the disclosure animation the native scroll range still
                // reflects the collapsed height. Target the final layout only.
                if focus.isExpansion && !reduceMotion {
                    do { try await Task.sleep(nanoseconds: UInt64(SettingsLayout.disclosureDuration * 1_000_000_000)) }
                    catch { return }
                }
                await Task.yield()
                guard !Task.isCancelled, navigation.focus == focus else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    // No anchor asks SwiftUI for just enough movement to reveal the card.
                    proxy.scrollTo(focus.sectionID, anchor: focus.isExpansion ? nil : .center)
                }
                if !focus.isExpansion {
                    do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                }
                navigation.finishFocus(focus.id)
            }
        }
        .font(.system(size: 13))
        .accessibilityLabel(title)
    }
}

private struct SettingsAnchor: ViewModifier {
    @EnvironmentObject private var navigation: SettingsNavigationState
    let id: String
    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(Color.accentColor.opacity(navigation.focus?.sectionID == id && navigation.focus?.isExpansion == false ? 0.8 : 0), lineWidth: 2)
                .allowsHitTesting(false))
            .id(id)
            .accessibilityIdentifier("settings.section.\(id)")
    }
}

extension View {
    func settingsAnchor(_ id: String) -> some View { modifier(SettingsAnchor(id: id)) }
}

struct SettingsDisclosure<Content: View>: View {
    @EnvironmentObject private var navigation: SettingsNavigationState
    let id: String
    let title: String
    let content: Content
    init(_ section: SettingsDisclosureID, title: String, @ViewBuilder content: () -> Content) {
        id = section.rawValue; self.title = title; self.content = content()
    }
    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                SettingsDisclosureHeader(id: id, title: title)
                if navigation.expandedSections.contains(id) {
                    SettingsDivider()
                    content
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .settingsAnchor(id)
    }
}

/// The complete row is a native button; the chevron only communicates state.
struct SettingsDisclosureHeader: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let id: String
    let title: String
    @EnvironmentObject private var navigation: SettingsNavigationState
    private var expanded: Bool { navigation.expandedSections.contains(id) }

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: SettingsLayout.disclosureDuration)) {
                navigation.toggleDisclosure(id)
            }
        } label: {
            HStack(spacing: 12) {
                Text(title).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, SettingsLayout.textInset).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(hovering ? 0.035 : 0))
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(expanded
            ? SettingsL10n.string("settings.organized.disclosure.expanded", "Expanded")
            : SettingsL10n.string("settings.organized.disclosure.collapsed", "Collapsed"))
        .accessibilityIdentifier("settings.disclosure.\(id)")
    }
}

struct SettingsSheetHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum SettingsL10n {
    static func string(
        _ key: String,
        _ fallback: String,
        _ arguments: CVarArg...
    ) -> String {
        AppLocalizer.shared.string(
            L10nKey(rawValue: key),
            fallback: fallback,
            arguments: arguments
        )
    }
}

enum HistoryRetentionPresets {
    static let standardDays = [30, 60, 90, 180, 365, 3_650]

    static func options(including currentDays: Int) -> [Int] {
        guard !standardDays.contains(currentDays) else { return standardDays }
        return (standardDays + [currentDays]).sorted()
    }

    static func title(for days: Int) -> String {
        switch days {
        case 365:
            return SettingsL10n.string("settings.history.retention.one-year", "1 year")
        case 3_650:
            return SettingsL10n.string("settings.history.retention.ten-years", "10 years")
        default:
            return SettingsL10n.string("settings.history.retention.days", "%d days", days)
        }
    }
}

struct SettingsSectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .padding(.leading, SettingsLayout.textInset).padding(.top, 8)
    }
}

struct SettingsCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        LazyVStack(spacing: 0) {
            content
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
        }
    }
}

struct SettingsMoreMenu<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        Menu(content: content) {
            Image(systemName: "ellipsis.circle").font(.system(size: 16))
                .foregroundStyle(.tint)
                .frame(width: 24, height: 26)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.string("providers.more", fallback: "More Actions"))
        .accessibilityLabel(L10n.string("providers.more", fallback: "More Actions"))
    }
}

struct SettingsControlRow<Control: View>: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String
    let control: Control

    init(
        icon: String,
        color: Color,
        title: String,
        subtitle: String,
        @ViewBuilder control: () -> Control
    ) {
        self.icon = icon
        self.color = color
        self.title = title
        self.subtitle = subtitle
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if !subtitle.isEmpty { Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            control.buttonStyle(SettingsActionStyle()).fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, SettingsLayout.textInset)
        .padding(.vertical, 10)
    }
}

struct SettingsInfoRow: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String
    let value: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if !subtitle.isEmpty { Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .lineLimit(2).multilineTextAlignment(.trailing)
                .frame(maxWidth: 250, alignment: .trailing)
                .help(value)
                .textSelection(.enabled)
        }
        .padding(.horizontal, SettingsLayout.textInset)
        .padding(.vertical, 10)
    }
}

struct SettingsRowIcon: View {
    let systemImage: String
    let color: Color

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(.white)
            .frame(width: 20, height: 20)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

struct SettingsDivider: View {
    var body: some View {
        Divider()
            .padding(.horizontal, SettingsLayout.textInset)
    }
}

/// Use AppKit's search field so focus, cancel, keyboard input and appearance
/// follow the host macOS version instead of a painted imitation.
struct SettingsAppearancePicker: View {
    @Binding var selection: AppTheme
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach([AppTheme.light, .dark, .system]) { theme in
                Button { selection = theme } label: {
                    VStack(spacing: 5) {
                        ZStack {
                            ThemeSample(dark: theme == .dark)
                            if theme == .system {
                                HStack(spacing: 0) {
                                    Color.clear
                                    ThemeSample(dark: true)
                                }
                            }
                        }
                        .frame(width: 66, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5)
                            .stroke(selection == theme ? Color.accentColor : Color(nsColor: .separatorColor),
                                    lineWidth: selection == theme ? 2 : 0.5))
                        Text(theme.title).font(.system(size: 11,
                            weight: selection == theme ? .semibold : .regular))
                            .foregroundStyle(selection == theme ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.title)
                .accessibilityAddTraits(selection == theme ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SettingsL10n.string("settings.appearance.theme.title", "Appearance"))
    }
    private struct ThemeSample: View {
        let dark: Bool
        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    ForEach(0..<3) { _ in Circle().fill(Color.gray.opacity(0.6)).frame(width: 3, height: 3) }
                    Spacer()
                }.padding(4).background(dark ? Color(white: 0.24) : Color(white: 0.9))
                HStack(spacing: 0) {
                    Rectangle().fill(dark ? Color(white: 0.2) : Color(white: 0.86)).frame(width: 17)
                    VStack(alignment: .leading, spacing: 4) {
                        RoundedRectangle(cornerRadius: 1).fill(Color.accentColor.opacity(0.8)).frame(height: 3)
                        RoundedRectangle(cornerRadius: 1).fill(Color.gray.opacity(0.35)).frame(height: 3)
                        RoundedRectangle(cornerRadius: 1).fill(Color.gray.opacity(0.25)).frame(width: 20, height: 3)
                    }.padding(6).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(dark ? Color(white: 0.13) : Color(white: 0.98))
                }
            }
            .accessibilityHidden(true)
        }
    }
}


