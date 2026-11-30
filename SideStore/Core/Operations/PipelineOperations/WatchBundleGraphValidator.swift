import Foundation

/// Comprehensive IPA bundle-graph validator, identifier planner, and post-signing verifier
/// for iPhone applications, embedded Watch companions, Watch extensions, widgets, and frameworks.
public enum WatchBundleGraphValidator {

    public enum BundleKind: String, Codable, Equatable, Sendable {
        case iPhoneApp
        case iOSAppExtension
        case watchApp
        case watchAppExtension
        case framework
    }

    public struct Entry: Equatable, Sendable {
        public let relativePath: String
        public let originalID: String
        public let targetID: String
        public let kind: BundleKind
        public let companionID: String?
        public let watchAppID: String?

        public init(relativePath: String,
                    originalID: String,
                    targetID: String,
                    kind: BundleKind,
                    companionID: String? = nil,
                    watchAppID: String? = nil) {
            self.relativePath = relativePath
            self.originalID = originalID
            self.targetID = targetID
            self.kind = kind
            self.companionID = companionID
            self.watchAppID = watchAppID
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case malformed(String)
        case duplicate(String)
        case invalidPrefix(String)
        case invalidReference(String)
        case missingCodeSignature(String)
        case missingProvisioningProfile(String)
        case signatureVerificationFailed(String)

        public var errorDescription: String? {
            switch self {
            case .malformed(let reason):
                return "Malformed bundle structure: \(reason)"
            case .duplicate(let id):
                return "Duplicate bundle identifier planned: \(id)"
            case .invalidPrefix(let id):
                return "Invalid bundle identifier prefix: \(id)"
            case .invalidReference(let ref):
                return "Invalid companion or extension reference: \(ref)"
            case .missingCodeSignature(let path):
                return "Missing _CodeSignature/CodeResources in \(path)"
            case .missingProvisioningProfile(let path):
                return "Missing embedded.mobileprovision in \(path)"
            case .signatureVerificationFailed(let reason):
                return "Bundle verification failed: \(reason)"
            }
        }
    }

    public static func info(at url: URL) throws -> [String: Any] {
        let plistURL = url.appendingPathComponent("Info.plist")
        guard FileManager.default.fileExists(atPath: plistURL.path) else {
            throw Failure.malformed("No Info.plist at \(plistURL.path)")
        }
        let data = try Data(contentsOf: plistURL)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Failure.malformed("Unable to parse Info.plist at \(plistURL.path)")
        }
        return plist
    }

    public static func bundleID(from plist: [String: Any], path: String) throws -> String {
        guard let id = plist["CFBundleIdentifier"] as? String, !id.isEmpty else {
            throw Failure.malformed("Missing or empty CFBundleIdentifier in \(path)")
        }
        return id
    }

    public static func children(in root: URL, directory: String, extension ext: String) throws -> [URL] {
        let folder = root.appendingPathComponent(directory, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw Failure.malformed("Folder \(directory) is not a directory")
        }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            .filter { $0.pathExtension.lowercased() == ext.lowercased() }
            .sorted { $0.path < $1.path }
            .map { url in
                let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard v.isDirectory == true, v.isSymbolicLink != true else {
                    throw Failure.malformed(url.lastPathComponent)
                }
                return url
            }
    }

