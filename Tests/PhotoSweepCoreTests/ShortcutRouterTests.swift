@testable import PhotoSweepCore
import XCTest

final class ShortcutRouterTests: XCTestCase {
    func testLeftHandHomeRowCullingAndAliases() {
        let rawCtx = ShortcutContext(isLoupe: true, category: .rawPlusJpeg)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "f", modifiers: [], context: rawCtx), .setDecision(.keep))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "p", modifiers: [], context: rawCtx), .setDecision(.keep))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "d", modifiers: [], context: rawCtx), .setDecision(.stripRaw))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "s", modifiers: [], context: rawCtx), .setDecision(.stageAlbum))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "x", modifiers: [], context: rawCtx), .setDecision(.delete))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyDelete, characters: nil, modifiers: [], context: rawCtx), .setDecision(.delete))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "e", modifiers: [], context: rawCtx), .setDecision(.undecided))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "u", modifiers: [], context: rawCtx), .setDecision(.undecided))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "z", modifiers: [], context: rawCtx), .undo)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "v", modifiers: [], context: rawCtx), .toggleZoom)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "g", modifiers: [], context: rawCtx), .toggleViewMode)
    }

    func testCategoryAwareDAndBurstActions() {
        let photoCtx = ShortcutContext(isLoupe: false, category: .largePhotos)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "d", modifiers: [], context: photoCtx), .setDecision(.downscale))

        let vidCtx = ShortcutContext(isLoupe: true, category: .hugeVideos)
        XCTAssertNil(ShortcutRouter.resolve(keyCode: 0, characters: "d", modifiers: [], context: vidCtx))
        XCTAssertNil(ShortcutRouter.primaryKeyLabel(for: .hugeVideos))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "h", modifiers: [], context: vidCtx), .setDecision(.transcodeVideo))
        XCTAssertNil(ShortcutRouter.resolve(keyCode: 0, characters: "h", modifiers: [], context: photoCtx))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "x", modifiers: [], context: vidCtx), .setDecision(.delete))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "r", modifiers: [], context: vidCtx), .setDecision(.archiveAndDelete))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "r", modifiers: [], context: photoCtx), .setDecision(.archiveAndDelete))

        let burstGrid = ShortcutContext(isLoupe: false, category: .bursts)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "d", modifiers: [], context: burstGrid), .setDecision(.keepBestDeleteRest))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "w", modifiers: [], context: burstGrid), .setDecision(.keepBestDeleteRest))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "r", modifiers: [], context: burstGrid), .setDecision(.archiveAndDelete))

        let burstLoupe = ShortcutContext(isLoupe: true, category: .bursts)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "d", modifiers: [], context: burstLoupe), .setDecision(.keepBestDeleteRest))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "w", modifiers: [], context: burstLoupe), .setDecision(.keepBestDeleteRest))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "t", modifiers: [], context: burstLoupe), .toggleBurstKeeper)
    }

    func testContextSmartSpace() {
        let gridCtx = ShortcutContext(isLoupe: false, category: .hugeVideos)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keySpace, characters: " ", modifiers: [], context: gridCtx), .toggleViewMode)

        let vidLoupe = ShortcutContext(isLoupe: true, category: .hugeVideos)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keySpace, characters: " ", modifiers: [], context: vidLoupe), .toggleVideoPlayback)

        let rawLoupe = ShortcutContext(isLoupe: true, category: .rawPlusJpeg)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keySpace, characters: " ", modifiers: [], context: rawLoupe), .toggleZoom)
    }

    func testNavigationAndBuckets() {
        let ctx = ShortcutContext(isLoupe: true, category: .bursts)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyLeft, characters: nil, modifiers: [], context: ctx), .navigate(-1))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyRight, characters: nil, modifiers: [], context: ctx), .navigate(1))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "k", modifiers: [], context: ctx), .navigate(-1))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "j", modifiers: [], context: ctx), .navigate(1))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "n", modifiers: [], context: ctx), .jumpNextUndecided)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyRight, characters: nil, modifiers: .shift, context: ctx), .jumpNextUndecided)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "[", modifiers: [], context: ctx), .navigateBurstGroup(-1))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "]", modifiers: [], context: ctx), .navigateBurstGroup(1))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyLeft, characters: nil, modifiers: .option, context: ctx), .navigateBurstGroup(-1))

        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "1", modifiers: [], context: ctx), .selectCategory(.rawPlusJpeg))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "2", modifiers: [], context: ctx), .selectCategory(.hugeVideos))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "3", modifiers: [], context: ctx), .selectCategory(.largePhotos))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "4", modifiers: [], context: ctx), .selectCategory(.bursts))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "5", modifiers: [], context: ctx), .selectCategory(.standaloneRaw))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "/", modifiers: [], context: ctx), .focusSearch)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "i", modifiers: [], context: ctx), .toggleInspector)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: 0, characters: "?", modifiers: .shift, context: ctx), .toggleShortcutsHelp)
    }

    func testTextEditingAndModalGuardsAllowEscapeAndChords() {
        let typing = ShortcutContext(isLoupe: false, category: .rawPlusJpeg, isModalOpen: false, isEditingText: true)
        XCTAssertNil(ShortcutRouter.resolve(keyCode: 0, characters: "d", modifiers: [], context: typing))
        XCTAssertNil(ShortcutRouter.resolve(keyCode: 0, characters: "x", modifiers: [], context: typing))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyEscape, characters: nil, modifiers: [], context: typing), .escape)
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyReturn, characters: nil, modifiers: .command, context: typing), .openApplySheet)

        let modal = ShortcutContext(isLoupe: true, category: .rawPlusJpeg, isModalOpen: true, isEditingText: false)
        XCTAssertNil(ShortcutRouter.resolve(keyCode: 0, characters: "f", modifiers: [], context: modal))
        XCTAssertNil(ShortcutRouter.resolve(keyCode: 0, characters: "z", modifiers: .command, context: modal))
        XCTAssertEqual(ShortcutRouter.resolve(keyCode: ShortcutRouter.keyEscape, characters: nil, modifiers: [], context: modal), .escape)
    }
}
