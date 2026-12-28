import KeyPathCore
import SwiftUI

/// The same introduction runs on first setup and Help > Replay KeyPath Tour.
struct KeyPathTour: View {
    enum Page { case welcome, movie, style, layer, lessons }
    let lessons: FirstSuccessOnboardingDialog
    let navigationEnabled: Bool
    let enableNavigation: @MainActor () async throws -> Void
    let defaults: UserDefaults
    let previewOnly: Bool
    @State private var page: Page = .welcome
    @State private var choice: TourStyle
    @State private var example: GMKColorway?
    @State private var installed = false
    @State private var sheet = false
    @State private var practicing = false
    @State private var exercise = TourExercise()
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(lessons: FirstSuccessOnboardingDialog, navigationEnabled: Bool, defaults: UserDefaults, previewOnly: Bool,
         enableNavigation: @escaping @MainActor () async throws -> Void)
    {
        self.lessons = lessons
        self.navigationEnabled = navigationEnabled
        self.defaults = defaults
        self.previewOnly = previewOnly
        self.enableNavigation = enableNavigation
        _choice = State(initialValue: TourStyle(defaults: defaults))
    }

    private var style: GMKColorway {
        page == .movie ? example ?? choice.current : choice.current
    }

    private var coordinator: FirstSuccessOnboardingActionCoordinator {
        lessons.actionCoordinator
    }

    var body: some View {
        @Bindable var coordinator = coordinator
        if page == .lessons {
            lessons.withIntroduction { page = .layer }
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .onAppear { focused = true }
                .onKeyPress(phases: .down) { key in
                    guard coordinator.canDismiss, key.modifiers.intersection([.shift, .command, .control, .option]).isEmpty else { return .ignored }
                    let session = coordinator.session
                    switch key.key {
                    case .leftArrow, .upArrow, "h", "k":
                        if session.step == .capsLock { page = .layer }
                        else { _ = coordinator.moveBack() }
                    case .rightArrow, .downArrow, "l", "j":
                        // Navigation never approves an installation or writes a shortcut.
                        guard session.currentPhase.isInstalled || session.currentPhase == .blocked ||
                            (session.step == .launcher && !session.hyperPhase.isInstalled) else { return .ignored }
                        if session.step == .rules { lessons.finishInKeyboard() }
                        else { _ = coordinator.moveForward() }
                    default: return .ignored
                    }
                    return .handled
                }
        } else {
            GeometryReader { geometry in
                VStack(spacing: 10) {
                    if page == .layer {
                        TourLayerPractice(
                            enabled: navigationEnabled,
                            enable: enableNavigation,
                            practicing: $practicing,
                            busy: $coordinator.installingNavigation,
                            exercise: $exercise,
                            installed: $installed
                        )
                    } else {
                        intro
                    }
                    footer
                }
                .frame(width: 920, height: 640)
                .scaleEffect(min(1, geometry.size.height / 650, geometry.size.width / 930))
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .padding(.top, 28)
            .background {
                RadialGradient(colors: [style.accentBaseColor.opacity(0.22), .clear], center: .top, startRadius: 0, endRadius: 680)
                    .background(Color(white: 0.074)).ignoresSafeArea()
            }
            .environment(\.colorScheme, .dark)
            .disabled(coordinator.installingNavigation)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onChange(of: sheet) { if !sheet { focused = true } }
            .onChange(of: practicing) { focused = true }
            .onKeyPress(phases: .down, action: keyboard)
            .sheet(isPresented: $sheet) { TourStyleSheet(choice: $choice) }
            .task(id: page) {
                guard page == .movie else { return }
                for item in TourStyle.featured {
                    example = item
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
                if !Task.isCancelled, page == .movie { page = .style }
            }
        }
    }

    /// Local atlas artwork stays outside the distribution. Never contact third-party image hosts on launch.
    private var reference: NSImage? {
        guard !previewOnly, style.atlas != nil else { return nil }
        return NSImage(contentsOf: URL.applicationSupportDirectory
            .appending(path: "KeyPath/Atlas/\(style.id).jpg"))
    }

    private var intro: some View {
        introContent(reference: reference)
    }

    private func introContent(reference: NSImage?) -> some View {
        VStack(spacing: 14) {
            Spacer()
            switch page {
            case .welcome:
                Text("Welcome to KeyPath", bundle: KeyPathAppKitResources.bundle).font(.system(size: 46, weight: .semibold))
                Text("Change how your Mac keyboard looks and works.", bundle: KeyPathAppKitResources.bundle).font(.title2).foregroundStyle(.secondary)
            case .movie:
                Text("Your keyboard, reimagined.", bundle: KeyPathAppKitResources.bundle).font(.largeTitle.bold())
                if reference == nil { Text(verbatim: style.name + "  ·  " + style.designer).font(.title3) }
            default:
                Text("Choose your style.", bundle: KeyPathAppKitResources.bundle).font(.largeTitle.bold())
                Text("KeyPath shows your keys and shortcuts on screen. Continue saves this style to your overlay.", bundle: KeyPathAppKitResources.bundle)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    ForEach(TourStyle.featured) { item in
                        TourStyleTile(style: item, selected: choice.selection == item.id) { choice.selection = item.id }
                            .frame(width: 158)
                    }
                    Button("See all 20 styles") { sheet = true }
                        .accessibilityIdentifier("tour-all-styles")
                }
                if reference == nil { Text(verbatim: style.name + "  ·  " + style.designer).font(.callout) }
            }
            if let reference {
                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 12) {
                        Image(nsImage: reference).resizable().interpolation(.high).scaledToFill()
                            .frame(width: 442, height: 246).clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .id(style.id).transition(.opacity)
                            .accessibilityLabel(Text(verbatim: style.name))
                        Text(verbatim: style.name + "  ·  " + style.designer)
                    }
                    VStack(spacing: 12) {
                        TourKeyboard(style: style).scaleEffect(0.515).frame(width: 442, height: 246)
                            .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 18))
                        Text("Your KeyPath overlay", bundle: KeyPathAppKitResources.bundle)
                    }
                }
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.36), value: style.id)
            } else {
                TourKeyboard(style: style)
            }
            Spacer()
        }.frame(maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 18) {
            if page != .welcome {
                Button("Back", action: back).buttonStyle(.plain).accessibilityIdentifier("tour-back")
                    .help("←, ↑, H or K")
            }
            Spacer()
            if page == .style || page == .layer {
                Text("\(page == .style ? 1 : 2) of \(FirstSuccessOnboardingSession.Step.allCases.count + 2)", bundle: KeyPathAppKitResources.bundle)
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Button(action: advance) {
                HStack(spacing: 9) {
                    if page == .welcome { Text("Get Started", bundle: KeyPathAppKitResources.bundle) }
                    else { Text("Continue", bundle: KeyPathAppKitResources.bundle) }
                    Image(systemName: "return").font(.caption2).frame(width: 20, height: 15)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.5)))
                        .accessibilityHidden(true)
                }
            }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("tour-next").help("Return, →, ↓, L or J")
        }.frame(width: 844, height: 46)
    }

    private func advance() {
        guard coordinator.canDismiss, !sheet else { return }
        switch page {
        case .welcome: page = reduceMotion ? .style : .movie
        case .movie: page = .style
        case .style:
            if !previewOnly { choice.commit(to: defaults) }
            page = .layer
        case .layer: practicing = false; page = .lessons
        case .lessons: break
        }
    }

    private func back() {
        guard coordinator.canDismiss else { return }
        practicing = false
        page = page == .layer ? .style : .welcome
    }

    private func keyboard(_ press: SwiftUI.KeyPress) -> SwiftUI.KeyPress.Result {
        guard !sheet, press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
        if press.key == .escape && practicing { practicing = false; return .handled }
        let directions: [KeyEquivalent] = [.leftArrow, .downArrow, .upArrow, .rightArrow]
        let letters: [KeyEquivalent] = ["h", "j", "k", "l"]
        guard let i = directions.firstIndex(of: press.key) ?? letters.firstIndex(of: press.key) else { return .ignored }
        if practicing { exercise.tap(i) }
        else if i == 0 || i == 2 { back() }
        else { advance() }
        return .handled
    }
}