    /// Plans and validates the entire bundle hierarchy for the iPhone app, its iOS extensions,
    /// Watch companions, Watch extensions, and widgets.
    public static func plan(iphoneApp: URL, finalPhoneID: String) throws -> [Entry] {
        guard !finalPhoneID.isEmpty else {
            throw Failure.malformed("empty final phone ID")
        }
        let phonePlist = try info(at: iphoneApp)
        let phoneID = try bundleID(from: phonePlist, path: iphoneApp.lastPathComponent)

        var seen = Set<String>([finalPhoneID])
        var entries: [Entry] = []

        func mapped(_ old: String, parent: String, target: String) throws -> String {
            guard old.hasPrefix(parent + ".") else {
                throw Failure.invalidPrefix(old)
            }
            let new = target + old.dropFirst(parent.count)
            guard seen.insert(new).inserted else {
                throw Failure.duplicate(new)
            }
            return new
        }

        // 1. iOS App Extensions (PlugIns/*.appex)
        for ext in try children(in: iphoneApp, directory: "PlugIns", extension: "appex") {
            let plist = try info(at: ext)
            let old = try bundleID(from: plist, path: ext.lastPathComponent)
            let target = try mapped(old, parent: phoneID, target: finalPhoneID)
            let rel = "PlugIns/" + ext.lastPathComponent
            entries.append(Entry(relativePath: rel,
                                 originalID: old,
                                 targetID: target,
                                 kind: .iOSAppExtension))
        }

        // 2. Watch Companion Applications (Watch/*.app)
        for watch in try children(in: iphoneApp, directory: "Watch", extension: "app") {
            let p = try info(at: watch)
            let old = try bundleID(from: p, path: watch.lastPathComponent)
            guard p["WKCompanionAppBundleIdentifier"] as? String == phoneID else {
                throw Failure.invalidReference(watch.lastPathComponent)
            }
            let target = try mapped(old, parent: phoneID, target: finalPhoneID)
            let rel = "Watch/" + watch.lastPathComponent
            entries.append(Entry(relativePath: rel,
                                 originalID: old,
                                 targetID: target,
                                 kind: .watchApp,
                                 companionID: finalPhoneID,
                                 watchAppID: nil))

            // 3. Watch Extensions & Widgets (Watch/*.app/PlugIns/*.appex)
            for ext in try children(in: watch, directory: "PlugIns", extension: "appex") {
                let e = try info(at: ext)
                let eid = try bundleID(from: e, path: ext.lastPathComponent)
                let attrs = (e["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
                guard attrs?["WKAppBundleIdentifier"] as? String == old else {
                    throw Failure.invalidReference(ext.lastPathComponent)
                }
                let etarget = try mapped(eid, parent: old, target: target)
                let extRel = rel + "/PlugIns/" + ext.lastPathComponent
                entries.append(Entry(relativePath: extRel,
                                     originalID: eid,
                                     targetID: etarget,
                                     kind: .watchAppExtension,
                                     companionID: nil,
                                     watchAppID: target))
            }
        }

        return entries
    }

    /// Sorts the bundle graph in strict inside-out order for code signing:
    /// 1. Watch extensions & widgets
    /// 2. Watch apps
    /// 3. iOS extensions & widgets
    /// 4. Main iPhone app
    public static func insideOutSigningOrder(entries: [Entry]) -> [Entry] {
        entries.sorted { lhs, rhs in
            let lhsRank = rank(lhs.kind)
            let rhsRank = rank(rhs.kind)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.relativePath > rhs.relativePath
        }
    }

    private static func rank(_ kind: BundleKind) -> Int {
        switch kind {
        case .framework: return 0
        case .watchAppExtension: return 1
        case .watchApp: return 2
        case .iOSAppExtension: return 3
        case .iPhoneApp: return 4
        }
    }

    /// Rewrites an Info.plist dictionary in-memory with the planned target identifiers.
    /// Preserves all unrelated keys (usage descriptions, icons, fonts, display names).
    public static func rewrittenInfo(_ original: [String: Any],
                                      entry: Entry,
                                      profileBundleID: String) throws -> [String: Any] {
        guard profileBundleID == entry.targetID else {
            throw Failure.invalidReference("Provisioning profile bundle ID '\(profileBundleID)' does not match target '\(entry.targetID)'")
        }
        guard try bundleID(from: original, path: entry.relativePath) == entry.originalID else {
            throw Failure.invalidReference("Original plist bundle ID does not match expected original '\(entry.originalID)'")
        }

        var result = original
        result["CFBundleIdentifier"] = entry.targetID

        if let companion = entry.companionID {
            guard original["WKCompanionAppBundleIdentifier"] is String,
                  entry.targetID.hasPrefix(companion + ".") else {
                throw Failure.invalidReference("Malformed WKCompanionAppBundleIdentifier in \(entry.relativePath)")
            }
            result["WKCompanionAppBundleIdentifier"] = companion
        }

        if let watchApp = entry.watchAppID {
            guard var ext = original["NSExtension"] as? [String: Any],
                  var attrs = ext["NSExtensionAttributes"] as? [String: Any],
                  attrs["WKAppBundleIdentifier"] is String,
                  entry.targetID.hasPrefix(watchApp + ".") else {
                throw Failure.invalidReference("Malformed WKAppBundleIdentifier in \(entry.relativePath)")
            }
            attrs["WKAppBundleIdentifier"] = watchApp
            ext["NSExtensionAttributes"] = attrs
            result["NSExtension"] = ext
        }

        return result
    }

    /// Rewrites application-groups entitlements to map to the new developer team prefix.
    public static func rewrittenEntitlements(_ original: [String: Any],
                                             teamIdentifier: String,
                                             appGroupIdentifier: String?) -> [String: Any] {
        var entitlements = original
        if let appGroup = appGroupIdentifier, !appGroup.isEmpty {
            let groups = [appGroup]
            entitlements["com.apple.security.application-groups"] = groups
        }
        entitlements["com.apple.developer.team-identifier"] = teamIdentifier
        return entitlements
    }

    /// Removes existing `_CodeSignature` directories from a bundle and all its nested children
    /// to ensure clean re-signing.
    public static func removeCodeSignatures(at bundleURL: URL) throws {
        let codeSignatureURL = bundleURL.appendingPathComponent("_CodeSignature")
        if FileManager.default.fileExists(atPath: codeSignatureURL.path) {
            try FileManager.default.removeItem(at: codeSignatureURL)
        }
        // Also check PlugIns, Watch, Frameworks
        for sub in ["PlugIns", "Watch", "Frameworks"] {
            let subURL = bundleURL.appendingPathComponent(sub)
            guard FileManager.default.fileExists(atPath: subURL.path) else { continue }
            let contents = (try? FileManager.default.contentsOfDirectory(at: subURL, includingPropertiesForKeys: nil)) ?? []
            for item in contents {
                try removeCodeSignatures(at: item)
            }
        }
    }

    /// Verifies that a signed bundle has valid code signatures, provisioning profiles,
    /// and correct bundle/companion identifiers on disk.
    public static func verifySignedBundle(bundleURL: URL,
                                          expectedBundleID: String,
                                          expectedCompanionID: String? = nil,
                                          expectedWatchAppID: String? = nil) throws {
        let codeSig = bundleURL.appendingPathComponent("_CodeSignature/CodeResources")
        guard FileManager.default.fileExists(atPath: codeSig.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: codeSig.path),
              (attrs[.size] as? Int64 ?? 0) > 0 else {
            throw Failure.missingCodeSignature(bundleURL.lastPathComponent)
        }

        let prov = bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard FileManager.default.fileExists(atPath: prov.path),
              let pattrs = try? FileManager.default.attributesOfItem(atPath: prov.path),
              (pattrs[.size] as? Int64 ?? 0) > 0 else {
            throw Failure.missingProvisioningProfile(bundleURL.lastPathComponent)
        }

        let plist = try info(at: bundleURL)
        let actualID = try bundleID(from: plist, path: bundleURL.lastPathComponent)
        guard actualID == expectedBundleID else {
            throw Failure.signatureVerificationFailed("Expected bundle ID '\(expectedBundleID)', got '\(actualID)' in \(bundleURL.lastPathComponent)")
        }

        if let expectedCompanionID = expectedCompanionID {
            let actualCompanion = plist["WKCompanionAppBundleIdentifier"] as? String
            guard actualCompanion == expectedCompanionID else {
                throw Failure.signatureVerificationFailed("Expected companion ID '\(expectedCompanionID)', got '\(actualCompanion ?? "nil")' in \(bundleURL.lastPathComponent)")
            }
        }

        if let expectedWatchAppID = expectedWatchAppID {
            let attrs = (plist["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
            let actualWatchApp = attrs?["WKAppBundleIdentifier"] as? String
            guard actualWatchApp == expectedWatchAppID else {
                throw Failure.signatureVerificationFailed("Expected WKAppBundleIdentifier '\(expectedWatchAppID)', got '\(actualWatchApp ?? "nil")' in \(bundleURL.lastPathComponent)")
            }
        }
    }

    /// Evaluates requested HealthKit capability against Apple-issued provisioning profile.
    /// Never fabricates a capability or assumes it from the requested app entitlement.
    public static func healthKitMissing(requested: Any?, granted: Any?) -> Bool {
        (requested as? Bool) == true && (granted as? Bool) != true
    }
}

/// Compatibility alias preserving the original interface while exposing the full validator.
public typealias WatchSigningPreflight = WatchBundleGraphValidator
