import Foundation

func require(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAILED: \(message)\n", stderr)
        exit(1)
    }
}

let fm = FileManager.default
let testRoot = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: testRoot) }

func createBundle(_ url: URL, _ plist: [String: Any]) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    try data.write(to: url.appendingPathComponent("Info.plist"))
}

print("Running SideStore Watch Bundle Graph & Signing Validator test suite...")

// --- Test 1: Phone-only IPA ---
let phoneOnly = testRoot.appendingPathComponent("PhoneOnly.app")
try createBundle(phoneOnly, ["CFBundleIdentifier": "org.demo.phone"])
let phoneOnlyPlan = try WatchBundleGraphValidator.plan(iphoneApp: phoneOnly, finalPhoneID: "org.demo.phone.TEAM")
require(phoneOnlyPlan.isEmpty, "Phone-only plan should have 0 watch/extension entries")
print("PASS: Phone-only IPA validation")

// --- Test 2: Modern Watch Companion ---
let phoneWithWatch = testRoot.appendingPathComponent("PhoneWithWatch.app")
try createBundle(phoneWithWatch, ["CFBundleIdentifier": "org.demo.app"])
let modernWatch = phoneWithWatch.appendingPathComponent("Watch/WatchApp.app")
try createBundle(modernWatch, [
    "CFBundleIdentifier": "org.demo.app.watch",
    "WKCompanionAppBundleIdentifier": "org.demo.app"
])
let modernPlan = try WatchBundleGraphValidator.plan(iphoneApp: phoneWithWatch, finalPhoneID: "org.demo.app.TEAMID")
require(modernPlan.count == 1, "Expected exactly 1 entry for modern watch")
require(modernPlan[0].kind == .watchApp, "Expected entry kind to be .watchApp")
require(modernPlan[0].targetID == "org.demo.app.TEAMID.watch", "Target ID mismatch for watch")
require(modernPlan[0].companionID == "org.demo.app.TEAMID", "Companion ID mismatch for watch")
print("PASS: Modern Watch companion planning")

// --- Test 3: Watch Extension / Widget hierarchy ---
let watchWidget = modernWatch.appendingPathComponent("PlugIns/Widget.appex")
try createBundle(watchWidget, [
    "CFBundleIdentifier": "org.demo.app.watch.widget",
    "NSExtension": [
        "NSExtensionAttributes": [
            "WKAppBundleIdentifier": "org.demo.app.watch"
        ]
    ]
])
let hierarchicalPlan = try WatchBundleGraphValidator.plan(iphoneApp: phoneWithWatch, finalPhoneID: "org.demo.app.TEAMID")
require(hierarchicalPlan.count == 2, "Expected 2 entries: Watch app and Watch widget")
require(hierarchicalPlan[1].kind == .watchAppExtension, "Expected .watchAppExtension kind")
require(hierarchicalPlan[1].targetID == "org.demo.app.TEAMID.watch.widget", "Target ID mismatch for widget")
require(hierarchicalPlan[1].watchAppID == "org.demo.app.TEAMID.watch", "Watch app ID mismatch for widget")
print("PASS: Hierarchical Watch extension planning")

// --- Test 4: Duplicate target bundle ID collision detection ---
let phoneWidget = phoneWithWatch.appendingPathComponent("PlugIns/DuplicateWidget.appex")
try createBundle(phoneWidget, [
    "CFBundleIdentifier": "org.demo.app.watch"
])
do {
    _ = try WatchBundleGraphValidator.plan(iphoneApp: phoneWithWatch, finalPhoneID: "org.demo.app.TEAMID")
    fatalError("Expected duplicate bundle ID failure")
} catch WatchBundleGraphValidator.Failure.duplicate {
    print("PASS: Duplicate bundle ID collision correctly rejected")
}
try fm.removeItem(at: phoneWidget)

