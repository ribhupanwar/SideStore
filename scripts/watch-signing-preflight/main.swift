import Foundation

func require(_ value: Bool, _ label: String) {
    precondition(value, label)
}
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? fm.removeItem(at: root) }
func write(_ url: URL, _ plist: [String: Any]) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        .write(to: url.appendingPathComponent("Info.plist"))
}
let phone = root.appendingPathComponent("Phone.app")
let watch = phone.appendingPathComponent("Watch/W.app")
let ext = watch.appendingPathComponent("PlugIns/E.appex")
let widget = phone.appendingPathComponent("PlugIns/Widget.appex")
try write(phone, ["CFBundleIdentifier": "org.demo.phone"])
require(try WatchSigningPreflight.plan(iphoneApp: phone, finalPhoneID: "org.demo.phone.TEAM").isEmpty, "phone only")
try write(watch, ["CFBundleIdentifier": "org.demo.phone.watch", "WKCompanionAppBundleIdentifier": "org.demo.phone"])
let modern = try WatchSigningPreflight.plan(iphoneApp: phone, finalPhoneID: "org.demo.phone.TEAM")
require(modern.count == 1 && modern[0].targetID == "org.demo.phone.TEAM.watch" && modern[0].companionID == "org.demo.phone.TEAM", "modern watch")
try write(ext, ["CFBundleIdentifier": "org.demo.phone.watch.extension", "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": "org.demo.phone.watch"]]])
let legacy = try WatchSigningPreflight.plan(iphoneApp: phone, finalPhoneID: "org.demo.phone.TEAM")
require(legacy.count == 2 && legacy[1].targetID == "org.demo.phone.TEAM.watch.extension" && legacy[1].watchAppID == legacy[0].targetID, "legacy extension")
try write(widget, ["CFBundleIdentifier": "org.demo.phone.watch"])
do {
    _ = try WatchSigningPreflight.plan(iphoneApp: phone, finalPhoneID: "org.demo.phone.TEAM")
    fatalError("expected duplicate")
} catch WatchSigningPreflight.Failure.duplicate { }
try fm.removeItem(at: widget)
try write(ext, ["CFBundleIdentifier": "org.demo.phone.watch.extension", "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": "wrong"]]])
do {
    _ = try WatchSigningPreflight.plan(iphoneApp: phone, finalPhoneID: "org.demo.phone.TEAM")
    fatalError("expected invalid reference")
} catch WatchSigningPreflight.Failure.invalidReference { }
try fm.removeItem(at: ext)
try write(watch, ["CFBundleIdentifier": "org.other.watch", "WKCompanionAppBundleIdentifier": "org.demo.phone"])
do {
    _ = try WatchSigningPreflight.plan(iphoneApp: phone, finalPhoneID: "org.demo.phone.TEAM")
    fatalError("expected invalid prefix")
} catch WatchSigningPreflight.Failure.invalidPrefix { }
require(!WatchSigningPreflight.healthKitMissing(requested: true, granted: true), "authorized")
require(WatchSigningPreflight.healthKitMissing(requested: true, granted: nil), "missing grant")
require(WatchSigningPreflight.healthKitMissing(requested: true, granted: false), "denied grant")
require(!WatchSigningPreflight.healthKitMissing(requested: false, granted: nil), "not requested")
print("PASS: 10 Watch graph and HealthKit policy checks")


let strapPhone = root.appendingPathComponent("Strap.app")
let strapWatch = strapPhone.appendingPathComponent("Watch/StrapWatch.app")
let originalWatch: [String: Any] = [
    "CFBundleIdentifier": "com.ribhupanwar.strap.watchkitapp",
    "WKCompanionAppBundleIdentifier": "com.ribhupanwar.strap",
    "NSHealthShareUsageDescription": "Read workout data",
    "NSHealthUpdateUsageDescription": "Save workout data"
]
try write(strapPhone, ["CFBundleIdentifier": "com.ribhupanwar.strap"])
try write(strapWatch, originalWatch)
let strapPlan = try WatchSigningPreflight.plan(iphoneApp: strapPhone, finalPhoneID: "com.ribhupanwar.strap.EXAMPLETEAM")
require(strapPlan.count == 1, "STRAP watch plan")
let entry = strapPlan[0]
let rewritten = try WatchSigningPreflight.rewrittenInfo(originalWatch, entry: entry, profileBundleID: entry.targetID)
require(rewritten["CFBundleIdentifier"] as? String == "com.ribhupanwar.strap.EXAMPLETEAM.watchkitapp", "Watch prefix correction")
require(rewritten["WKCompanionAppBundleIdentifier"] as? String == "com.ribhupanwar.strap.EXAMPLETEAM", "Companion correction")
require(rewritten["NSHealthShareUsageDescription"] as? String == originalWatch["NSHealthShareUsageDescription"] as? String, "Health usage string unchanged")
require(rewritten["NSHealthUpdateUsageDescription"] as? String == originalWatch["NSHealthUpdateUsageDescription"] as? String, "Health write usage string unchanged")
do {
    _ = try WatchSigningPreflight.rewrittenInfo(originalWatch, entry: entry, profileBundleID: "com.ribhupanwar.strap.EXAMPLETEAM")
    fatalError("Expected rejection of phone-only profile")
} catch WatchSigningPreflight.Failure.invalidReference { }
let legacyOriginal: [String: Any] = ["CFBundleIdentifier": legacy[1].originalID, "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": legacy[0].originalID, "Other": "preserve"]]]
let legacyRewritten = try WatchSigningPreflight.rewrittenInfo(legacyOriginal, entry: legacy[1], profileBundleID: legacy[1].targetID)
let attrs = (legacyRewritten["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
require(attrs?["WKAppBundleIdentifier"] as? String == legacy[0].targetID, "legacy Watch reference rewritten")
require(attrs?["Other"] as? String == "preserve", "unrelated extension key preserved")
print("PASS: profile-matched Watch plist transformations and HealthKit usage-string preservation")
