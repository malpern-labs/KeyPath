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
                keysUp: { self.keysUp }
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
        await practice.restoration?.value
        XCTAssertEqual(practice.phase, .interrupted)
        XCTAssertEqual(worker.resumes, 1)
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
}