// --- Test 5: Invalid companion reference detection ---
let brokenWatch = testRoot.appendingPathComponent("BrokenWatch.app")
try createBundle(brokenWatch, ["CFBundleIdentifier": "org.demo.broken"])
let invalidCompanion = brokenWatch.appendingPathComponent("Watch/Broken.app")
try createBundle(invalidCompanion, [
    "CFBundleIdentifier": "org.demo.broken.watch",
    "WKCompanionAppBundleIdentifier": "org.other.app"
])
do {
    _ = try WatchBundleGraphValidator.plan(iphoneApp: brokenWatch, finalPhoneID: "org.demo.broken.TEAMID")
    fatalError("Expected invalid reference failure")
} catch WatchBundleGraphValidator.Failure.invalidReference {
    print("PASS: Invalid WKCompanionAppBundleIdentifier reference rejected")
}

// --- Test 6: Invalid prefix detection ---
try createBundle(invalidCompanion, [
    "CFBundleIdentifier": "completely.unrelated.watch",
    "WKCompanionAppBundleIdentifier": "org.demo.broken"
])
do {
    _ = try WatchBundleGraphValidator.plan(iphoneApp: brokenWatch, finalPhoneID: "org.demo.broken.TEAMID")
    fatalError("Expected invalid prefix failure")
} catch WatchBundleGraphValidator.Failure.invalidPrefix {
    print("PASS: Non-prefix bundle ID correctly rejected")
}

// --- Test 7: HealthKit authorization policies ---
require(!WatchBundleGraphValidator.healthKitMissing(requested: true, granted: true), "HealthKit authorized")
require(WatchBundleGraphValidator.healthKitMissing(requested: true, granted: nil), "HealthKit requested but ungranted")
require(WatchBundleGraphValidator.healthKitMissing(requested: true, granted: false), "HealthKit requested but explicitly denied")
require(!WatchBundleGraphValidator.healthKitMissing(requested: false, granted: nil), "HealthKit unrequested")
print("PASS: HealthKit capability policy checks")

// --- Test 8: Inside-out signing order ---
let unsorted = [
    hierarchicalPlan[0], // watchApp
    hierarchicalPlan[1]  // watchAppExtension
]
let sorted = WatchBundleGraphValidator.insideOutSigningOrder(entries: unsorted)
require(sorted[0].kind == .watchAppExtension, "Watch extensions must be signed before Watch apps")
require(sorted[1].kind == .watchApp, "Watch app must follow its extensions")
print("PASS: Inside-out signing order verification")

// --- Test 9: Realistic STRAP Elite Bundle Graph Validation ---
let strapApp = testRoot.appendingPathComponent("Strap.app")
try createBundle(strapApp, ["CFBundleIdentifier": "com.ribhupanwar.strap"])

let strapWatchApp = strapApp.appendingPathComponent("Watch/StrapWatch.app")
let strapWatchOriginalPlist: [String: Any] = [
    "CFBundleIdentifier": "com.ribhupanwar.strap.watchkitapp",
    "WKCompanionAppBundleIdentifier": "com.ribhupanwar.strap",
    "NSHealthShareUsageDescription": "Strap displays heart rate and active energy during your Watch run.",
    "NSHealthUpdateUsageDescription": "Strap saves your running workouts to Apple Health.",
    "NSLocationWhenInUseUsageDescription": "Strap records your distance, pace and route using Watch GPS."
]
try createBundle(strapWatchApp, strapWatchOriginalPlist)

let strapWidget = strapApp.appendingPathComponent("PlugIns/StrapWorkoutWidget.appex")
try createBundle(strapWidget, [
    "CFBundleIdentifier": "com.ribhupanwar.strap.workoutwidget",
    "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]
])

let teamRewrittenID = "com.ribhupanwar.strap.2JV7KUCG7E"
let strapPlan = try WatchBundleGraphValidator.plan(iphoneApp: strapApp, finalPhoneID: teamRewrittenID)

