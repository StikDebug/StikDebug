import Foundation

// A profile inspection is not a code-signing trust or revocation check.
// Only report a profile match if the complete observed data supports it.
struct SigningProfileCandidate {
    let uuid: String
    let expiration: Date?
    let missingKeys: [String]
}

struct SigningStatusReport: Encodable, Sendable {
    let bundle_id: String
    let checked_at: Date
    let status: String
    let message: String
    let expires_at: Date?
    let remaining_hours: Int?
    let entitlements_ok: Bool?
    let latest_profile_expires_at: Date?
    let latest_profile_uuid: String?
    let best_profile_uuid: String?
    let missing_entitlement_keys: [String]
    let verification_scope = "installed_profiles_and_app_entitlements"

    static func failure(bundleID: String, status: String, message: String, now: Date = Date()) -> Self {
        .init(bundle_id: bundleID, checked_at: now, status: status, message: message,
              expires_at: nil, remaining_hours: nil, entitlements_ok: nil,
              latest_profile_expires_at: nil, latest_profile_uuid: nil,
              best_profile_uuid: nil, missing_entitlement_keys: [])
    }

    static func evaluate(bundleID: String, candidates: [SigningProfileCandidate], now: Date = Date()) -> Self {
        guard !candidates.isEmpty else {
            return failure(bundleID: bundleID, status: "no_matching_profile", message: "No installed profile matches the app identifier.", now: now)
        }
        // A matching profile with unknown expiry could be the newest one.
        guard candidates.allSatisfy({ $0.expiration != nil }) else {
            return failure(bundleID: bundleID, status: "check_failed", message: "A matching profile has no expiration date.", now: now)
        }
        // Match the App Expiry UI's ordering by expiration. At a tie, prefer
        // the incomplete profile for the latest-profile alarm (fail closed).
        let ordered = candidates.sorted {
            let left = $0.expiration ?? .distantPast
            let right = $1.expiration ?? .distantPast
            if left != right { return left > right }
            if $0.missingKeys.isEmpty != $1.missingKeys.isEmpty { return !$0.missingKeys.isEmpty }
            return $0.uuid < $1.uuid
        }
        let latest = ordered[0]
        let best = ordered.first { $0.missingKeys.isEmpty }
        let expiry = best?.expiration
        let hours = expiry.map { max(0, Int(floor($0.timeIntervalSince(now) / 3600))) }
        let status: String
        let message: String
        if !latest.missingKeys.isEmpty {
            status = "missing_entitlements"
            message = "The longest-dated profile lacks required app entitlements. Do not treat this renewal as verified."
        } else if let expiry, expiry > now {
            status = "profile_match"
            message = "An installed, unexpired profile matches the observed app entitlements. Certificate trust was not checked."
        } else {
            status = "expired"
            message = "No unexpired entitlement-matching profile was found."
        }
        return .init(bundle_id: bundleID, checked_at: now, status: status, message: message,
                     expires_at: expiry, remaining_hours: hours,
                     entitlements_ok: latest.missingKeys.isEmpty,
                     latest_profile_expires_at: latest.expiration, latest_profile_uuid: latest.uuid,
                     best_profile_uuid: best?.uuid, missing_entitlement_keys: latest.missingKeys)
    }

    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        return String(decoding: data, as: UTF8.self)
    }
}
