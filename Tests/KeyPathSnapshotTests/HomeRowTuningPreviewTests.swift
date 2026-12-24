import AppKit
@testable import KeyPathAppKit
import KeyPathRulesCore
import Metal
import SwiftUI
import XCTest

/// Renders every step of Tune Typing with the real Metal keyboard, for design
/// review. Skips unless `KEYPATH_STAGE_PREVIEW_DIR` is set.
@MainActor
final class HomeRowTuningPreviewTests: ScreenshotTestCase {
    func testRenderTuningSteps() async throws {
        guard let path = ProcessInfo.processInfo.environment["KEYPATH_STAGE_PREVIEW_DIR"], !path.isEmpty else {
            throw XCTSkip("Set KEYPATH_STAGE_PREVIEW_DIR to render previews.")
        }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = HomeRowModsConfig()
        var better = config
        better.oppositeHandMode = .release
        better.timing.holdDelay = 250
        let before = HomeRowComparison(config: config, score: .init(accidents: 0, missed: 2, capitals: 2, delay: 84))
        let after = HomeRowComparison(config: better, score: .init(accidents: 0, missed: 0, capitals: 0, delay: 96))
        for appearance in [KeyboardStageDisplayMode.Appearance.dark, .light] {
            // Closing a sheet cancels its practice, so nothing is shared.
            let ready = HomeRowPractice(session: Session().pause)
            let typing = HomeRowPractice(session: Session().pause)
            await typing.start()
            XCTAssertEqual(typing.phase, .typing)
            var clock = 1.0
            perform([.jet, .air], on: typing, clock: &clock)
            typing.receive("j", down: true, time: clock)
            let slipped = HomeRowPractice(session: Session().pause)
            await slipped.start()
            perform([.jet, .air, .copy, .capital], on: slipped, clock: &clock)
            slipped.receive("i", down: true, time: clock)
            slipped.receive("i", down: false, time: clock + 0.05)
            slipped.receive("a", down: true, time: clock + 0.1)
            slipped.receive("a", down: false, time: clock + 0.15)
            slipped.receive("p", down: true, time: clock + 0.2)
            XCTAssertNotNil(slipped.slip)
            let done = HomeRowPractice(session: Session().pause)
            await done.start()
            perform(HomeRowExercise.allCases + HomeRowExercise.allCases, on: done, clock: &clock)
            await done.restoration?.value
            XCTAssertEqual(done.phase, .complete)

            func exercise(_ practice: HomeRowPractice) -> HomeRowPracticeStage.Mode {
                .exercise(practice.current.exercise, count: practice.current.count, held: practice.current.held)
            }
            let steps: [(String, AnyView, HomeRowPracticeStage.Mode)] = [
                ("1-ready", sheet(ready), .homeRow),
                ("2-hands", AnyView(EmptyView()), .hands),
                ("3-typing", sheet(typing), exercise(typing)),
                ("4-slip", sheet(slipped), exercise(slipped)),
                ("5-result", sheet(done, before, after), .homeRow),
                ("6-applied", sheet(done, before, after, applied: true), .homeRow),
            ]
            let mode = KeyboardStageDisplayMode(appearance: appearance, reduceMotion: false, reduceTransparency: false, increaseContrast: false)
            for (name, view, stage) in steps {
                if name == "2-hands" {
                    let stalled = Session(stalls: true)
                    let pausing = HomeRowPractice(session: stalled.pause)
                    let start = Task { await pausing.start() }
                    while pausing.phase != .pausing {
                        await Task.yield()
                    }
                    try write(name, sheet(pausing), stage, appearance, mode, device, directory)
                    stalled.gate?.resume()
                    await start.value
                    pausing.cancel()
                    await pausing.restoration?.value
                    continue
                }
                try write(name, view, stage, appearance, mode, device, directory)
            }
            // The quiet states: no lit keys, one message.
            let held = Session()
            let restoring = HomeRowPractice(session: held.pause)
            await restoring.start()
            perform([.jet, .air], on: restoring, clock: &clock)
            held.keysUp = false
            restoring.cancel(.windowChanged)
            while restoring.phase != .restoring {
                await Task.yield()
            }
            try write("7-restoring", sheet(restoring), .resting, appearance, mode, device, directory)
            held.keysUp = true
            await restoring.restoration?.value
            XCTAssertEqual(restoring.phase, .interrupted)
            try write("8-paused", sheet(restoring), .resting, appearance, mode, device, directory)
            let broken = Session()
            let lost = HomeRowPractice(session: broken.pause)
            await lost.start()
            broken.canResume = false
            lost.cancel()
            await lost.restoration?.value
            XCTAssertEqual(lost.phase, .failed)
            try write("9-failed", sheet(lost), .resting, appearance, mode, device, directory)
            try write("a-fits", sheet(done, before), .homeRow, appearance, mode, device, directory)
            // Without Metal, and the live sheet in a real window.
            let fallback = AnyView(HomeRowPracticeStage(mode: .homeRow, renderer: .swiftUI)
                .frame(maxHeight: .infinity, alignment: .bottom))
            try savePNG(render(fallback, dark: appearance == .dark), "b-fallback", appearance, directory)
            if ProcessInfo.processInfo.environment["KEYPATH_STAGE_LIVE_WINDOW"] == "1" {
                try await captureWindow(sheet(HomeRowPractice(session: Session().pause)), "c-live", appearance, directory)
            }
            for practice in [typing, slipped] {
                practice.cancel()
                await practice.restoration?.value
            }
        }
    }

