import AppKit
import AVFoundation
import SwiftUI

// Resolve the property wrapper explicitly; the macOS 27 CLT SDK also declares a
// State macro whose compiler plugin is not shipped with the standalone tools.
typealias StudioState<Value> = SwiftUI.State<Value>

// Radix Colors 3.0.0 (MIT, see Resources/Radix-LICENSE.txt). The preview uses the same sRGB steps.
struct StudioColors {
    let dark: Bool
    private func color(_ light: UInt32, _ darkValue: UInt32) -> Color { Self.rgb(dark ? darkValue : light) }
    private static func rgb(_ value: UInt32, alpha: Double = 1) -> Color {
        Color(.sRGB, red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255, opacity: alpha)
    }

    var canvas: Color { color(0xFDFCFD, 0x121113) } // Mauve 1
    var panel: Color { color(0xFAF9FB, 0x1A191B) } // Mauve 2
    var control: Color { color(0xF2EFF3, 0x232225) } // Mauve 3
    var hover: Color { color(0xEAE7EC, 0x2B292D) } // Mauve 4
    var pressed: Color { color(0xE3DFE6, 0x323035) } // Mauve 5
    var divider: Color { color(0xDBD8E0, 0x3C393F) } // Mauve 6
    var border: Color { color(0xD0CDD7, 0x49474E) } // Mauve 7
    var borderHover: Color { color(0xBCBAC7, 0x625F69) } // Mauve 8
    var muted: Color { color(0x65636D, 0xB5B2BC) } // Mauve 11
    var text: Color { color(0x211F26, 0xEEEEF0) } // Mauve 12
    var selected: Color { color(0xFBEBFB, 0x351A35) } // Plum 3
    var selectedHover: Color { color(0xF7DEF8, 0x451D47) } // Plum 4
    var selectedPress: Color { color(0xF2D1F3, 0x512454) } // Plum 5
    var selectedBorder: Color { color(0xCF91D8, 0x92549C) } // Plum 8
    var accent: Color { Self.rgb(0xAB4ABA) } // Plum 9
    var accentHover: Color { Self.rgb(0xA144AF) } // Light Plum 10, keeps contrast with Plum 1 in both appearances
    var accentText: Color { color(0x953EA3, 0xE796F3) } // Plum 11
    var accentInk: Color { Self.rgb(0xFEFCFF) } // Light Plum 1
    var live: Color { color(0x218358, 0x3DD68C) } // Green 11
    static let photoBase = rgb(0x121113)
    static let photoInk = rgb(0xEEEEF0)
    static let photoOverlay = rgb(0x000000, alpha: 0.7) // Black A9
    static let photoOverlayHover = rgb(0x000000, alpha: 0.8) // Black A10
    static let photoBorder = rgb(0xFFFFFF, alpha: 0.3) // White A5
}

enum StudioLayout {
    static let caption: CGFloat = 12
    static let body: CGFloat = 14
    static let title: CGFloat = 24
    static let hairline: CGFloat = 0.5
    static let controlRadius: CGFloat = 6
    static let stageRadius: CGFloat = 10
    static let thumbRadius: CGFloat = 8
    static let thumbInset: CGFloat = 2
}

/// Routes vertical mouse-wheel scrolling over a horizontal list to the horizontal axis,
/// while keeping the SwiftUI scroll view free of visible scrollers.
private struct HorizontalWheelScrollHelper: NSViewRepresentable {
    final class Coordinator {
        weak var scrollView: NSScrollView?
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        observe(view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        observe(nsView, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        coordinator.monitor = nil
        coordinator.scrollView = nil
    }

    private func observe(_ view: NSView, coordinator: Coordinator) {
        DispatchQueue.main.async { [weak view, weak coordinator] in
            guard let view, let coordinator, let scrollView = Self.enclosingScrollView(from: view) else { return }
            Self.attach(scrollView, coordinator: coordinator)
        }
    }

    private static func enclosingScrollView(from view: NSView) -> NSScrollView? {
        var current = view.superview
        while let view = current {
            if let scrollView = view as? NSScrollView { return scrollView }
            current = view.superview
        }
        return nil
    }

    private static func attach(_ scrollView: NSScrollView, coordinator: Coordinator) {
        if coordinator.scrollView === scrollView, coordinator.monitor != nil { return }
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        coordinator.scrollView = scrollView
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak scrollView] event in
            guard let scrollView, let window = scrollView.window, event.window === window else { return event }
            let point = scrollView.convert(event.locationInWindow, from: nil)
            guard scrollView.bounds.contains(point) else { return event }
            let deltaX = event.scrollingDeltaX
            let deltaY = event.scrollingDeltaY
            // Horizontal swipes continue through the native scroll view.
            guard abs(deltaY) > abs(deltaX) else { return event }
            let clipView = scrollView.contentView
            let maxX = max(0, (scrollView.documentView?.frame.width ?? 0) - clipView.bounds.width)
            let step = event.hasPreciseScrollingDeltas ? deltaY : deltaY * 32
            let x = min(max(0, clipView.bounds.origin.x - step), maxX)
            clipView.scroll(to: NSPoint(x: x, y: clipView.bounds.origin.y))
            scrollView.reflectScrolledClipView(clipView)
            return nil
        }
    }
}

