import Foundation

/// The archive configuration grants preview access; no purchase is fabricated or persisted.
enum PremiumBuildPolicy: Sendable, Equatable {
    case storeKit
    case testFlight
    case selfSigned

    #if SELF_SIGNED_FULL_ACCESS
    static let current: Self = .selfSigned
    static let archiveMarker = "MTSK_SELF_SIGNED_FULL_ACCESS_V1"
    #elseif TESTFLIGHT_PRO
    static let current: Self = .testFlight
    static let archiveMarker = "MTSK_TESTFLIGHT_PRO_PREVIEW_V1"
    #else
    static let current: Self = .storeKit
    static let archiveMarker = "MTSK_STOREKIT_PURCHASE_ONLY_V1"
    #endif

    var previewEntitlements: Set<PremiumEntitlement> {
        switch self {
        case .storeKit: return []
        case .testFlight: return [.pro]
        case .selfSigned: return Set(PremiumEntitlement.allCases)
        }
    }
}

enum ProAccessSource: Equatable {
    case none
    case purchase
    case testFlight
    case selfSigned
}
