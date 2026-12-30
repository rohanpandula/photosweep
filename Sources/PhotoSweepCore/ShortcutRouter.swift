import Foundation

public struct ShortcutModifiers: OptionSet, Sendable, Equatable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let command = ShortcutModifiers(rawValue: 1 << 0)
    public static let option  = ShortcutModifiers(rawValue: 1 << 1)
    public static let control = ShortcutModifiers(rawValue: 1 << 2)
    public static let shift   = ShortcutModifiers(rawValue: 1 << 3)
}

public struct ShortcutContext: Sendable, Equatable {
    public let isLoupe: Bool
    public let category: CleanupCategory
    public let isModalOpen: Bool
    public let isEditingText: Bool
    public let hasMultiSelection: Bool

    public init(
        isLoupe: Bool,
        category: CleanupCategory,
        isModalOpen: Bool = false,
        isEditingText: Bool = false,
        hasMultiSelection: Bool = false
    ) {
        self.isLoupe = isLoupe
        self.category = category
        self.isModalOpen = isModalOpen
        self.isEditingText = isEditingText
        self.hasMultiSelection = hasMultiSelection
    }
}

public enum ShortcutAction: Sendable, Equatable {
    case navigate(Int)
    case navigateBurstGroup(Int)
    case jumpNextUndecided
    case setDecision(CullDecision)
    case toggleBurstKeeper
    case undo
    case toggleViewMode
    case toggleVideoPlayback
    case toggleZoom
    case selectCategory(CleanupCategory)
    case focusSearch
    case escape
    case toggleInspector
    case openApplySheet
    case toggleShortcutsHelp
    case selectAll
}

/// Pure, ergonomic keyboard router designed around zero wrist travel:
/// - Left hand home row: F (Keep), D (Primary Clean), S (Stage), X (Delete), E (Clear), Z (Undo), W (Burst Pick+Del), V (Zoom), G (Grid/Loupe)
/// - Right hand navigation: Arrows / J K (prev/next), [ ] (prev/next burst group), N (next undecided), Space (context-smart preview/play/zoom)
/// - Global: 1–5 (buckets), / (search), I (inspector), ⌘↩ (apply), Esc (blur/close/back), ? (keymap sheet)
public enum ShortcutRouter {
    // macOS virtual keyCodes
    public static let keyLeft: UInt16 = 123
    public static let keyRight: UInt16 = 124
    public static let keyDown: UInt16 = 125
    public static let keyUp: UInt16 = 126
    public static let keyReturn: UInt16 = 36
    public static let keySpace: UInt16 = 49
    public static let keyDelete: UInt16 = 51
    public static let keyEscape: UInt16 = 53

    public static func resolve(
        keyCode: UInt16,
        characters: String?,
        modifiers: ShortcutModifiers,
        context: ShortcutContext
    ) -> ShortcutAction? {
        // Escape always works first: blur text -> close sheet -> clear multi-selection -> exit Loupe to Grid
        if keyCode == keyEscape {
            if context.isEditingText || context.isModalOpen || context.hasMultiSelection {
                return .escape
            }
            return context.isLoupe ? .toggleViewMode : nil
        }

        let cmd = modifiers.contains(.command)
        let opt = modifiers.contains(.option)
        let ctrl = modifiers.contains(.control)
        let shift = modifiers.contains(.shift)
        let lower = characters?.lowercased()

        // Command chords (work unless editing text, except Cmd+Z / Cmd+F / Cmd+Return)
        if cmd && !ctrl && !opt {
            if lower == "z" && !shift && !context.isEditingText && !context.isModalOpen {
                return .undo
            }
            if lower == "f" && !context.isModalOpen {
                return .focusSearch
            }
            if keyCode == keyReturn && !context.isModalOpen {
                return .openApplySheet
            }
            if lower == "i" && !context.isModalOpen {
                return .toggleInspector
            }
            if lower == "a" && !shift && !context.isEditingText && !context.isModalOpen && !context.isLoupe {
                return .selectAll
            }
            if !context.isModalOpen, let cat = categoryForDigit(lower) {
                return .selectCategory(cat)
            }
            return nil
        }

        // Ignore single-key shortcuts while typing or inside a modal sheet
        guard !context.isEditingText, !context.isModalOpen, !cmd, !ctrl else {
            return nil
        }

        // Option+Arrow: jump between burst groups (or items in other categories)
        if opt {
            if keyCode == keyLeft { return .navigateBurstGroup(-1) }
            if keyCode == keyRight { return .navigateBurstGroup(1) }
            return nil
        }

        // Shift+Right or '?'
        if shift {
            if keyCode == keyRight { return .jumpNextUndecided }
            if characters == "?" { return .toggleShortcutsHelp }
            return nil
        }

        // Special non-character keys
        switch keyCode {
        case keyLeft:
            return .navigate(-1)
        case keyRight:
            return .navigate(1)
        case keyDelete:
            return .setDecision(.delete)
        case keyReturn:
            return .toggleViewMode
        case keySpace:
            if !context.isLoupe {
                return .toggleViewMode
            }
            if context.category == .hugeVideos {
                return .toggleVideoPlayback
            }
            return .toggleZoom
        default:
            break
        }

        guard let ch = lower else { return nil }

        // Number keys 1–5 switch criteria buckets instantly
        if let cat = categoryForDigit(ch) {
            return .selectCategory(cat)
        }

        switch ch {
        // Left-hand home row culling (zero hand travel)
        case "f", "p":
            return .setDecision(.keep)
        case "d":
            return primaryAction(for: context)
        case "h":
            return context.category == .hugeVideos ? .setDecision(.transcodeVideo) : nil
        case "s":
            return .setDecision(.stageAlbum)
        case "x":
            return .setDecision(.delete)
        case "r":
            return .setDecision(.archiveAndDelete)
        case "e", "u":
            return .setDecision(.undecided)
        case "z":
            return .undo
        case "w":
            return context.category == .bursts ? .setDecision(.keepBestDeleteRest) : nil
        case "t":
            return (context.category == .bursts && context.isLoupe) ? .toggleBurstKeeper : nil
        case "v":
            return .toggleZoom
        case "g":
            return .toggleViewMode

        // Right-hand Vim navigation & jumps
        case "j":
            return .navigate(1)
        case "k":
            return .navigate(-1)
        case "n":
            return .jumpNextUndecided
        case "[":
            return .navigateBurstGroup(-1)
        case "]":
            return .navigateBurstGroup(1)

        // Global utility keys
        case "/":
            return .focusSearch
        case "i":
            return .toggleInspector
        case "?":
            return .toggleShortcutsHelp
        default:
            return nil
        }
    }

    public static func primaryAction(for context: ShortcutContext) -> ShortcutAction? {
        switch context.category {
        case .rawPlusJpeg:
            return .setDecision(.stripRaw)
        case .largePhotos, .standaloneRaw:
            return .setDecision(.downscale)
        case .hugeVideos:
            return nil
        case .bursts:
            return .setDecision(.keepBestDeleteRest)
        }
    }

    public static func primaryKeyLabel(for category: CleanupCategory) -> String? {
        switch category {
        case .rawPlusJpeg: return "Strip RAW"
        case .largePhotos: return "Downscale"
        case .standaloneRaw: return "Convert"
        case .hugeVideos: return nil
        case .bursts: return "Keep Best"
        }
    }

    private static func categoryForDigit(_ ch: String?) -> CleanupCategory? {
        switch ch {
        case "1": return .rawPlusJpeg
        case "2": return .hugeVideos
        case "3": return .largePhotos
        case "4": return .bursts
        case "5": return .standaloneRaw
        default: return nil
        }
    }
}