struct WallpaperStudioView: View {
    @ObservedObject var model: WallpaperStudioModel
    @ObservedObject private var updateChecker = UpdateChecker.shared
    @Environment(\.colorScheme) private var colorScheme
    @StudioState private var showRotation = false
    @StudioState private var showFit = false
    @StudioState private var showLargePreview = false
    @StudioState private var dropTargeted = false

    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }
    private var state: WallpaperStudioModel.Snapshot { model.state }

    var body: some View {
        GeometryReader { geometry in
            let sidebarWidth: CGFloat = geometry.size.width < 790 ? 168 : 200
            let stageWidth = max(1, geometry.size.width - sidebarWidth - 40 - StudioLayout.hairline)
            HStack(spacing: 0) {
                sidebar.frame(width: sidebarWidth)
                Rectangle().fill(colors.divider).frame(width: StudioLayout.hairline)
                switch model.workspace {
                case .featured:
                    FeaturedWallpaperPane(browser: model.featuredBrowser(), language: model.preferences.language)
                case .uploader:
                    WallpaperUploaderView(model: model, uploader: model.uploaderModel())
                case .preferences:
                    preferencesPage
                case .about:
                    aboutPage
                case .display:
                    ScrollView {
                        workspace(width: stageWidth)
                            .padding(.horizontal, 20)
                            .padding(.top, 16)
                            .padding(.bottom, 18)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .font(.system(size: StudioLayout.body))
        .foregroundColor(colors.text)
        .tint(colors.accentText)
        .background(colors.canvas)
        .sheet(isPresented: $showLargePreview) { largePreview }
        .onChange(of: state.selectedID) { _ in
            showRotation = false
            showFit = false
            showLargePreview = false
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("studio.displays".localized)
                .font(.system(size: StudioLayout.caption, weight: .semibold))
                .foregroundColor(colors.muted)
                .padding(.horizontal, 10)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(state.displays) { display in displayRow(display) }
                }
            }
            sidebarDestination(.featured, icon: .image, title: "featured.title")
            sidebarDestination(.uploader, icon: .folder, title: "upload.title")
            sidebarDestination(.preferences, icon: .sliders, title: "studio.preferences",
                               badge: updateChecker.availableUpdate != nil)
                .keyboardShortcut(",", modifiers: .command)
            sidebarDestination(.about, icon: .heart, title: "menu.about",
                               badge: updateChecker.availableUpdate != nil)
        }
        .padding(.horizontal, 12)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .background(colors.panel)
    }

    private func sidebarDestination(_ destination: WallpaperStudioModel.Workspace, icon: LucideIcon, title: String,
                                   badge: Bool = false) -> some View {
        let selected = model.workspace == destination
        return Button { model.workspace = destination } label: {
            HStack(spacing: 8) {
                StudioIcon(icon)
                Text(title.localized)
                Spacer(minLength: 0)
                if badge {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                        .accessibilityLabel("update.available".localized)
                }
            }
        }
        .buttonStyle(StudioButtonStyle(colors: colors, role: selected ? .selected : .normal))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func displayRow(_ display: WallpaperStudioModel.Display) -> some View {
        let selected = model.workspace == .display && display.id == state.selectedID
        return HStack(spacing: 2) {
            Button { model.selectDisplay(display.id) } label: {
                HStack(alignment: .top, spacing: 8) {
                    StudioIcon(display.builtIn ? .laptop : .monitor).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(display.builtIn ? "studio.builtInDisplay".localized : display.name)
                            .fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Text(display.resolution)
                            .font(.system(size: StudioLayout.caption, design: .monospaced))
                            .foregroundColor(colors.muted).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(StudioButtonStyle(colors: colors, role: selected ? .selected : .normal))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel(display.name)
            .accessibilityValue(display.linked && state.displays.count > 1 ? "studio.linked".localized : "")
            .help(display.name)

            if state.displays.count > 1 {
                let linkLabel = (display.linked ? "studio.unlinkDisplay" : "studio.linkDisplay").localized
                Button { model.setLinked(!display.linked, id: display.id) } label: {
                    StudioIcon(.link, size: 14)
                }
                .buttonStyle(StudioButtonStyle(colors: colors, role: display.linked ? .selected : .normal, iconOnly: true))
                .accessibilityLabel(linkLabel)
                .help(linkLabel)
            }
        }
        .contextMenu {
            if state.displays.count > 1 {
                Button((display.linked ? "studio.unlinkDisplay" : "studio.linkDisplay").localized) {
                    model.setLinked(!display.linked, id: display.id)
                }
            }
        }
    }

    private func workspace(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("studio.wallpaper".localized)
                    .font(.system(size: StudioLayout.title, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if state.file != nil {
                    Menu {
                        Button("studio.removeFromList".localized, role: .destructive) {
                            if let file = state.file { model.removeWallpaper(file) }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: StudioLayout.body, weight: .semibold))
                            .frame(width: 32, height: 32)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help("studio.wallpaperOptions".localized)
                    .accessibilityLabel("studio.wallpaperOptions".localized)
                    .fixedSize()
                }
            }
            .frame(minHeight: 36)
            stage.frame(height: max(164, width / 2.48))
            if let file = state.file { player(for: file) }
            wallpaperList(width: width)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var addButton: some View {
        Button(action: model.chooseWallpaper) {
            HStack(spacing: 6) {
                StudioIcon(.plus)
                Text("studio.addWallpapers".localized).fontWeight(.semibold)
            }
            .font(.system(size: StudioLayout.caption))
        }
        .buttonStyle(StudioButtonStyle(colors: colors, role: .primary))
        .keyboardShortcut("o", modifiers: .command)
        .disabled(state.selectedID == nil)
    }

    private var stage: some View {
        ZStack(alignment: .topTrailing) {
            StudioPreviewSurface(media: showLargePreview ? .none : model.media, fit: state.config.wallpaperFit,
                                 playsGIF: !state.manuallyPaused && !state.automaticallyPaused,
                                 acceptsDrop: model.acceptsDrop, performDrop: model.drop) { dropTargeted = $0 }
                .accessibilityHidden(true)
            if state.file == nil {
                VStack(spacing: 10) {
                    StudioIcon(.image, size: 26).foregroundColor(colors.muted)
                    Text("studio.empty".localized).fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                previewFeedback
                iconButton(.expand, label: "studio.expand", role: .photo) { showLargePreview = true }
                    .padding(8)
            }
        }
        .background(state.file == nil ? colors.panel : StudioColors.photoBase)
        .clipShape(RoundedRectangle(cornerRadius: StudioLayout.stageRadius))
        .overlay {
            if dropTargeted || state.file == nil {
                RoundedRectangle(cornerRadius: StudioLayout.stageRadius)
                    .strokeBorder(dropTargeted ? colors.accentText : colors.borderHover,
                                  style: StrokeStyle(lineWidth: StudioLayout.hairline, dash: dropTargeted ? [] : [4, 4]))
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var previewFeedback: some View {
        switch model.media {
        case .loading:
            ProgressView().controlSize(.small).colorScheme(.dark)
                .accessibilityLabel("ui.loadingPreview".localized)
                .frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
        case .unavailable:
            Text("studio.previewUnavailable".localized).foregroundColor(StudioColors.photoInk)
                .frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
        default: EmptyView()
        }
    }

    private func player(for file: URL) -> some View {
        let rotates = state.playlist.count > 1
        let type = MediaType.detect(file)
        let status = playbackStatus(for: type)
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.deletingPathExtension().lastPathComponent).fontWeight(.semibold)
                        .lineLimit(1).truncationMode(.middle).help(file.lastPathComponent)
                    HStack(spacing: 10) {
                        Text(file.pathExtension.uppercased()).font(.system(size: StudioLayout.caption, design: .monospaced))
                            .foregroundColor(colors.muted)
                        if let status {
                            HStack(spacing: 5) {
                                Circle().fill(status.active ? colors.live : colors.muted).frame(width: 5, height: 5)
                                    .accessibilityHidden(true)
                                Text(status.label.localized).lineLimit(1)
                            }.foregroundColor(status.active ? colors.live : colors.muted)
                        }
                    }.font(.system(size: StudioLayout.caption))
                }
                Spacer(minLength: 0)
                if rotates || type == .video {
                    let paused = rotates ? !state.config.isRotationEnabled : state.manuallyPaused
                    HStack(spacing: 0) {
                        if rotates {
                            iconButton(.previous, label: "studio.previous") { model.step(by: -1) }.disabled(state.playlist.count < 2)
                        }
                        iconButton(paused ? .play : .pause,
                                   label: rotates ? (paused ? "studio.resumeRotation" : "studio.pauseRotation") : (paused ? "menu.resume" : "menu.pause"),
                                   action: model.togglePlayback)
                        if rotates {
                            iconButton(.next, label: "menu.nextWallpaper") { model.step(by: 1) }.disabled(state.playlist.count < 2)
                        }
                    }
                }
                fitMenu
            }
            Rectangle().fill(colors.divider).frame(height: StudioLayout.hairline)
        }
    }

    private func playbackStatus(for type: MediaType) -> (label: String, active: Bool)? {
        if state.playlist.count > 1 {
            if !state.config.isRotationEnabled { return ("studio.rotationPaused", false) }
            return (state.config.isShuffleMode ? "studio.shuffling" : "studio.rotating", true)
        }
        guard type == .video || type == .gif else { return nil }
        if state.manuallyPaused { return ("ui.paused", false) }
        if state.automaticallyPaused { return ("ui.pausedAuto", false) }
        return ("studio.playing", true)
    }

    private var fitMenu: some View {
        Button { showFit.toggle() } label: {
            HStack(spacing: 5) {
                Text(state.config.wallpaperFit.studioTitle).lineLimit(1)
                StudioIcon(.chevronDown, size: 12)
            }
            .font(.system(size: StudioLayout.caption))
        }
        .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
        .accessibilityLabel("studio.fit".localized)
        .accessibilityValue(state.config.wallpaperFit.studioTitle)
        .fixedSize()
        .popover(isPresented: $showFit, arrowEdge: .bottom) {
            VStack(spacing: 2) {
                ForEach(WallpaperFitMode.allCases, id: \.self) { mode in
                    let selected = state.config.wallpaperFit == mode
                    Button {
                        model.setFit(mode)
                        showFit = false
                    } label: {
                        HStack(spacing: 6) {
                            Text(mode.studioTitle)
                            Spacer(minLength: 10)
                            Image(systemName: "checkmark").opacity(selected ? 1 : 0).accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: selected ? .selected : .normal))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(6)
            .frame(width: 156)
            .background(colors.panel)
        }
    }

    private func wallpaperList(width: CGFloat) -> some View {
        let interval = state.config.rotationIntervalMinutes
        let label = state.config.isRotationEnabled ? "studio.everyMinutes".localized(interval) : "studio.rotationSettings".localized
        let files = state.config.wallpaperList?.map { URL(fileURLWithPath: $0.path) } ?? state.playlist
        let availableFiles = Set(state.playlist)
        let columns = width < 450 ? 3 : width < 830 ? 4 : 5
        let itemWidth = (width - CGFloat(columns - 1) * 10) / CGFloat(columns)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                StudioIcon(.list).foregroundColor(colors.muted)
                Text("studio.wallpaperList".localized).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                if !files.isEmpty {
                    Text(files.count == 1 ? "studio.oneFile".localized : "studio.fileCount".localized(files.count))
                        .font(.system(size: StudioLayout.caption)).monospacedDigit().foregroundColor(colors.muted)
                }
                Spacer(minLength: 0)
                if state.playlist.count > 1 {
                    Button { showRotation.toggle() } label: {
                        HStack(spacing: 6) { StudioIcon(.repeatIcon); Text(label) }
                            .font(.system(size: StudioLayout.caption, weight: .medium))
                    }
                    .buttonStyle(StudioButtonStyle(colors: colors))
                    .accessibilityLabel("studio.rotationSettings".localized)
                    .accessibilityValue(label)
                    .help("studio.rotationSettings".localized)
                    .popover(isPresented: $showRotation, arrowEdge: .bottom) { rotationSettings }
                }
                addButton
            }
            if !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(files, id: \.self) { url in
                            thumbnail(for: url, width: itemWidth, isAvailable: availableFiles.contains(url))
                        }
                    }
                    .padding(.vertical, 2)
                    .background(HorizontalWheelScrollHelper())
                }
            }
        }
    }

    private func thumbnail(for url: URL, width: CGFloat, isAvailable: Bool) -> some View {
        let selected = url == state.file
        let imageRadius = StudioLayout.thumbRadius - StudioLayout.thumbInset - StudioLayout.hairline
        return Button {
            if isAvailable { model.selectItem(url) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Group {
                    if isAvailable {
                        StudioThumbnail(url: url, placeholder: colors.control, iconColor: colors.muted)
                    } else {
                        StudioIcon(.image).foregroundColor(colors.muted)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(colors.control)
                    }
                }
                    .frame(width: width - 2 * StudioLayout.thumbInset - 2 * StudioLayout.hairline,
                           height: width / 1.78)
                    .clipShape(RoundedRectangle(cornerRadius: imageRadius))
                    .padding(StudioLayout.thumbInset + StudioLayout.hairline)
                    .background(selected ? colors.selected : .clear, in: RoundedRectangle(cornerRadius: StudioLayout.thumbRadius))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: StudioLayout.thumbRadius).strokeBorder(colors.selectedBorder, lineWidth: StudioLayout.hairline)
                        }
                    }
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.system(size: StudioLayout.caption, weight: selected ? .semibold : .regular))
                    .foregroundColor(selected ? colors.accentText : isAvailable ? colors.text : colors.muted)
                    .lineLimit(1).truncationMode(.middle).padding(.horizontal, 4)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(isAvailable ? "" : "studio.fileUnavailable".localized)
        .help(isAvailable ? url.lastPathComponent : "studio.fileUnavailable".localized)
        .contextMenu {
            Button("studio.removeFromList".localized, role: .destructive) { model.removeWallpaper(url) }
        }
    }

    private var rotationSettings: some View {
        VStack(spacing: 0) {
            panelHeader("studio.rotationSettings", close: { showRotation = false })
            preferenceRow {
                Toggle("ui.enableRotation".localized, isOn: Binding(get: { state.config.isRotationEnabled }, set: model.setRotation))
            }
            preferenceRow {
                HStack(spacing: 5) {
                    Text("ui.rotationInterval".localized)
                    Spacer()
                    StudioIntervalField(minutes: state.config.rotationIntervalMinutes, setInterval: model.setInterval)
                }.disabled(!state.config.isRotationEnabled)
            }
            preferenceRow {
                Toggle("ui.shuffleMode".localized, isOn: Binding(get: { state.config.isShuffleMode }, set: model.setShuffle))
                    .disabled(!state.config.isRotationEnabled)
            }
        }
        .padding(16).frame(width: 330)
        .background(colors.panel)
    }

    private var preferencesPage: some View {
        let prefs = model.preferences
        let columns = [GridItem(.adaptive(minimum: 330), spacing: 16, alignment: .top)]
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("studio.preferences".localized)
                    .font(.system(size: StudioLayout.title, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    preferencesCard("prefs.general") {
                        cardRow {
                            Picker("ui.appearance".localized, selection: Binding(get: { prefs.appearance }, set: model.setAppearance)) {
                                Text("ui.appearance.system".localized).tag(AppearanceMode.system)
                                Text("ui.appearance.light".localized).tag(AppearanceMode.light)
                                Text("ui.appearance.dark".localized).tag(AppearanceMode.dark)
                            }
                        }
                        cardRow {
                            Picker("menu.language".localized, selection: Binding(get: { prefs.language }, set: model.setLanguage)) {
                                Text("language.system".localized).tag("system")
                                Text("language.en".localized).tag("en")
                                Text("language.zh-Hans".localized).tag("zh-Hans")
                            }
                        }
                    }
                    preferencesCard("update.title") {
                        cardRow {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("update.detail".localized)
                                            .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                                            .fixedSize(horizontal: false, vertical: true)
                                        if let update = updateChecker.availableUpdate {
                                            HStack(spacing: 6) {
                                                Circle().fill(Color.red).frame(width: 7, height: 7)
                                                Text("update.availableBadge".localized(update.version))
                                                    .font(.system(size: StudioLayout.caption, weight: .medium))
                                                    .foregroundColor(colors.accentText)
                                            }
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    if updateChecker.isChecking { ProgressView().controlSize(.small) }
                                    Button("update.check".localized, action: model.checkForUpdates)
                                        .buttonStyle(StudioButtonStyle(colors: colors, role: .field)).fixedSize()
                                        .disabled(updateChecker.isChecking)
                                }
                                if let update = updateChecker.availableUpdate {
                                    if !update.notes.isEmpty {
                                        ScrollView {
                                            Text(update.notes)
                                                .font(.system(size: StudioLayout.caption))
                                                .foregroundColor(colors.text)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .textSelection(.enabled)
                                        }
                                        .frame(maxHeight: 90)
                                        .padding(8)
                                        .background(colors.control, in: RoundedRectangle(cornerRadius: StudioLayout.thumbRadius))
                                    }
                                    HStack(spacing: 8) {
                                        Button(updateChecker.isDownloading ? "update.downloading".localized : "update.download".localized) {
                                            UpdateChecker.shared.downloadAndOpen(update, from: model.window)
                                        }
                                        .buttonStyle(StudioButtonStyle(colors: colors, role: .primary))
                                        .disabled(updateChecker.isDownloading)
                                        Button("update.openRelease".localized) {
                                            NSWorkspace.shared.open(update.htmlURL)
                                        }
                                        .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                                        Spacer(minLength: 0)
                                        if updateChecker.isDownloading {
                                            Text("\(Int((updateChecker.downloadProgress * 100).rounded()))%")
                                                .font(.system(size: StudioLayout.caption, design: .monospaced))
                                                .foregroundColor(colors.muted)
                                        }
                                    }
                                    if updateChecker.isDownloading {
                                        ProgressView(value: updateChecker.downloadProgress)
                                            .progressViewStyle(.linear)
                                    }
                                }
                            }
                        }
                    }
                    preferencesCard("prefs.behavior") {
                        cardRow { Toggle("studio.launchAtLogin".localized, isOn: Binding(get: { prefs.launchAtLogin }, set: model.setLaunchAtLogin)) }
                        cardRow { Toggle("studio.pauseWhenInvisible".localized, isOn: Binding(get: { prefs.pauseWhenInvisible }, set: model.setPauseWhenInvisible)) }
                        cardRow { Toggle("studio.syncDesktop".localized, isOn: Binding(get: { prefs.syncDesktop }, set: model.setDesktopSync)) }
                        cardRow {
                            Picker("studio.newDisplay".localized, selection: Binding(get: { prefs.newScreenPolicy }, set: model.setNewScreenPolicy)) {
                                Text("ui.newScreenPolicy.inheritSyncGroup".localized).tag(New_Screen_Policy.inheritSyncGroup)
                                Text("ui.newScreenPolicy.blank".localized).tag(New_Screen_Policy.blank)
                            }
                        }
                    }
                    preferencesCard("featured.title") {
                        cardRow {
                            let path = (prefs.featuredWallpaperDirectory.path as NSString).abbreviatingWithTildeInPath
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("featured.downloadLocation".localized)
                                    Text(path)
                                        .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                                        .lineLimit(1).truncationMode(.middle).help(prefs.featuredWallpaperDirectory.path)
                                }
                                Spacer(minLength: 0)
                                Button("featured.openFolder".localized, action: model.openFeaturedWallpaperDirectory)
                                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field)).fixedSize()
                                Button("featured.chooseFolder".localized, action: model.chooseFeaturedWallpaperDirectory)
                                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field)).fixedSize()
                            }
                        }
                        cardRow {
                            FeaturedCacheControls(browser: model.featuredBrowser(), colors: colors,
                                                  limitMB: prefs.featuredCacheLimitMB, setLimit: model.setFeaturedCacheLimit)
                        }
                    }
                    preferencesCard("prefs.github") {
                        GitHubConfigSection(colors: colors, initialOwner: prefs.githubOwner, initialRepo: prefs.githubRepo,
                                            initialBranch: prefs.githubBranch, save: { owner, repo, branch, token in
                            model.setGitHubConfig(owner: owner, repo: repo, branch: branch, token: token)
                        })
                    }
                    if state.displays.count > 1, let id = state.selectedID,
                       let display = state.displays.first(where: { $0.id == id }) {
                        preferencesCard("prefs.linkedDisplay") {
                            cardRow {
                                Toggle(display.name, isOn: Binding(get: { display.linked }, set: { model.setLinked($0, id: id) }))
                            }
                        }
                    }
                }
                .frame(maxWidth: 1040, alignment: .leading)
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: 1060, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func preferencesCard<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title.localized)
                .font(.system(size: StudioLayout.body, weight: .semibold))
                .foregroundColor(colors.text)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 4)
            VStack(spacing: 0) { content() }
                .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.panel, in: RoundedRectangle(cornerRadius: StudioLayout.stageRadius))
        .overlay(RoundedRectangle(cornerRadius: StudioLayout.stageRadius).strokeBorder(colors.divider, lineWidth: StudioLayout.hairline))
    }

    private func cardRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        preferenceRow { content() }
            .padding(.horizontal, 14)
    }

    private var aboutPage: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? version
        let repository = URL(string: "https://github.com/yueseqaz/SakuraWallpaper")!
        return ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 96, height: 96)
                    Text("app.name".localized)
                        .font(.system(size: 26, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("about.slogan".localized)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(colors.accentText)
                    Text("about.description".localized)
                        .font(.system(size: StudioLayout.body))
                        .foregroundColor(colors.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 28)

                preferencesCard("about.info") {
                    cardRow {
                        HStack(spacing: 12) {
                            Text("about.versionLabel".localized)
                            if updateChecker.availableUpdate != nil {
                                Circle().fill(Color.red).frame(width: 7, height: 7)
                            }
                            Spacer(minLength: 0)
                            Text("about.versionAndBuild".localized(version, build))
                                .font(.system(size: StudioLayout.body, design: .monospaced))
                                .foregroundColor(colors.muted)
                        }
                    }
                    if let update = updateChecker.availableUpdate {
                        cardRow {
                            HStack(spacing: 8) {
                                Circle().fill(Color.red).frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("update.availableBadge".localized(update.version))
                                        .fontWeight(.semibold)
                                    if !update.notes.isEmpty {
                                        Text(update.notes)
                                            .font(.system(size: StudioLayout.caption))
                                            .foregroundColor(colors.muted)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                                Button("update.viewUpdate".localized) { model.checkForUpdates() }
                                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field)).fixedSize()
                            }
                        }
                    }
                    cardRow {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("about.repository".localized)
                            Text(repository.absoluteString)
                                .font(.system(size: StudioLayout.caption, design: .monospaced))
                                .foregroundColor(colors.muted)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(repository.absoluteString)
                            HStack {
                                Spacer(minLength: 0)
                                Button("about.openGitHub".localized) { NSWorkspace.shared.open(repository) }
                                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                            }
                        }
                    }
                }
                .frame(maxWidth: 620)

                Text("about.footer".localized)
                    .font(.system(size: StudioLayout.caption))
                    .foregroundColor(colors.muted)
                    .padding(.bottom, 20)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var largePreview: some View {
        VStack(spacing: 4) {
            HStack {
                Text(state.file?.deletingPathExtension().lastPathComponent ?? "studio.wallpaper".localized)
                    .fontWeight(.semibold).lineLimit(1)
                Spacer()
                iconButton(.close, label: "studio.close", role: .photo) { showLargePreview = false }
                    .keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 8)
            ZStack {
                StudioPreviewSurface(media: model.media, fit: .fit)
                previewFeedback
            }
            .frame(minWidth: 510, idealWidth: 800, minHeight: 295, idealHeight: 450)
            .clipShape(RoundedRectangle(cornerRadius: StudioLayout.stageRadius))
        }
        .padding(8)
        .foregroundColor(StudioColors.photoInk)
        .background(StudioColors.photoBase)
    }

    private func panelHeader(_ title: String, close: @escaping () -> Void) -> some View {
        HStack {
            Text(title.localized).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            Spacer()
            iconButton(.close, label: "studio.close", action: close)
                .keyboardShortcut(.cancelAction)
        }.padding(.bottom, 4)
    }

    private func preferenceRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(colors.divider).frame(height: StudioLayout.hairline)
            content().toggleStyle(.switch).padding(.vertical, 8)
        }
    }

    private func iconButton(_ icon: LucideIcon, label: String, role: StudioButtonStyle.Role = .normal,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) { StudioIcon(icon) }
            .buttonStyle(StudioButtonStyle(colors: colors, role: role, iconOnly: true))
            .accessibilityLabel(label.localized).help(label.localized)
    }
}

