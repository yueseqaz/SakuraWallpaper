import SwiftUI

// Resolve the property wrapper explicitly; the macOS 27 CLT SDK also declares a
// State macro whose compiler plugin is not shipped with the standalone tools.
typealias StudioState<Value> = SwiftUI.State<Value>

// Radix Colors 3.0.0 (MIT, see Resources/Radix-LICENSE.txt). The preview uses the same sRGB steps.
private struct StudioColors {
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

private enum StudioLayout {
    static let caption: CGFloat = 12
    static let body: CGFloat = 14
    static let title: CGFloat = 24
    static let hairline: CGFloat = 0.5
    static let controlRadius: CGFloat = 6
    static let stageRadius: CGFloat = 10
    static let thumbRadius: CGFloat = 8
    static let thumbInset: CGFloat = 2
}

struct WallpaperStudioView: View {
    @ObservedObject var model: WallpaperStudioModel
    @Environment(\.colorScheme) private var colorScheme
    @StudioState private var showPreferences = false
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
                case .online:
                    OnlineWallpaperPane(browser: model.onlineBrowser()) { model.workspace = .display }
                case .featured:
                    FeaturedWallpaperPane(browser: model.featuredBrowser(), language: model.preferences.language)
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
        .sheet(isPresented: $showPreferences) { preferences }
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
            sidebarDestination(.online, icon: .globe, title: "online.title")
            Button { showPreferences = true } label: {
                HStack(spacing: 8) {
                    StudioIcon(.sliders)
                    Text("studio.preferences".localized)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(StudioButtonStyle(colors: colors))
            .keyboardShortcut(",", modifiers: .command)
        }
        .padding(.horizontal, 12)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .background(colors.panel)
    }