    private func write(_ name: String, _ view: AnyView, _ stage: HomeRowPracticeStage.Mode,
                       _ appearance: KeyboardStageDisplayMode.Appearance, _ mode: KeyboardStageDisplayMode,
                       _ device: any MTLDevice, _ directory: URL) throws
    {
        let page = try render(view, dark: appearance == .dark)
        var scene = HomeRowPracticeStage.scene(stage, displayMode: mode)
        scene = scene.applyingInteraction(KeyboardStageInteractionLevels(state: HomeRowPracticeStage.interaction(stage)))
        let presented = KeyboardStagePresentedFrame(scene: scene, entrance: .settled)
        let renderer = try KeyboardStageMetalRenderer(device: device, frame: presented, onFirstFramePresented: {}, onFailure: { _ in })
        let height = HomeRowPracticeStage.height
        let metal = try renderer.captureFrame(
            frame: presented, drawableSize: CGSize(width: HomeRowTuningSheet.size.width * 2, height: height * 2), windowX: SIMD2<Float>(0, 1)
        )
        let size = HomeRowTuningSheet.size
        let keyboard = Image(decorative: metal.image, scale: 2)
            .mask(LinearGradient(gradient: HomeRowPracticeStage.fade, startPoint: .top, endPoint: .bottom))
        // The sheet draws its fallback keyboard offscreen; cover it with the
        // Metal frame, then put the words back on top.
        let background = KeyboardStagePalette(displayMode: mode).backgroundBottom.color
        let composed = ZStack(alignment: .bottom) {
            Image(nsImage: page)
            ZStack { background; keyboard }.frame(width: size.width, height: height)
        }.frame(width: size.width, height: size.height)
        let renderer2 = ImageRenderer(content: composed)
        renderer2.scale = 2
        let bitmap = try NSBitmapImageRep(cgImage: XCTUnwrap(renderer2.cgImage))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: directory.appendingPathComponent("\(name)-\(appearance == .dark ? "dark" : "light").png"))
    }

    private func captureWindow(_ view: AnyView, _ name: String, _ appearance: KeyboardStageDisplayMode.Appearance, _ directory: URL) async throws {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 200, y: 200), size: HomeRowTuningSheet.size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        defer { window.close() }
        // The renderer starts on the main actor, so wait without blocking it.
        await withCheckedContinuation { done in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { done.resume() }
        }
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        let file = directory.appendingPathComponent("\(name)-\(appearance == .dark ? "dark" : "light").png")
        capture.arguments = ["-x", "-o", "-l\(window.windowNumber)", file.path]
        try capture.run()
        capture.waitUntilExit()
        XCTAssertEqual(capture.terminationStatus, 0)
    }

    private func savePNG(_ image: NSImage, _ name: String, _ appearance: KeyboardStageDisplayMode.Appearance, _ directory: URL) throws {
        let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: directory.appendingPathComponent("\(name)-\(appearance == .dark ? "dark" : "light").png"))
    }

    @MainActor
    private final class Session {
        var generation: UInt64 = 0
        var running = true
        var keysUp = true
        var canResume = true
        var gate: CheckedContinuation<Void, Never>?
        let stalls: Bool

        init(stalls: Bool = false) {
            self.stalls = stalls
        }

        var pause: HomeRowPause {
            HomeRowPause(
                generation: { self.generation }, running: { self.running }, stopped: { !self.running },
                pause: {
                    if self.stalls { await withCheckedContinuation { self.gate = $0 } }
                    self.generation += 1; self.running = false; return true
                },
                resume: { self.generation += 1; self.running = self.canResume; return self.canResume },
                keysUp: { self.keysUp }
            )
        }
    }

    private func perform(_ exercises: [HomeRowExercise], on practice: HomeRowPractice, clock: inout Double) {
        for exercise in exercises {
            for (index, key) in exercise.keys.enumerated() {
                practice.receive(key, down: true, time: clock)
                clock += 0.06
                let holds = exercise.isChord && index == exercise.chordIndex
                if !holds { practice.receive(key, down: false, time: clock); clock += 0.04 }
                if exercise.isChord, index == exercise.chordIndex + 1 {
                    practice.receive(exercise.keys[exercise.chordIndex], down: false, time: clock)
                    clock += 0.04
                }
            }
            clock += 0.5
        }
    }

    private func sheet(_ practice: HomeRowPractice, _ before: HomeRowComparison? = nil,
                       _ after: HomeRowComparison? = nil, applied: Bool = false) -> AnyView
    {
        AnyView(HomeRowTuningSheet(original: HomeRowModsConfig(), session: Session().pause, practice: practice,
                                   baseline: before, suggestion: after, applied: applied) { _, _ in true })
    }

    private func render(_ view: AnyView, dark: Bool) throws -> NSImage {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: HomeRowTuningSheet.size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = NSImage(size: HomeRowTuningSheet.size)
        image.addRepresentation(bitmap)
        return image
    }
}
