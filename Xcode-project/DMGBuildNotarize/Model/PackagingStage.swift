import Foundation

enum PackagingStage: String, CaseIterable, Identifiable {
    case validateApp
    case validateNotaryProfile
    /// Builds the DMG with the built-in Swift port of appdmg.
    case buildDMG
    case signDMG
    case notarize
    case staple
    case verify

    var id: String { rawValue }

    var title: String {
        switch self {
        case .validateApp: return String(localized: "Validate app")
        case .validateNotaryProfile: return String(localized: "Validate notary profile")
        case .buildDMG: return String(localized: "Build DMG")
        case .signDMG: return String(localized: "Sign DMG")
        case .notarize: return String(localized: "Notarize")
        case .staple: return String(localized: "Staple ticket")
        case .verify: return String(localized: "Verify")
        }
    }
}

enum StageState: Equatable {
    case pending
    case running
    case succeeded
    case failed(String)
}

struct StageProgress: Identifiable, Equatable {
    let stage: PackagingStage
    var state: StageState

    var id: PackagingStage { stage }
}