    private func sidebarDestination(_ destination: WallpaperStudioModel.Workspace, icon: LucideIcon, title: String) -> some View {
        let selected = model.workspace == destination
        return Button { model.workspace = destination } label: {
            HStack(spacing: 8) {
                StudioIcon(icon)
                Text(title.localized)
                Spacer(minLength: 0)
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
                iconButton(.refresh, label: "update.check", action: model.checkForUpdates)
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
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(itemWidth), spacing: 10, alignment: .topLeading), count: columns),
                          alignment: .leading, spacing: 12) {
                    ForEach(files, id: \.self) { url in
                        thumbnail(for: url, width: itemWidth, isAvailable: availableFiles.contains(url))
                    }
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

    private var preferences: some View {
        let prefs = model.preferences
        return VStack(spacing: 0) {
            panelHeader("studio.preferences", close: { showPreferences = false })
            preferenceRow {
                Picker("ui.appearance".localized, selection: Binding(get: { prefs.appearance }, set: model.setAppearance)) {
                    Text("ui.appearance.system".localized).tag(AppearanceMode.system)
                    Text("ui.appearance.light".localized).tag(AppearanceMode.light)
                    Text("ui.appearance.dark".localized).tag(AppearanceMode.dark)
                }
            }
            preferenceRow {
                Picker("menu.language".localized, selection: Binding(get: { prefs.language }, set: model.setLanguage)) {
                    Text("language.system".localized).tag("system")
                    Text("language.en".localized).tag("en")
                    Text("language.zh-Hans".localized).tag("zh-Hans")
                }
            }
            preferenceRow { Toggle("studio.launchAtLogin".localized, isOn: Binding(get: { prefs.launchAtLogin }, set: model.setLaunchAtLogin)) }
            preferenceRow { Toggle("studio.pauseWhenInvisible".localized, isOn: Binding(get: { prefs.pauseWhenInvisible }, set: model.setPauseWhenInvisible)) }
            preferenceRow { Toggle("studio.syncDesktop".localized, isOn: Binding(get: { prefs.syncDesktop }, set: model.setDesktopSync)) }
            preferenceRow {
                Picker("studio.newDisplay".localized, selection: Binding(get: { prefs.newScreenPolicy }, set: model.setNewScreenPolicy)) {
                    Text("ui.newScreenPolicy.inheritSyncGroup".localized).tag(New_Screen_Policy.inheritSyncGroup)
                    Text("ui.newScreenPolicy.blank".localized).tag(New_Screen_Policy.blank)
                }
            }
            preferenceRow {
                let path = (prefs.onlineWallpaperDirectory.path as NSString).abbreviatingWithTildeInPath
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("online.downloadLocation".localized)
                        Text(path)
                            .font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                            .lineLimit(1).truncationMode(.middle).help(prefs.onlineWallpaperDirectory.path)
                    }
                    Spacer(minLength: 0)
                    Button("online.chooseFolder".localized, action: model.chooseOnlineWallpaperDirectory)
                        .buttonStyle(StudioButtonStyle(colors: colors, role: .field)).fixedSize()
                }
            }
            if state.displays.count > 1, let id = state.selectedID,
               let display = state.displays.first(where: { $0.id == id }) {
                preferenceRow {
                    Toggle("studio.linkDisplay".localized, isOn: Binding(get: { display.linked }, set: { model.setLinked($0, id: id) }))
                        .help(display.name)
                }
            }
        }
        .padding(18).frame(width: 460)
        .background(colors.panel)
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

private struct OnlineWallpaperPane: View {
    @ObservedObject var browser: OnlineWallpaperBrowser
    let close: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @StudioState private var addsSite = false
    @StudioState private var address = ""
    @StudioState private var invalidAddress = false
    @FocusState private var addressFocused: Bool
    private var colors: StudioColors { StudioColors(dark: colorScheme == .dark) }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                iconButton(.arrowLeft, "online.back", action: browser.goBack).disabled(!browser.canGoBack)
                iconButton(.refresh, "online.reload", action: browser.reload)
                Rectangle().fill(colors.divider).frame(width: StudioLayout.hairline, height: 18).padding(.horizontal, 4)
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(browser.sites) { site in
                                siteTab(site).id(site.id)
                            }
                        }
                    }
                    .onChange(of: browser.selectedSite.id) { id in scroll.scrollTo(id, anchor: .trailing) }
                }
                iconButton(.download, "online.saveImage", action: browser.toggleImagePicker)
                    .accessibilityAddTraits(browser.isPickingImage ? .isSelected : [])
                    .disabled(!browser.canPickImage && !browser.isPickingImage)
                iconButton(.plus, "online.addSite") {
                    address = ""
                    invalidAddress = false
                    addsSite.toggle()
                }
                .popover(isPresented: $addsSite, arrowEdge: .bottom) { siteEditor }
                if browser.pageState == .loading {
                    ProgressView().controlSize(.small).accessibilityLabel("online.loading".localized)
                }
                iconButton(.close, "online.return", action: close)
            }
            if browser.isPickingImage {
                HStack {
                    Text("online.pickImage".localized).font(.system(size: StudioLayout.caption))
                    Spacer()
                    Button("alert.cancel".localized, action: browser.cancelImagePicker)
                        .buttonStyle(StudioButtonStyle(colors: colors))
                        .keyboardShortcut(.cancelAction)
                }
            }
            ZStack {
                OnlineWallpaperWebSurface(browser: browser, site: browser.selectedSite)
                    .accessibilityHidden(browser.pageState == .failed)
                if browser.pageState == .failed {
                    VStack(spacing: 8) {
                        Text("online.loadFailed".localized).fontWeight(.semibold)
                        Button("online.reload".localized, action: browser.reload)
                            .buttonStyle(StudioButtonStyle(colors: colors, role: .field))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(colors.panel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.panel)
            .clipShape(RoundedRectangle(cornerRadius: StudioLayout.stageRadius))
            .overlay {
                RoundedRectangle(cornerRadius: StudioLayout.stageRadius)
                    .strokeBorder(colors.border, lineWidth: StudioLayout.hairline).allowsHitTesting(false)
            }
            WallpaperTransferBar(state: browser.transferState, cancel: browser.cancelTransfer,
                                 dismiss: browser.dismissStatus, apply: browser.applySavedWallpaper)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .onDisappear(perform: browser.cancelImagePicker)
    }

    private func siteTab(_ site: OnlineWallpaperSite) -> some View {
        let selected = site == browser.selectedSite
        return Button { browser.select(site) } label: {
            Text(site.name).font(.system(size: StudioLayout.caption, weight: selected ? .semibold : .medium))
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 140)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(StudioButtonStyle(colors: colors, role: selected ? .selected : .normal))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if site != .hao {
                Button("online.removeSite".localized, role: .destructive) { browser.removeSite(site) }
            }
        }
    }

    private var siteEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("online.addSite".localized).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            TextField("online.siteAddress".localized, text: $address, prompt: Text("example.com"))
                .textFieldStyle(.roundedBorder)
                .focused($addressFocused)
                .task { addressFocused = true }
                .onChange(of: address) { _ in invalidAddress = false }
                .onSubmit(commitSite)
            if invalidAddress {
                Text("online.invalidAddress".localized).font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
            }
            HStack {
                Spacer()
                Button("alert.cancel".localized) { addsSite = false }
                    .buttonStyle(StudioButtonStyle(colors: colors)).keyboardShortcut(.cancelAction)
                Button("online.add".localized, action: commitSite)
                    .buttonStyle(StudioButtonStyle(colors: colors, role: .primary))
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 320)
        .background(colors.panel)
    }

    private func commitSite() {
        guard let site = OnlineWallpaperSite.userSite(address) else {
            invalidAddress = true
            return
        }
        browser.addSite(site)
        addsSite = false
    }

    private func iconButton(_ icon: LucideIcon, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { StudioIcon(icon) }
            .buttonStyle(StudioButtonStyle(colors: colors, iconOnly: true))
            .accessibilityLabel(key.localized).help(key.localized)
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
            HStack {
                Text("featured.title".localized)
                    .font(.system(size: StudioLayout.title, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if browser.isLoading { ProgressView().controlSize(.small).accessibilityLabel("featured.loading".localized) }
                Button(action: browser.reload) { StudioIcon(.refresh) }
                    .buttonStyle(StudioButtonStyle(colors: colors, iconOnly: true))
                    .help("online.reload".localized).accessibilityLabel("online.reload".localized)
                    .disabled(browser.isLoading)
            }
            if let catalog = browser.catalog, !catalog.wallpapers.isEmpty {
                let tags = Set(catalog.wallpapers.flatMap(\.tags))
                let activeTag = selectedTag.flatMap { tags.contains($0) ? $0 : nil }
                let items = activeTag.map { tag in catalog.wallpapers.filter { $0.tags.contains(tag) } } ?? catalog.wallpapers
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        tag("featured.all".localized, id: nil, active: activeTag)
                        ForEach(catalog.tags.filter { tags.contains($0.id) }) { entry in
                            tag(entry.title(language: language == "system" ? (Bundle.main.preferredLocalizations.first ?? "en") : language),
                                id: entry.id, active: activeTag)
                        }
                    }
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 162), spacing: 10, alignment: .top)], spacing: 12) {
                        ForEach(items) { item in
                            FeaturedWallpaperCard(item: item, browser: browser, colors: colors)
                        }
                    }
                }
                if browser.loadFailed {
                    Text("featured.cached".localized).font(.system(size: StudioLayout.caption)).foregroundColor(colors.muted)
                }
            } else {
                VStack(spacing: 8) {
                    if !browser.isLoading {
                        StudioIcon(.image, size: 24).foregroundColor(colors.muted)
                        Text((browser.loadFailed ? "featured.unavailable" : "featured.empty").localized)
                            .foregroundColor(colors.muted)
                    }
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

    private func tag(_ title: String, id: String?, active: String?) -> some View {
        Button(title) { selectedTag = id }
            .buttonStyle(StudioButtonStyle(colors: colors, role: active == id ? .selected : .normal))
            .accessibilityAddTraits(active == id ? .isSelected : [])
    }
}

private struct FeaturedWallpaperCard: View {
    let item: FeaturedWallpaperCatalog.Wallpaper
    @ObservedObject var browser: FeaturedWallpaperBrowser
    let colors: StudioColors
    @StudioState private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.clear.aspectRatio(16.0 / 9, contentMode: .fit)
                .overlay {
                    if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFill() }
                    else { StudioIcon(.image).foregroundColor(colors.muted) }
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
        .task(id: item.thumbnail) { thumbnail = await browser.thumbnail(for: item.thumbnail) }
    }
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
                statusText(isSaving ? "online.saving" : "online.downloading")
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
                    statusText(added ? "online.added" : "online.saved")
                }
                .help(url.path)
                Spacer(minLength: 0)
                Button("online.apply".localized) { if apply() { dismiss() } }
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

private struct StudioIcon: View {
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

private struct StudioButtonStyle: ButtonStyle {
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
