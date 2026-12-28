@testable import KeyPathAppKit
import XCTest

@MainActor
final class KeyPathTourStyleTests: XCTestCase {
    func testTourStyleDoesNotOverwriteAnExistingChoiceOnReplay() throws {
        let name = "KeyPathTourStyleTests.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let key = "overlayColorwayId"
        let options = GMKColorway.picker.filter { $0.atlas != nil }
        XCTAssertEqual(options.count, 20)
        var tour = TourStyle(defaults: store)
        XCTAssertEqual(tour.selection, "olivia-light")
        XCTAssertNil(store.string(forKey: key))
        tour.commit(to: store)
        XCTAssertEqual(store.string(forKey: key), "olivia-light")
        for style in GMKColorway.all {
            tour = TourStyle(defaults: store)
            tour.selection = style.id
            tour.commit(to: store)
            XCTAssertEqual(store.string(forKey: key), style.id)
            XCTAssertEqual(TourStyle(defaults: store).selection, style.id)
        }
        store.set("future-style", forKey: key)
        tour = TourStyle(defaults: store)
        tour.commit(to: store)
        XCTAssertEqual(store.string(forKey: key), "future-style")
    }

    func testAllAtlasTilesAndPracticeControls() {
        for style in GMKColorway.picker where style.atlas != nil {
            XCTAssertNotNil(KeyPathAppKitResources.url(forResource: "tour-" + style.id, withExtension: "png"), style.name)
        }
        var exercise = TourExercise()
        exercise.tap(0)
        XCTAssertEqual(exercise.status, "h")
        exercise.arrows = true
        for key in [3, 3, 2] {
            exercise.tap(key)
        }
        XCTAssertTrue(exercise.won)
        let coordinator = FirstSuccessOnboardingActionCoordinator()
        coordinator.installingNavigation = true
        XCTAssertFalse(coordinator.canDismiss)
        coordinator.installingNavigation = false
        XCTAssertTrue(coordinator.canDismiss)
    }

    func testTourMusicKeepsMuteAcrossTracksAndReopening() throws {
        let name = "KeyPathTourMusic.\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let music = TourMusic(defaults: store)
        XCTAssertFalse(music.muted)
        music.toggle()
        for index in TourMusic.titles.indices {
            music.choose(index)
            XCTAssertFalse(music.failed)
            XCTAssertEqual(music.selected, index)
            XCTAssertTrue(music.muted)
        }
        let reopened = TourMusic(defaults: store)
        XCTAssertTrue(reopened.muted)
        XCTAssertEqual(reopened.selected, 3)
    }

    func testTourUsesHeightOnAirAndFitsShorterDisplays() {
        XCTAssertEqual(FirstSuccessOnboardingWindowController.presentationSize(available: NSSize(width: 1470, height: 900)),
                       NSSize(width: 1080, height: 832))
        let compact = NSSize(width: 1024, height: 710)
        XCTAssertEqual(FirstSuccessOnboardingWindowController.presentationSize(available: compact), compact)
    }

    func testOnlyConfirmedNavigationShowsActive() {
        XCTAssertEqual(TourNavigationState.afterInstall(.applied), .active)
        XCTAssertEqual(TourNavigationState.afterInstall(.pending), .saved)
        XCTAssertEqual(TourNavigationState.afterInstall(.failed), .saved)
        XCTAssertEqual(TourNavigationState.afterInstall(.rejected), .saved)
        XCTAssertEqual(TourNavigationState.afterInstall(nil), .saved)
    }

    func testLessonMotionFollowsSuccessfulNavigation() {
        let session = FirstSuccessOnboardingSession()
        XCTAssertTrue(session.moveForward())
        XCTAssertFalse(session.movingBack)
        XCTAssertTrue(session.moveBack())
        XCTAssertTrue(session.movingBack)
        XCTAssertFalse(session.moveBack())
        XCTAssertTrue(session.moveForward())
        XCTAssertFalse(session.movingBack)
    }

    func testNavigationCannotConfirmRemaps() {
        let session = FirstSuccessOnboardingSession()
        XCTAssertFalse(session.canAdvanceWithoutInstalling)
        session.capsLockPhase = .applying
        XCTAssertFalse(session.canAdvanceWithoutInstalling)
        session.capsLockPhase = .installed
        XCTAssertTrue(session.canAdvanceWithoutInstalling)
        session.step = .hyper
        XCTAssertFalse(session.canAdvanceWithoutInstalling)
        session.hyperPhase = .blocked
        XCTAssertTrue(session.canAdvanceWithoutInstalling)
        session.step = .launcher
        XCTAssertTrue(session.canAdvanceWithoutInstalling)
        session.hyperPhase = .installed
        XCTAssertFalse(session.canAdvanceWithoutInstalling)
        session.launcherPhase = .installed
        XCTAssertTrue(session.canAdvanceWithoutInstalling)
        session.step = .rules
        XCTAssertTrue(session.canAdvanceWithoutInstalling)
    }
}
