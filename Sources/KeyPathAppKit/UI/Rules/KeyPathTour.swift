import KeyPathCore
import SwiftUI

/// The same introduction runs on first setup and Help > Replay KeyPath Tour.
struct KeyPathTour: View {
    enum Page { case welcome, movie, style, layer, lessons }
    let lessons: FirstSuccessOnboardingDialog
    let enableNavigation: @MainActor () async throws -> TourNavigationState
    let defaults: UserDefaults
    let previewOnly: Bool
    @State private var page: Page = .welcome
    @State private var choice: TourStyle
    @State private var example: GMKColorway?
    @State private var navigation: TourNavigationState
    @State private var sheet = false
    @State private var practicing = false
    @State private var exercise = TourExercise()
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(lessons: FirstSuccessOnboardingDialog, navigationEnabled: Bool, defaults: UserDefaults, previewOnly: Bool,
         enableNavigation: @escaping @MainActor () async throws -> TourNavigationState)
    {
        self.lessons = lessons
        _navigation = State(initialValue: navigationEnabled ? .configured : .available)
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

    private func travel(from edge: Edge) -> AnyTransition {
        reduceMotion ? .identity : .move(edge: edge)
    }

    var body: some View {
        ZStack {
            pages
        }
        .clipped()
        .animation(reduceMotion ? nil : .smooth(duration: 0.48), value: page)
    }

    @ViewBuilder private var pages: some View {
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
                        guard session.canAdvanceWithoutInstalling else { return .ignored }
                        if session.step == .rules { lessons.finishInKeyboard() }
                        else { _ = coordinator.moveForward() }
                    default: return .ignored
                    }
                    return .handled
                }
                .transition(travel(from: .trailing))
        } else {
            GeometryReader { geometry in
                VStack(spacing: 10) {
                    ZStack {
                        if page == .layer {
                            TourLayerPractice(
                                previewOnly: previewOnly,
                                enable: enableNavigation,
                                practicing: $practicing,
                                busy: $coordinator.installingNavigation,
                                exercise: $exercise,
                                navigation: $navigation
                            ).transition(travel(from: .trailing))
                        } else {
                            intro.transition(travel(from: .leading))
                        }
                    }.clipped()
                    footer
                }
                .frame(width: 920, height: 708)
                .scaleEffect(min(1.14, geometry.size.height / 724, geometry.size.width / 948))
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .padding(.top, 40)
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
                // Finish on the chosen design before the same image moves into the picker.
                if example?.id != choice.selection {
                    example = choice.current
                    do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
                }
                if !Task.isCancelled, page == .movie { page = .style }
            }
            .transition(travel(from: .leading))
        }
    }

    /// Local atlas artwork stays outside the distribution. Never contact third-party image hosts on launch.
    private var reference: NSImage? {
        guard !previewOnly, style.atlas != nil else { return nil }
        return NSImage(contentsOf: URL.applicationSupportDirectory
            .appending(path: "KeyPath/Atlas/\(style.id).jpg"))
    }

    private var intro: some View {
        let artwork = reference
        return VStack(spacing: 12) {
            Spacer(minLength: 0)
            // A single image and keyboard stay mounted across the three compositions.
            // Animate their frames directly so a page change never replaces either surface.
            ZStack {
                if page == .welcome {
                    VStack(spacing: 12) {
                        Text("Welcome to KeyPath", bundle: KeyPathAppKitResources.bundle).font(.system(size: 46, weight: .semibold))
                        Text("Change how your Mac keyboard looks and works.", bundle: KeyPathAppKitResources.bundle)
                            .font(.title2).foregroundStyle(.secondary)
                    }.transition(travel(from: .top))
                }
                if page == .style {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Choose your style.", bundle: KeyPathAppKitResources.bundle).font(.largeTitle.bold())
                        Text("Continue saves this style to your KeyPath overlay.", bundle: KeyPathAppKitResources.bundle)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            ForEach(TourStyle.featured) { item in
                                TourStyleTile(style: item, selected: choice.selection == item.id) { choice.selection = item.id }
                                    .frame(width: 112)
                            }
                        }
                        Button("See all 20 styles") { sheet = true }
                            .accessibilityIdentifier("tour-all-styles")
                    }.frame(width: 356, alignment: .leading)
                        .offset(x: artwork == nil ? 0 : -234)
                        .transition(travel(from: .leading))
                }
                if page != .welcome, let artwork {
                    photo(artwork, width: page == .movie ? 672 : 442, height: page == .movie ? 256 : 230)
                        .offset(x: page == .movie ? 0 : 191, y: page == .movie ? -17 : -14)
                        .transition(travel(from: .bottom))
                }
                if page == .movie, artwork == nil {
                    Text("Your keyboard, reimagined.", bundle: KeyPathAppKitResources.bundle)
                        .font(.largeTitle.bold()).transition(travel(from: .top))
                }
                if page != .welcome {
                    Text(verbatim: style.name + "  ·  " + style.designer)
                        .font(.headline).foregroundStyle(.secondary)
                        .offset(x: page == .style && artwork != nil ? 191 : 0,
                                y: page == .style ? 119 : artwork == nil ? 44 : 130)
                        .transition(travel(from: .bottom))
                }
            }
            .frame(width: 860, height: page == .welcome ? 180 : page == .movie ? 290 : 270)
            .clipped()
            TourKeyboard(style: style)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: style.name + " keyboard preview"))
            Spacer(minLength: 0)
        }.frame(maxHeight: .infinity)
    }

    private func photo(_ image: NSImage, width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                .frame(width: width, height: height).clipped()
                .id(style.id).transition(reduceMotion ? .identity : .opacity)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.12)))
        .accessibilityLabel(Text(verbatim: style.name))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.42), value: style.id)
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
                    Group {
                        if page == .welcome { Text("Get Started", bundle: KeyPathAppKitResources.bundle) }
                        else { Text("Continue", bundle: KeyPathAppKitResources.bundle) }
                    }.transition(.identity)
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
        case .welcome:
            example = TourStyle.featured.first
            page = reduceMotion ? .style : .movie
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