private struct FeaturedWallpaperPane: View {
    @ObservedObject var browser: FeaturedWallpaperBrowser
    let language: String
    @Environment(\.colorScheme) private var colorScheme
    @StudioState private var selectedTag: String?
    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let catalog = browser.catalog, !catalog.wallpapers.isEmpty {
                let tags = Set(catalog.wallpapers.flatMap(\.tags))
                let activeTag = selectedTag.flatMap { tags.contains($0) ? $0 : nil }
                let items = activeTag.map { tag in catalog.wallpapers.filter { $0.tags.contains(tag) } } ?? catalog.wallpapers
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            tag("featured.all".localized, id: nil, active: activeTag)
                            ForEach(catalog.tags.filter { tags.contains($0.id) }) { entry in
                                tag(entry.title(language: language == "system" ? (Bundle.main.preferredLocalizations.first ?? "en") : language),
                                    id: entry.id, active: activeTag)
                            }
                        }
                    }
                    refreshButton
                }
                GeometryReader { proxy in
                    ScrollView {
                        masonry(items, width: proxy.size.width)
                            .padding(.bottom, 4)
                    }
                }
                if browser.loadFailed {
                    Text("featured.cached".localized).font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                }
            } else {
                VStack(spacing: 8) {
                    HStack {
                        Spacer(minLength: 0)
                        refreshButton
                    }
                    Spacer(minLength: 0)
                    if !browser.isLoading {
                        StudioIcon(.image, size: 24).foregroundColor(colors.muted)
                        Text((browser.loadFailed ? "featured.unavailable" : "featured.empty").localized)
                            .foregroundColor(colors.muted)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            WallpaperTransferBar(state: browser.transferState, cancel: browser.cancelTransfer,
                                 dismiss: browser.dismissStatus, apply: browser.applySavedWallpaper)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { browser.loadIfNeeded() }
    }

    private var refreshButton: some View {
        HStack(spacing: 6) {
            if browser.isLoading {
                ProgressView().controlSize(.small).accessibilityLabel("featured.loading".localized)
            }
            Button(action: browser.reload) { StudioIcon(.refresh) }
                .buttonStyle(StudioButtonStyle(colors: colors, iconOnly: true))
                .help("featured.refresh".localized).accessibilityLabel("featured.refresh".localized)
                .disabled(browser.isLoading)
        }
    }

    private func tag(_ title: String, id: String?, active: String?) -> some View {
        Button(title) { selectedTag = id }
            .buttonStyle(StudioButtonStyle(colors: colors, role: active == id ? .selected : .normal))
            .accessibilityAddTraits(active == id ? .isSelected : [])
    }

    /// Greedy shortest-column masonry using each wallpaper's real aspect ratio.
    private func masonry(_ items: [FeaturedWallpaperCatalog.Wallpaper], width: CGFloat) -> some View {
        let spacing: CGFloat = 12
        let minColumnWidth: CGFloat = 280
        let available = max(width, 1)
        let fittingColumns = max(1, Int((available + spacing) / (minColumnWidth + spacing)))
        let columnCount = max(1, min(fittingColumns, items.count))
        let columnWidth = (available - CGFloat(columnCount - 1) * spacing) / CGFloat(columnCount)
        var buckets = Array(repeating: [FeaturedWallpaperCatalog.Wallpaper](), count: columnCount)
        var heights = Array(repeating: CGFloat.zero, count: columnCount)
        for item in items {
            let index = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            buckets[index].append(item)
            heights[index] += columnWidth / Self.aspectRatio(for: item) + 58
        }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let decodePixelSize = min(2048, max(480, Int((columnWidth * scale).rounded(.up))))
        return HStack(alignment: .top, spacing: spacing) {
            ForEach(buckets.indices, id: \.self) { index in
                LazyVStack(spacing: spacing) {
                    ForEach(buckets[index]) { item in
                        FeaturedWallpaperCard(item: item, browser: browser, colors: colors, maxPixel: decodePixelSize)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    private static func aspectRatio(for item: FeaturedWallpaperCatalog.Wallpaper) -> CGFloat {
        let ratio = item.width > 0 && item.height > 0 ? CGFloat(item.width) / CGFloat(item.height) : 16.0 / 9.0
        return min(2.4, max(0.5, ratio))
    }
}

private struct FeaturedWallpaperCard: View {
    let item: FeaturedWallpaperCatalog.Wallpaper
    @ObservedObject var browser: FeaturedWallpaperBrowser
    let colors: StudioColors
    let maxPixel: Int
    @StudioState private var image: NSImage?
    @StudioState private var isLoading = true
    @StudioState private var hovering = false
    @StudioState private var videoPreviewURL: URL?
    @StudioState private var videoPreviewTemporary = false
    @StudioState private var videoPreviewLoading = false
    @StudioState private var videoPreviewToken = UUID()

    private var isVideo: Bool { MediaType.detect(item.download) == .video }

    private var aspectRatio: CGFloat {
        let ratio = item.width > 0 && item.height > 0 ? CGFloat(item.width) / CGFloat(item.height) : 16.0 / 9.0
        return min(2.4, max(0.5, ratio))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(aspectRatio, contentMode: .fit)
                .overlay {
                    ZStack(alignment: .bottomTrailing) {
                        Group {
                            if let videoPreviewURL {
                                LoopingVideoView(url: videoPreviewURL)
                            } else if let image {
                                Image(nsImage: image).resizable().scaledToFill()
                            } else if isLoading || videoPreviewLoading {
                                ProgressView().controlSize(.small)
                            } else {
                                StudioIcon(.image).foregroundColor(colors.muted)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if isVideo {
                            VideoBadge(isLoading: videoPreviewLoading)
                                .padding(8)
                        }
                    }
                }
                .background(colors.control)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: StudioLayout.thumbRadius))
                .accessibilityHidden(true)
            HStack(spacing: 3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).fontWeight(.semibold).lineLimit(1).help(item.title)
                    Text("\(item.width) × \(item.height)")
                        .font(.system(size: StudioLayout.caption, design: .monospaced)).foregroundColor(colors.muted)
                }
                Spacer(minLength: 0)
                Button { browser.download(item) } label: {
                    if browser.downloadingID == item.id { ProgressView().controlSize(.small) }
                    else { StudioIcon(.download) }
                }
                .buttonStyle(StudioButtonStyle(colors: colors, iconOnly: true))
                .disabled(browser.downloadingID != nil)
                .help("featured.download".localized)
                .accessibilityLabel("featured.downloadItem".localized(item.title))
            }
        }
        .onHover { inside in
            hovering = inside
            if inside { startVideoPreview() } else { stopVideoPreview() }
        }
        .onDisappear { stopVideoPreview() }
        .task(id: "\(item.download.absoluteString)#\(maxPixel)") {
            isLoading = image == nil
            image = await browser.image(for: item, maxPixel: maxPixel)
            isLoading = false
        }
    }

    private func startVideoPreview() {
        guard isVideo, item.previewVideo != nil, videoPreviewURL == nil else { return }
        if let cached = browser.cachedVideoPreviewURL(for: item) {
            videoPreviewToken = UUID()
            videoPreviewTemporary = false
            videoPreviewURL = cached
            return
        }
        let token = UUID()
        videoPreviewToken = token
        videoPreviewLoading = true
        Task { @MainActor in
            let resource = await browser.videoPreview(for: item)
            guard videoPreviewToken == token, hovering else {
                if let resource, resource.temporary { try? FileManager.default.removeItem(at: resource.url) }
                return
            }
            videoPreviewLoading = false
            if let resource {
                videoPreviewURL = resource.url
                videoPreviewTemporary = resource.temporary
            }
        }
    }

    private func stopVideoPreview() {
        guard videoPreviewURL != nil || videoPreviewLoading else { return }
        videoPreviewToken = UUID()
        videoPreviewLoading = false
        if videoPreviewTemporary, let url = videoPreviewURL { try? FileManager.default.removeItem(at: url) }
        videoPreviewTemporary = false
        videoPreviewURL = nil
    }
}

private struct FeaturedCacheControls: View {
    @ObservedObject var browser: FeaturedWallpaperBrowser
    let colors: StudioColors
    let limitMB: Int
    let setLimit: (Int) -> Void
    private static let limits = [0, 128, 256, 512, 1024, 2048]

    private var usageText: String {
        if limitMB == 0 { return "featured.cacheOffUsage".localized }
        let used = ByteCountFormatter.string(fromByteCount: browser.cacheBytes, countStyle: .file)
        let limit = ByteCountFormatter.string(fromByteCount: Int64(limitMB) * 1024 * 1024, countStyle: .file)
        return "featured.cacheUsage".localized(used, limit)
    }

    private func limitTitle(_ megabytes: Int) -> String {
        if megabytes == 0 { return "featured.cacheOff".localized }
        if megabytes % 1024 == 0 { return "\(megabytes / 1024) GB" }
        return "\(megabytes) MB"
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("featured.cacheTitle".localized)
                Text(usageText)
                    .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Picker("", selection: Binding(get: { limitMB }, set: setLimit)) {
                ForEach(Self.limits, id: \.self) { mb in Text(limitTitle(mb)).tag(mb) }
            }
            .labelsHidden().frame(width: 96)
            Button("featured.clearCache".localized) { browser.clearDisplayCache() }
                .buttonStyle(StudioButtonStyle(colors: colors, role: .field)).fixedSize()
                .disabled(browser.cacheBytes == 0)
        }
    }
}

private struct VideoBadge: View {
    var isLoading = false

    var body: some View {
        HStack(spacing: 3) {
            if isLoading {
                ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: 10, height: 10)
            } else {
                StudioIcon(.play, size: 10)
            }
            Text("featured.videoBadge".localized)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundColor(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.68), in: Capsule())
        .accessibilityLabel("featured.videoBadge".localized)
    }
}

private struct LoopingVideoView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> LoopingVideoContainerView {
        let view = LoopingVideoContainerView()
        view.configure(url: url)
        return view
    }

    func updateNSView(_ nsView: LoopingVideoContainerView, context: Context) {
        nsView.configure(url: url)
    }
}

