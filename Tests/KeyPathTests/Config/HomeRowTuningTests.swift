@testable import KeyPathAppKit
import KeyPathRulesCore
@preconcurrency import XCTest

@MainActor
final class HomeRowTuningTests: XCTestCase {
    @MainActor
    private final class Worker {
        var generation: UInt64 = 0
        var running = true
        var keysUp = true
        var resumes = 0
        var canResume = true
        var givenUp = 0
        var duringPause: (() -> Void)?

        var session: HomeRowPause {
            HomeRowPause(
                generation: { self.generation },
                running: { self.running },
                stopped: { !self.running },
                pause: {
                    self.generation += 1
                    self.duringPause?()
                    self.running = false
                    return true
                },
                resume: {
                    self.generation += 1
                    self.resumes += 1
                    self.running = self.canResume
                    return self.running
                },
                keysUp: { self.keysUp },
                giveUp: { self.givenUp += 1 }
            )
        }
    }

    func testRefusesStoppedWorkerAndHeldKeys() async {
        for running in [false, true] {
            let worker = Worker()
            worker.running = running
            worker.keysUp = !running
            let practice = HomeRowPractice(session: worker.session)
            await practice.start()
            XCTAssertEqual(practice.phase, .interrupted)
            XCTAssertEqual(worker.generation, 0)
        }
    }

    func testDismissalDuringPauseRestoresExactlyOnce() async {
        let worker = Worker()
        let practice = HomeRowPractice(session: worker.session)
        worker.duringPause = { [weak practice] in practice?.cancel() }
        await practice.start()
        practice.cancel()
        await practice.restoration?.value
        XCTAssertEqual(practice.phase, .interrupted)
        XCTAssertEqual(worker.resumes, 1)
        XCTAssertTrue(worker.running)
        XCTAssertTrue(practice.trials.isEmpty)
    }

    func testNewerManualStopWinsOverPractice() async {
        let worker = Worker()
        let practice = HomeRowPractice(session: worker.session)
        await practice.start()
        XCTAssertEqual(practice.phase, .typing)
        worker.generation += 1
        practice.receive("j", down: true, time: 1)
        await practice.restoration?.value
        XCTAssertEqual(practice.phase, .interrupted)
        XCTAssertEqual(worker.resumes, 0)
        XCTAssertFalse(worker.running)
    }

    func testRetryDiscardsWrongInputAndRestoreFailureIsVisible() async {
        let worker = Worker()
        worker.canResume = false
        let practice = HomeRowPractice(session: worker.session)
        await practice.start()
        practice.receive("j", down: true, time: 1)
        practice.receive("z", down: true, time: 1.01)
        practice.receive("j", down: true, time: 1.02, repeating: true)
        XCTAssertEqual(practice.phase, .typing)
        practice.receive("j", down: false, time: 1.03)
        XCTAssertTrue(practice.retry)
        XCTAssertEqual(practice.current.count, 0)
        XCTAssertFalse(practice.current.script.contains("z"))
        practice.cancel()
        await practice.restoration?.value
        XCTAssertEqual(practice.phase, .failed)
        XCTAssertEqual(worker.resumes, 1)
    }

    func testPracticeThatCannotRestoreHandsRemappingBack() async {
        let worker = Worker()
        let practice = HomeRowPractice(session: worker.session, restoreLimit: .zero)
        await practice.start()
        worker.keysUp = false
        practice.cancel()
        await practice.restoration?.value
        XCTAssertEqual(practice.phase, .failed)
        XCTAssertEqual(worker.resumes, 0)
        XCTAssertEqual(worker.givenUp, 1)
    }

    private func typing(_ worker: Worker) async -> HomeRowPractice {
        let practice = HomeRowPractice(session: worker.session)
        await practice.start()
        XCTAssertEqual(practice.phase, .typing)
        return practice
    }

    private func tap(_ practice: HomeRowPractice, _ keys: String, from start: TimeInterval) {
        for (index, key) in keys.enumerated() {
            let time = start + Double(index) * 0.1
            practice.receive(String(key), down: true, time: time)
            practice.receive(String(key), down: false, time: time + 0.05)
        }
    }

    func testFinishingTheWordAfterASlipKeepsTheFirstExplanation() async {
        let practice = await typing(Worker())
        tap(practice, "jwet", from: 1)
        XCTAssertEqual(practice.slip, .wrongKey(got: "w", expected: "e"))
        // Later, a deliberate wrong start is explained as such.
        tap(practice, "e", from: 5)
        XCTAssertEqual(practice.slip, .wrongKey(got: "e", expected: "j"))
        tap(practice, "jet", from: 7)
        XCTAssertNil(practice.slip)
        XCTAssertEqual(practice.trials.count, 1)
        XCTAssertEqual(practice.current.exercise, .air)
    }

