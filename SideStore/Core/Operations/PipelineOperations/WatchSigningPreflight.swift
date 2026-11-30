import Foundation

/// Read-only Watch bundle graph. IDs are derived from the actual phone profile,
/// never from a hard-coded Team ID. This does not grant or sign capabilities.
enum WatchSigningPreflight {
    struct Entry: Equatable {
        let relativePath: String
        let originalID: String
        let targetID: String
        let companionID: String?
        let watchAppID: String?
    }
    enum Failure: Error {
        case malformed(String), duplicate(String), invalidPrefix(String), invalidReference(String)
    }
    private static func info(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url.appendingPathComponent("Info.plist"))
        guard let p = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Failure.malformed(url.lastPathComponent)
        }
        return p
    }
    private static func id(_ p: [String: Any], _ path: String) throws -> String {
        guard let v = p["CFBundleIdentifier"] as? String, !v.isEmpty else { throw Failure.malformed(path) }
        return v
    }
    private static func children(_ root: URL, _ directory: String, _ ext: String) throws -> [URL] {
        let folder = root.appendingPathComponent(directory, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw Failure.malformed(directory) }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            .filter { $0.pathExtension.lowercased() == ext }
            .sorted { $0.path < $1.path }.map { url in
                let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard v.isDirectory == true, v.isSymbolicLink != true else { throw Failure.malformed(url.lastPathComponent) }
                return url
            }
    }
    static func plan(iphoneApp: URL, finalPhoneID: String) throws -> [Entry] {
        let phoneID = try id(info(iphoneApp), iphoneApp.lastPathComponent)
        guard !finalPhoneID.isEmpty else { throw Failure.malformed("empty phone ID") }
        var seen = Set([finalPhoneID])
        var entries: [Entry] = []
        func mapped(_ old: String, parent: String, target: String) throws -> String {
            guard old.hasPrefix(parent + ".") else { throw Failure.invalidPrefix(old) }
            let new = target + old.dropFirst(parent.count)
            guard seen.insert(new).inserted else { throw Failure.duplicate(new) }
            return new
        }
        // Reserve the IDs of ordinary iOS extensions to detect collisions.
        for ext in try children(iphoneApp, "PlugIns", "appex") {
            _ = try mapped(id(info(ext), ext.lastPathComponent), parent: phoneID, target: finalPhoneID)
        }
        for watch in try children(iphoneApp, "Watch", "app") {
            let p = try info(watch)
            let old = try id(p, watch.lastPathComponent)
            guard p["WKCompanionAppBundleIdentifier"] as? String == phoneID else { throw Failure.invalidReference(watch.lastPathComponent) }
            let target = try mapped(old, parent: phoneID, target: finalPhoneID)
            let rel = "Watch/" + watch.lastPathComponent
            entries.append(Entry(relativePath: rel, originalID: old, targetID: target, companionID: finalPhoneID, watchAppID: nil))
            for ext in try children(watch, "PlugIns", "appex") {
                let e = try info(ext)
                let eid = try id(e, ext.lastPathComponent)
                let attrs = (e["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
                guard attrs?["WKAppBundleIdentifier"] as? String == old else { throw Failure.invalidReference(ext.lastPathComponent) }
                let etarget = try mapped(eid, parent: old, target: target)
                entries.append(Entry(relativePath: rel + "/PlugIns/" + ext.lastPathComponent, originalID: eid, targetID: etarget, companionID: nil, watchAppID: target))
            }
        }
        return entries
    }


    /// Prepare a plist in memory only after a matching Apple-issued profile has
    /// been obtained by the caller. This does not sign or install the bundle.
    /// Keep all unrelated keys (including usage strings) unchanged.
    static func rewrittenInfo(_ original: [String: Any], entry: Entry,
                              profileBundleID: String) throws -> [String: Any] {
        guard profileBundleID == entry.targetID else {
            throw Failure.invalidReference("Watch provisioning profile does not match " + entry.targetID)
        }
        guard try id(original, entry.relativePath) == entry.originalID else {
            throw Failure.invalidReference(entry.relativePath)
        }
        var result = original
        result["CFBundleIdentifier"] = entry.targetID
        if let companion = entry.companionID {
            guard original["WKCompanionAppBundleIdentifier"] is String,
                  entry.targetID.hasPrefix(companion + ".") else {
                throw Failure.invalidReference(entry.relativePath)
            }
            result["WKCompanionAppBundleIdentifier"] = companion
        }
        if let watchApp = entry.watchAppID {
            guard var ext = original["NSExtension"] as? [String: Any],
                  var attrs = ext["NSExtensionAttributes"] as? [String: Any],
                  attrs["WKAppBundleIdentifier"] is String,
                  entry.targetID.hasPrefix(watchApp + ".") else {
                throw Failure.invalidReference(entry.relativePath)
            }
            attrs["WKAppBundleIdentifier"] = watchApp
            ext["NSExtensionAttributes"] = attrs
            result["NSExtension"] = ext
        }
        return result
    }

    /// Only an Apple-issued profile may authorize HealthKit. Never fabricate
    /// a capability or assume it from the requested app entitlement.
    static func healthKitMissing(requested: Any?, granted: Any?) -> Bool {
        (requested as? Bool) == true && (granted as? Bool) != true
    }
}