final class LoopingVideoContainerView: NSView {
    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?
    private var loopObserver: NSObjectProtocol?
    private var currentURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        playerLayer?.frame = bounds
    }

    func configure(url: URL) {
        if currentURL == url, player != nil { return }
        stop()
        currentURL = url
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .none
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        layer.frame = bounds
        self.layer?.addSublayer(layer)
        loopObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak player] _ in
            player?.seek(to: .zero)
            player?.play()
        }
        self.player = player
        self.playerLayer = layer
        player.play()
    }

    func stop() {
        player?.pause()
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        loopObserver = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        player = nil
        currentURL = nil
    }

    deinit { stop() }
}

private struct WallpaperTransferBar: View {
    let state: WallpaperTransferState
    let cancel: () -> Void
    let dismiss: () -> Void
    let apply: () -> Bool
    @Environment(\.colorScheme) private var colorScheme
    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }
    private var isSaving: Bool { if case .saving = state { return true }; return false }

    @ViewBuilder var body: some View {
        switch state {
        case .idle: EmptyView()
        case .downloading, .saving:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                statusText(isSaving ? "featured.saving" : "featured.downloading")
                Spacer()
                if !isSaving {
                    Button("alert.cancel".localized, action: cancel)
                        .buttonStyle(StudioButtonStyle(colors: colors))
                }
            }
            .frame(minHeight: 36)
        case let .failed(key):
            HStack {
                statusText(key)
                Spacer(minLength: 0)
                dismissButton
            }
        case let .saved(url, _, added):
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.lastPathComponent).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    statusText(added ? "featured.added" : "featured.saved")
                }
                .help(url.path)
                Spacer(minLength: 0)
                Button("featured.apply".localized) { if apply() { dismiss() } }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .primary)).fixedSize()
                dismissButton
            }
        }
    }

    private var dismissButton: some View {
        Button(action: dismiss) { StudioIcon(.close) }
            .buttonStyle(StudioButtonStyle(colors: colors, iconOnly: true))
            .accessibilityLabel("studio.close".localized).help("studio.close".localized)
    }

    private func statusText(_ key: String) -> some View {
        Text(key.localized).font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
    }
}