    func testRestartWaitsForOtherKeysToComeUp() async {
        let practice = await typing(Worker())
        practice.receive("x", down: true, time: 1)
        practice.receive("j", down: true, time: 3)
        XCTAssertEqual(practice.slip, .wrongKey(got: "x", expected: "j"))
        XCTAssertEqual(practice.current.count, 0)
        practice.receive("x", down: false, time: 3.1)
        practice.receive("j", down: false, time: 3.2)
        tap(practice, "jet", from: 4)
        XCTAssertEqual(practice.trials.count, 1)
    }

    func testLetterWithAttachedShiftIsExplained() async throws {
        let practice = await typing(Worker())
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 1, windowNumber: window.windowNumber,
            context: nil, characters: "J", charactersIgnoringModifiers: "J", isARepeat: false, keyCode: 38
        ))
        PracticeField.Field(practice: practice).reportModifiedKey(event)
        XCTAssertEqual(practice.slip, .realModifier)
        XCTAssertEqual(practice.slips, 1)
        XCTAssertEqual(practice.phase, .typing)
    }

    func testRealModifierAndCapsLockSpoilOnlyTheAttempt() async {
        let worker = Worker()
        let practice = await typing(worker)
        practice.receiveModifiers(capsLock: false, other: true)
        practice.receiveModifiers(capsLock: false, other: false)
        XCTAssertEqual(practice.slip, .realModifier)
        practice.receiveModifiers(capsLock: true, other: false)
        XCTAssertEqual(practice.slip, .capsLock)
        practice.receiveModifiers(capsLock: false, other: false)
        XCTAssertEqual(practice.slip, .startAgain)
        XCTAssertEqual(practice.phase, .typing)
        XCTAssertEqual(worker.resumes, 0)
        tap(practice, "jet", from: 1)
        XCTAssertEqual(practice.trials.count, 1)
    }

    func testSlipsSayWhatHappened() {
        var early = HomeRowTrial(.copy)
        XCTAssertNil(early.attempt("j", down: true, time: 0))
        XCTAssertNil(early.attempt("j", down: false, time: 0.1))
        XCTAssertEqual(early.attempt("c", down: true, time: 0.2), .letGoEarly(hold: "j", tap: "c"))
        var late = HomeRowTrial(.mixed)
        for key in ["i", "a", "p"] {
            XCTAssertNil(late.attempt(key, down: true, time: 0.1))
        }
        XCTAssertEqual(late.attempt("h", down: true, time: 0.2), .heldTooLong(hold: "a", next: "h"))
        var slow = HomeRowTrial(.jet)
        XCTAssertNil(slow.attempt("j", down: true, time: 0))
        XCTAssertEqual(slow.attempt("e", down: true, time: 5), .tooSlow)
        // An unnamed key is described, never shown by its code.
        XCTAssertFalse(HomeRowGuidance.problem(.wrongKey(got: "key-122", expected: "j")).contains("122"))
        XCTAssertTrue(HomeRowGuidance.problem(.wrongKey(got: "w", expected: "e")).contains("W"))
    }

    func testGuidanceFollowsTheKeysOfAChord() {
        var trial = HomeRowTrial(.mixed)
        var lines = [HomeRowGuidance.next(trial)]
        var time = 0.0
        for (key, down) in [("i", true), ("i", false), ("a", true), ("p", true), ("p", false), ("a", false)] {
            XCTAssertNil(trial.attempt(key, down: down, time: time))
            time += 0.1
            lines.append(HomeRowGuidance.next(trial))
        }
        XCTAssertEqual(lines[0], "Start with I")
        XCTAssertEqual(lines[2], "Press A and keep holding it")
        XCTAssertEqual(lines[3], "Keep holding A and tap P")
        XCTAssertEqual(lines[4], "Let go of A, then type H")
        XCTAssertEqual(lines[6], "Now H")
    }

    func testContinueKeepsFinishedExercises() async {
        let worker = Worker()
        let practice = await typing(worker)
        tap(practice, "jet", from: 1)
        practice.receive("a", down: true, time: 2)
        practice.cancel(.windowChanged)
        await practice.restoration?.value
        XCTAssertEqual(practice.phase, .interrupted)
        XCTAssertEqual(practice.interruption, .windowChanged)
        XCTAssertEqual(practice.trials.count, 1)
        await practice.start()
        XCTAssertEqual(practice.phase, .typing)
        XCTAssertEqual(practice.current.exercise, .air)
        XCTAssertEqual(practice.current.count, 0)
        tap(practice, "air", from: 3)
        XCTAssertEqual(practice.trials.count, 2)
        XCTAssertEqual(worker.resumes, 1)
    }

    func testContinueAfterTheLastExerciseGoesToTheResult() async {
        let worker = Worker()
        let practice = await typing(worker)
        var time = 1.0
        func send(_ key: String, _ down: Bool) {
            practice.receive(key, down: down, time: time)
            time += 0.05
        }
        for exercise in HomeRowExercise.allCases + HomeRowExercise.allCases {
            let hold = exercise.isChord ? exercise.keys[exercise.chordIndex] : nil
            for (index, key) in exercise.keys.enumerated() {
                send(key, true)
                if key != hold { send(key, false) }
                if let hold, index == exercise.chordIndex + 1 { send(hold, false) }
            }
        }
        XCTAssertEqual(practice.phase, .restoring)
        worker.generation += 1
        await practice.restoration?.value
        XCTAssertEqual(practice.phase, .interrupted)
        await practice.start()
        XCTAssertEqual(practice.phase, .complete)
        XCTAssertEqual(practice.trials.count, practice.total)
    }

    func testStoppingDuringPauseKeepsTheReason() async {
        let worker = Worker()
        let practice = HomeRowPractice(session: worker.session)
        worker.duringPause = { [weak practice] in practice?.cancel(.windowChanged) }
        await practice.start()
        await practice.restoration?.value
        XCTAssertEqual(practice.interruption, .windowChanged)
    }

    func testRepeatOfHeldKeyDoesNotRecordAnotherPress() async {
        let worker = Worker()
        let practice = HomeRowPractice(session: worker.session)
        await practice.start()
        practice.receive("j", down: true, time: 0)
        practice.receive("j", down: true, time: 0.44, repeating: true)
        XCTAssertEqual(practice.phase, .typing)
        XCTAssertEqual(practice.current.count, 1)
        XCTAssertFalse(practice.retry)
        practice.receive("e", down: true, time: 0.45, repeating: true)
        // A repeat whose press was never seen is ignored, not fatal.
        XCTAssertEqual(practice.phase, .typing)
        XCTAssertEqual(practice.current.count, 1)
        XCTAssertNil(practice.slip)
        XCTAssertEqual(worker.resumes, 0)
    }

    func testTrialRejectsInvalidTimingAndUnbalancedInput() {
        var trial = HomeRowTrial(.jet)
        XCTAssertFalse(trial.accept("j", down: true, time: .nan))
        XCTAssertFalse(trial.accept("j", down: false, time: 1))
        XCTAssertTrue(trial.accept("j", down: true, time: 1))
        XCTAssertFalse(trial.accept("j", down: true, time: 1.01))
        XCTAssertFalse(trial.accept("j", down: false, time: 0.9))
        XCTAssertFalse(trial.accept("j", down: false, time: 6))
        XCTAssertFalse(trial.complete)
    }

    func testCapitalMustEndBeforeTheNextLetter() {
        var trial = HomeRowTrial(.mixed)
        XCTAssertTrue(trial.accept("i", down: true, time: 0))
        XCTAssertTrue(trial.accept("i", down: false, time: 0.1))
        XCTAssertTrue(trial.accept("a", down: true, time: 0.3))
        XCTAssertTrue(trial.accept("p", down: true, time: 0.35))
        XCTAssertFalse(trial.accept("h", down: true, time: 0.4))
    }

    func testSeparateTapsCannotCompleteCopyTrial() {
        var trial = HomeRowTrial(.copy)
        for (index, key) in ["j", "c"].enumerated() {
            let time = Double(index)
            guard trial.accept(key, down: true, time: time),
                  trial.accept(key, down: false, time: time + 0.04)
            else { break }
        }
        XCTAssertFalse(trial.complete)
    }

    func testGoalCannotTradeAwayShortcutAccuracy() {
        let base = HomeRowScore(accidents: 2, delay: 40)
        let regression = HomeRowScore(missed: 1, delay: 10)
        for goal in HomeRowGoal.allCases {
            XCTAssertFalse(regression.improves(base, goal: goal))
        }
        XCTAssertFalse(HomeRowScore(delay: 31).improves(base, goal: .delay))
        XCTAssertTrue(HomeRowScore(delay: 30).improves(base, goal: .delay))
    }

    func testRejectsIncompatiblePacks() {
        var config = HomeRowModsConfig()
        XCTAssertTrue(HomeRowReplay.supports(config))
        config.timing.holdOffsets["j"] = 20
        XCTAssertFalse(HomeRowReplay.supports(config))
        config.timing.holdOffsets = [:]
        config.modifierAssignments["j"] = "rctl"
        XCTAssertFalse(HomeRowReplay.supports(config))
    }

    func testReplaySeparatesLetterRollFromDeliberateChords() async throws {
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        let worker = Worker()
        let practice = HomeRowPractice(session: worker.session)
        await practice.start()
        var time = 1.0
        func send(_ key: String, _ down: Bool) {
            practice.receive(key, down: down, time: time)
            time += 0.03
        }
        func tap(_ key: String) {
            send(key, true)
            send(key, false)
        }
        for exercise in HomeRowExercise.allCases + HomeRowExercise.allCases {
            XCTAssertEqual(practice.current.exercise, exercise)
            switch exercise {
            case .jet:
                // A roll releases J first, unlike the intentional J+C chord.
                send("j", true)
                send("e", true)
                send("j", false)
                send("e", false)
                tap("t")
            case .air:
                for key in exercise.keys {
                    tap(key)
                }
            case .copy, .capital:
                send(exercise.keys[0], true)
                tap(exercise.keys[1])
                send(exercise.keys[0], false)
            case .mixed:
                tap("i")
                time += 0.25
                send("a", true)
                tap("p")
                send("a", false)
                for key in ["h", "o", "n", "e"] {
                    tap(key)
                }
            }
            time += 0.5
        }
        await practice.restoration?.value
        XCTAssertEqual(practice.phase, .complete)
        XCTAssertEqual(worker.resumes, 1)
        let config = HomeRowModsConfig()
        let (base, alternative) = try await HomeRowReplay.compare(
            config, trials: practice.trials, goal: .accidents, simulator: simulator
        )
        XCTAssertEqual(base.config, config)
        XCTAssertEqual(base.score.accidents, 2)
        XCTAssertEqual(base.score.missed, 0)
        XCTAssertEqual(base.score.capitals, 0)
        let best = try XCTUnwrap(alternative)
        XCTAssertEqual(best.config.oppositeHandMode, .release)
        XCTAssertEqual(best.score.errors, 0)
    }

    func testStageLightsTheNextKeyAndMarksFinishedOnes() throws {
        func code(_ key: String) throws -> UInt16 {
            try XCTUnwrap(LogicalKeymap.keyCode(forQwertyLabel: key))
        }
        let keys = HomeRowPracticeStage.highlights(.exercise(.copy, count: 1, held: ["j"]))
        XCTAssertEqual(Set(keys.keys), try [code("j"), code("c")])
        XCTAssertEqual(try keys[code("j")]?.role, .done)
        XCTAssertEqual(try keys[code("c")]?.role, .next)
        XCTAssertNil(try HomeRowPracticeStage.highlights(.exercise(.jet, count: 0, held: []))[code("j")]?.note)
        XCTAssertTrue(HomeRowPracticeStage.highlights(.resting).isEmpty)
        XCTAssertEqual(HomeRowPracticeStage.highlights(.homeRow).count, 8)

        // Holding A past the P asks for it to come up before the next letter.
        let hold = HomeRowPracticeStage.highlights(.exercise(.mixed, count: 3, held: ["a"]))
        let tap = HomeRowPracticeStage.highlights(.exercise(.mixed, count: 1, held: []))
        XCTAssertNotEqual(try hold[code("a")]?.note, try tap[code("a")]?.note)
    }

    func testStageStartsLitWithoutTheReveal() {
        let entrance = KeyboardStageEntranceController(settled: true)
        entrance.firstVisibleFramePresented(at: 1, reduceMotion: false)
        XCTAssertFalse(entrance.presentation.hasPendingWork)
        XCTAssertEqual(entrance.presentation.phase, .settled)
    }

    func testStagePressesTheKeysThatAreDown() throws {
        let down = HomeRowPracticeStage.interaction(.exercise(.copy, count: 1, held: ["j"]))
        XCTAssertEqual(down.heldKeyCodes, try [XCTUnwrap(LogicalKeymap.keyCode(forQwertyLabel: "j"))])
        XCTAssertTrue(HomeRowPracticeStage.interaction(.homeRow).heldKeyCodes.isEmpty)
    }

    func testEveryKeyBelongsToExactlyOnePieceOfTheWord() {
        for exercise in HomeRowExercise.allCases {
            XCTAssertEqual(HomeRowGuidance.pieces(exercise).flatMap { Array($0.keys) }, Array(exercise.keys.indices))
        }
    }

    func testOutcomeMentionsOnlyWhatChanges() {
        let now = HomeRowScore(accidents: 0, missed: 2, capitals: 2, delay: 84)
        let lines = HomeRowGuidance.outcome(now, .init(accidents: 0, missed: 0, capitals: 0, delay: 96)).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("6") && lines[0].contains("2"))
        XCTAssertTrue(lines[1].contains("12"))
        XCTAssertEqual(HomeRowGuidance.outcome(now, .init(accidents: 0, missed: 2, capitals: 2, delay: 60)).split(separator: "\n").count, 1)
        XCTAssertFalse(HomeRowGuidance.outcome(now, nil).isEmpty)
    }
}
