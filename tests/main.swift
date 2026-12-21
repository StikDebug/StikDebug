import Foundation

let now = Date(timeIntervalSince1970: 1_800_000_000)
let app = "com.example.monitor"
func candidate(_ id: String, hours: Int?, missing: [String] = []) -> SigningProfileCandidate {
    .init(uuid: id, expiration: hours.map { now.addingTimeInterval(Double($0) * 3600) }, missingKeys: missing)
}
func check(_ candidates: [SigningProfileCandidate]) -> SigningStatusReport {
    .evaluate(bundleID: app, candidates: candidates, now: now)
}
func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
    guard condition() else { fatalError("FAIL: \(label)") }
    print("PASS: \(label)")
}
let normal = check([candidate("new", hours: 168)])
expect(normal.status == "profile_match" && normal.entitlements_ok == true && normal.remaining_hours == 168, "matching profile")
let mismatch = check([candidate("new", hours: 168, missing: ["get-task-allow"]), candidate("old", hours: 20)])
expect(mismatch.status == "missing_entitlements" && mismatch.entitlements_ok == false && mismatch.remaining_hours == 20 && mismatch.best_profile_uuid == "old", "new profile missing entitlements, old profile retained")
let noMatch = check([candidate("new", hours: 168, missing: ["get-task-allow"])])
expect(noMatch.status == "missing_entitlements" && noMatch.expires_at == nil && noMatch.latest_profile_expires_at != nil, "no usable profile")
expect(check([candidate("old", hours: -1)]).status == "expired", "expired profile")
expect(check([candidate("old", hours: 0)]).status == "expired", "exact expiration boundary")
expect(check([]).status == "no_matching_profile", "no profile")
expect(check([candidate("unknown", hours: nil), candidate("old", hours: 48)]).status == "check_failed", "unknown expiry fails closed")
expect(check([candidate("good", hours: 168), candidate("bad", hours: 168, missing: ["test"])]).status == "missing_entitlements", "equal dates with incomplete profile fail closed")
let json = try JSONSerialization.jsonObject(with: Data(normal.json().utf8)) as! [String: Any]
expect(json["expires_at"] is String && json["entitlements_ok"] as? Bool == true && json["status"] as? String == "profile_match", "JSON contract")
let error = SigningStatusReport.failure(bundleID: app, status: "check_failed", message: "offline", now: now)
let errorJSON = try JSONSerialization.jsonObject(with: Data(error.json().utf8)) as! [String: Any]
expect(errorJSON["expires_at"] == nil && errorJSON["entitlements_ok"] == nil, "unknown result never reports valid expiry")