require(strapPlan.count == 2, "Expected 2 companion/extension entries in STRAP Elite bundle graph")
let plannedWatch = strapPlan.first(where: { $0.kind == .watchApp })!
let plannedWidget = strapPlan.first(where: { $0.kind == .iOSAppExtension })!

require(plannedWatch.targetID == "com.ribhupanwar.strap.2JV7KUCG7E.watchkitapp",
        "Target watch ID must match verified log format com.ribhupanwar.strap.2JV7KUCG7E.watchkitapp")
require(plannedWidget.targetID == "com.ribhupanwar.strap.2JV7KUCG7E.workoutwidget",
        "Target widget ID must match verified log format com.ribhupanwar.strap.2JV7KUCG7E.workoutwidget")

// Verify Info.plist rewriting for STRAP Elite Watch companion
let rewrittenWatchPlist = try WatchBundleGraphValidator.rewrittenInfo(strapWatchOriginalPlist,
                                                                      entry: plannedWatch,
                                                                      profileBundleID: plannedWatch.targetID)
require(rewrittenWatchPlist["CFBundleIdentifier"] as? String == "com.ribhupanwar.strap.2JV7KUCG7E.watchkitapp",
        "Rewritten CFBundleIdentifier must match target")
require(rewrittenWatchPlist["WKCompanionAppBundleIdentifier"] as? String == teamRewrittenID,
        "Rewritten WKCompanionAppBundleIdentifier must match rewritten iPhone bundle ID")
require(rewrittenWatchPlist["NSHealthShareUsageDescription"] as? String == strapWatchOriginalPlist["NSHealthShareUsageDescription"] as? String,
        "Health usage description must be preserved")
require(rewrittenWatchPlist["NSLocationWhenInUseUsageDescription"] as? String == strapWatchOriginalPlist["NSLocationWhenInUseUsageDescription"] as? String,
        "Location usage description must be preserved")

print("PASS: STRAP Elite bundle graph and Info.plist transformation")

// --- Test 10: Signature & Profile Verification on disk ---
// Initially without _CodeSignature and mobileprovision, verification fails closed:
do {
    try WatchBundleGraphValidator.verifySignedBundle(bundleURL: strapWatchApp,
                                                     expectedBundleID: plannedWatch.targetID,
                                                     expectedCompanionID: teamRewrittenID)
    fatalError("Verification must fail when signature is absent")
} catch WatchBundleGraphValidator.Failure.missingCodeSignature {
    print("PASS: Verification fails closed when _CodeSignature is missing")
}

// Emulate valid code signature and provisioning profile
let sigDir = strapWatchApp.appendingPathComponent("_CodeSignature")
try fm.createDirectory(at: sigDir, withIntermediateDirectories: true)
try Data("mock-code-resources".utf8).write(to: sigDir.appendingPathComponent("CodeResources"))

do {
    try WatchBundleGraphValidator.verifySignedBundle(bundleURL: strapWatchApp,
                                                     expectedBundleID: plannedWatch.targetID,
                                                     expectedCompanionID: teamRewrittenID)
    fatalError("Verification must fail when mobileprovision is absent")
} catch WatchBundleGraphValidator.Failure.missingProvisioningProfile {
    print("PASS: Verification fails closed when embedded.mobileprovision is missing")
}

try Data("mock-provisioning-profile".utf8).write(to: strapWatchApp.appendingPathComponent("embedded.mobileprovision"))
// Update plist on disk to rewritten version
let updatedData = try PropertyListSerialization.data(fromPropertyList: rewrittenWatchPlist, format: .binary, options: 0)
try updatedData.write(to: strapWatchApp.appendingPathComponent("Info.plist"))

// Now verification must succeed!
try WatchBundleGraphValidator.verifySignedBundle(bundleURL: strapWatchApp,
                                                 expectedBundleID: plannedWatch.targetID,
                                                 expectedCompanionID: teamRewrittenID)
print("PASS: Complete bundle signature & profile verification succeeds on valid bundle")

print("\nALL 10 TEST SUITES PASSED! Bundle-graph validator and signing pipeline verified.")