/// Render the real overlay with a local override. Transition only the incoming board.
struct TourKeyboard: View {
    let style: GMKColorway
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previous: GMKColorway?
    @State private var progress: CGFloat = 1

    private func keyboard(_ item: GMKColorway) -> some View {
        OverlayKeyboardView(layout: .macBookUS, keymap: .qwertyUS, includeKeymapPunctuation: false, isDarkMode: true, previewColorway: item)
            .allowsHitTesting(false)
    }

    var body: some View {
        ZStack {
            if let previous { keyboard(previous).accessibilityHidden(true) }
            keyboard(style).mask(TourSweep(progress: progress))
        }
        .frame(width: 790, height: 310)
        .padding(10)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 22))
        .onChange(of: style.id) { old, _ in
            guard !reduceMotion else { previous = nil; progress = 1; return }
            previous = GMKColorway.find(id: old)
            progress = 0
            withAnimation(.easeInOut(duration: 0.42), completionCriteria: .removed) {
                progress = 1
            } completion: {
                if previous?.id == old { previous = nil }
            }
        }
    }
}

private struct TourSweep: View, Animatable {
    nonisolated var progress: CGFloat
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        LinearGradient(colors: [.white, .clear], startPoint: UnitPoint(x: 1.35 * progress - 0.35, y: 0.5), endPoint: UnitPoint(x: 1.35 * progress, y: 0.5))
    }
}