private struct GitHubConfigSection: View {
    let colors: StudioColors
    let initialOwner: String
    let initialRepo: String
    let initialBranch: String
    let save: (String, String, String, String) -> String?
    @StudioState private var owner: String
    @StudioState private var repo: String
    @StudioState private var branch: String
    @StudioState private var token: String
    @StudioState private var statusMessage = ""
    @StudioState private var statusFailed = false
    @StudioState private var selectedRepo = ""
    @StudioState private var mode = 0
    @StudioState private var showCreateRepo = false
    @StudioState private var newRepoName = ""
    @StudioState private var newRepoPrivate = false
    @StudioState private var creatingRepo = false
    @StateObject private var oauth = GitHubOAuthSession()

    init(colors: StudioColors, initialOwner: String, initialRepo: String, initialBranch: String,
         save: @escaping (String, String, String, String) -> String?) {
        self.colors = colors
        self.initialOwner = initialOwner
        self.initialRepo = initialRepo
        self.initialBranch = initialBranch
        self.save = save
        _owner = StudioState(initialValue: initialOwner)
        _repo = StudioState(initialValue: initialRepo)
        _branch = StudioState(initialValue: initialBranch)
        _token = StudioState(initialValue: GitHubTokenStore.read())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $mode) {
                Text("prefs.tabOAuth".localized).tag(0)
                Text("prefs.tabManual".localized).tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text((mode == 0 ? "prefs.githubGuideOAuth" : "prefs.githubGuideManual").localized)
                .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                .fixedSize(horizontal: false, vertical: true)
            if mode == 0 {
                oauthPane
            } else {
                manualPane
            }
            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.system(size: StudioLayout.caption))
                    .foregroundColor(statusFailed ? .red : colors.muted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .onChange(of: selectedRepo) { fullName in
            guard let selected = oauth.repositories.first(where: { $0.fullName == fullName }) else { return }
            owner = selected.owner
            repo = selected.name
            branch = selected.defaultBranch
            if let error = save(owner, repo, branch, token) {
                statusMessage = error
                statusFailed = true
            } else {
                statusMessage = "prefs.saved".localized
                statusFailed = false
            }
        }
        .task {
            if oauth.repositories.isEmpty, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let effective = await GitHubTokenStore.validToken() {
                    if effective != token { token = effective }
                    await oauth.loadRepositories(token: effective)
                }
            }
            if let match = oauth.repositories.first(where: { $0.owner == owner && $0.name == repo }) {
                selectedRepo = match.fullName
            }
        }
    }

    @ViewBuilder
    private var oauthPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(oauth.isAuthorizing ? "prefs.oauthCancel".localized : "prefs.oauthLogin".localized) {
                    if oauth.isAuthorizing {
                        oauth.cancel()
                    } else {
                        oauth.start { accessToken, loginName in
                            owner = loginName
                            token = accessToken
                            selectedRepo = ""
                            statusMessage = ""
                            statusFailed = false
                        }
                    }
                }
                .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                if let loginName = oauth.login, !loginName.isEmpty {
                    Text("prefs.oauthSignedIn".localized(loginName))
                        .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if !token.isEmpty {
                    Button("prefs.signOut".localized) {
                        oauth.signOut()
                        token = ""
                        selectedRepo = ""
                        statusMessage = "prefs.signedOut".localized
                        statusFailed = false
                    }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                }
            }
            if oauth.isAuthorizing {
                VStack(alignment: .leading, spacing: 6) {
                    if let code = oauth.userCode {
                        Text("prefs.oauthWaiting".localized)
                            .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                        HStack(spacing: 8) {
                            Text(code)
                                .font(.system(size: 22, weight: .bold, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                            Button("prefs.oauthCopyCode".localized) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                            }
                            .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                        }
                    }
                    Text(oauth.statusMessage.isEmpty ? "prefs.oauthRequesting".localized : oauth.statusMessage)
                        .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                    if let url = oauth.verificationURL {
                        Button("prefs.oauthOpenBrowser".localized) { NSWorkspace.shared.open(url) }
                            .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(colors.control, in: RoundedRectangle(cornerRadius: StudioLayout.thumbRadius))
            }
            if !oauth.errorMessage.isEmpty {
                Text(oauth.errorMessage)
                    .font(.system(size: StudioLayout.caption)).foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Text("prefs.chooseRepo".localized)
                    .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                Picker("", selection: $selectedRepo) {
                    Text("prefs.chooseRepoPlaceholder".localized).tag("")
                    ForEach(oauth.repositories) { repository in
                        Text(repository.displayName).tag(repository.fullName)
                    }
                }
                .labelsHidden()
                .disabled(oauth.repositories.isEmpty)
                Spacer(minLength: 0)
                Button("prefs.loadRepos".localized) {
                    Task {
                        let effective = await GitHubTokenStore.validToken() ?? token.trimmingCharacters(in: .whitespacesAndNewlines)
                        if effective != token { token = effective }
                        await oauth.loadRepositories(token: effective)
                    }
                }
                .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || oauth.isLoadingRepositories)
            }
            if FeaturedWallpaperCatalog.isValidRepositoryName(owner), FeaturedWallpaperCatalog.isValidRepositoryName(repo) {
                Text("prefs.currentRepo".localized(owner, repo, branch.isEmpty ? FeaturedWallpaperCatalog.defaultBranch : branch))
                    .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                    .lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: 8) {
                Button("prefs.createRepo".localized) { showCreateRepo.toggle() }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                    .popover(isPresented: $showCreateRepo, arrowEdge: .bottom) { createRepoForm }
                Spacer(minLength: 0)
            }
        }
    }

    private var createRepoForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("prefs.createRepoTitle".localized).fontWeight(.semibold)
            TextField("prefs.repoName".localized, text: $newRepoName)
                .textFieldStyle(.roundedBorder)
            Toggle("prefs.privateRepo".localized, isOn: $newRepoPrivate)
            HStack {
                Spacer(minLength: 0)
                Button("alert.cancel".localized) { showCreateRepo = false }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                Button(creatingRepo ? "prefs.creating".localized : "prefs.create".localized) {
                    creatingRepo = true
                    let name = newRepoName.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        if let created = await oauth.createRepository(name: name, isPrivate: newRepoPrivate) {
                            selectedRepo = created.fullName
                            newRepoName = ""
                            showCreateRepo = false
                        }
                        creatingRepo = false
                    }
                }
                .buttonStyle(StudioButtonStyle(colors: colors, role: .primary))
                .disabled(newRepoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || creatingRepo)
            }
        }
        .padding(12)
        .frame(width: 280)
        .background(colors.panel)
    }

    @ViewBuilder
    private var manualPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                field("prefs.owner", text: $owner)
                field("prefs.repo", text: $repo)
            }
            HStack(alignment: .top, spacing: 8) {
                field("prefs.branch", text: $branch)
                field("prefs.token", text: $token, secure: true)
            }
            HStack(spacing: 8) {
                Button("prefs.createRepo".localized) { openURL("https://github.com/new") }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                Button("prefs.createToken".localized) { openURL("https://github.com/settings/tokens/new?scopes=repo&description=SakuraWallpaper%20Upload") }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                if !token.isEmpty {
                    Button("prefs.clearToken".localized) {
                        token = ""
                        GitHubTokenStore.clear()
                        statusMessage = "prefs.signedOut".localized
                        statusFailed = false
                    }
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                }
                Spacer(minLength: 0)
                Button("prefs.saveConfig".localized) {
                    if let error = save(owner, repo, branch, token) {
                        statusMessage = error
                        statusFailed = true
                    } else {
                        statusMessage = "prefs.saved".localized
                        statusFailed = false
                    }
                }
                .buttonStyle(StudioButtonStyle(colors: colors, role: .primary))
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, secure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.localized).font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
            if secure {
                SecureField("", text: text).textFieldStyle(.roundedBorder)
            } else {
                TextField("", text: text).textFieldStyle(.roundedBorder)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openURL(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

struct StudioIcon: View {
    let icon: LucideIcon
    let size: CGFloat
    init(_ icon: LucideIcon, size: CGFloat = 16) { self.icon = icon; self.size = size }

    var body: some View {
        Group {
            if let image = icon.image(at: size) {
                Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct StudioButtonStyle: ButtonStyle {
    enum Role { case normal, selected, primary, field, photo }
    let colors: StudioColors
    var role = Role.normal
    var iconOnly = false

    func makeBody(configuration: Configuration) -> some View {
        Control(configuration: configuration, colors: colors, role: role, iconOnly: iconOnly)
    }

    private struct Control: View {
        let configuration: ButtonStyleConfiguration
        let colors: StudioColors
        let role: Role
        let iconOnly: Bool
        @Environment(\.isEnabled) private var enabled
        @StudioState private var hovering = false

        private var foreground: Color {
            switch role {
            case .normal: return hovering ? colors.text : colors.muted
            case .selected: return colors.accentText
            case .primary: return colors.accentInk
            case .field: return colors.text
            case .photo: return StudioColors.photoInk
            }
        }
        private var background: Color {
            switch role {
            case .normal: return configuration.isPressed ? colors.pressed : hovering ? colors.hover : .clear
            case .selected: return configuration.isPressed ? colors.selectedPress : hovering ? colors.selectedHover : colors.selected
            case .primary: return hovering || configuration.isPressed ? colors.accentHover : colors.accent
            case .field: return configuration.isPressed ? colors.pressed : hovering ? colors.hover : colors.control
            case .photo: return hovering || configuration.isPressed ? StudioColors.photoOverlayHover : StudioColors.photoOverlay
            }
        }
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: StudioLayout.controlRadius)
            configuration.label
                .padding(.horizontal, iconOnly ? 0 : 10)
                .padding(.vertical, iconOnly ? 0 : 6)
                .frame(minWidth: iconOnly ? 36 : nil, minHeight: role == .field ? 33 : 36)
                .foregroundColor(foreground)
                .background(background, in: shape)
                .overlay {
                    if role == .photo {
                        shape.strokeBorder(StudioColors.photoBorder, lineWidth: StudioLayout.hairline)
                    } else if role == .field {
                        shape.strokeBorder(hovering ? colors.borderHover : colors.border, lineWidth: StudioLayout.hairline)
                    }
                }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.5)
                .onHover { hovering = enabled && $0 }
        }
    }
}

private extension WallpaperFitMode {
    var studioTitle: String {
        switch self {
        case .fill: return "studio.fill".localized
        case .fit: return "ui.fit.fit".localized
        case .stretch: return "ui.fit.stretch".localized
        }
    }
}

private struct StudioIntervalField: View {
    let minutes: Int
    let setInterval: (Int) -> Void
    @StudioState private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 5) {
            TextField("ui.rotationInterval".localized, text: $draft)
                .labelsHidden().multilineTextAlignment(.trailing).monospacedDigit()
                .frame(width: 48)
                .focused($editing)
                .onSubmit(commit)
                .onChange(of: editing) { if !$0 { commit() } }
            Text("ui.minutes".localized)
            Stepper("ui.rotationInterval".localized, value: Binding(get: { minutes }, set: setInterval), in: 1...1440)
                .labelsHidden()
        }
        .onAppear { draft = String(minutes) }
        .onChange(of: minutes) { draft = String($0) }
    }

    private func commit() {
        let value = Int(draft).map { min(1440, max(1, $0)) } ?? minutes
        if value != minutes { setInterval(value) }
        draft = String(value)
    }
}
