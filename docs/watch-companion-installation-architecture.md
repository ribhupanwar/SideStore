# Apple Watch Companion Signing & Installation Architecture

## Executive Summary
This document outlines the technical architecture, signing pipeline, and installation transport for Apple Watch companion apps within SideStore, using STRAP Elite as the primary reference implementation.

---

## 1. IPA Bundle Graph Structure

An iOS application with an Apple Watch companion consists of a nested hierarchy:
```text
Payload/
└── Strap.app/                              [Main iOS Application]
    ├── Info.plist                          (CFBundleIdentifier: com.ribhupanwar.strap)
    ├── embedded.mobileprovision            (iOS Provisioning Profile)
    ├── PlugIns/
    │   └── StrapWorkoutWidget.appex/       [iOS Widget Extension]
    │       ├── Info.plist                  (CFBundleIdentifier: com.ribhupanwar.strap.workoutwidget)
    │       └── embedded.mobileprovision    (iOS Extension Profile)
    └── Watch/
        └── StrapWatch.app/                 [Embedded watchOS Companion Application]
            ├── Info.plist                  (CFBundleIdentifier: com.ribhupanwar.strap.watchkitapp)
            │                               (WKCompanionAppBundleIdentifier: com.ribhupanwar.strap)
            ├── embedded.mobileprovision    (watchOS Provisioning Profile)
            └── PlugIns/
                └── WatchWidget.appex/      [watchOS Widget Extension, if present]
                    ├── Info.plist          (WKAppBundleIdentifier: com.ribhupanwar.strap.watchkitapp)
                    └── embedded.mobileprovision (watchOS Widget Profile)
```

### Identifier Transformation Rules
When resigning for personal/free Apple IDs with a Team ID suffix (e.g. `2JV7KUCG7E`), all identifiers must be rewritten consistently:
1. **Main App**: `com.ribhupanwar.strap` $\rightarrow$ `com.ribhupanwar.strap.2JV7KUCG7E`
2. **iOS Extensions**: `com.ribhupanwar.strap.workoutwidget` $\rightarrow$ `com.ribhupanwar.strap.2JV7KUCG7E.workoutwidget`
3. **Watch Companion**: `com.ribhupanwar.strap.watchkitapp` $\rightarrow$ `com.ribhupanwar.strap.2JV7KUCG7E.watchkitapp`
4. **Watch Companion Reference**: `WKCompanionAppBundleIdentifier` must strictly equal the rewritten main iPhone bundle ID (`com.ribhupanwar.strap.2JV7KUCG7E`).
5. **Watch Extensions**: `WKAppBundleIdentifier` must strictly equal the rewritten Watch app bundle ID (`com.ribhupanwar.strap.2JV7KUCG7E.watchkitapp`).

---

## 2. Profile Acquisition for watchOS Targets

SideStore's `FetchProvisioningProfilesOperation` utilizes Apple Developer Portal APIs:
- For the main app and iOS extensions, standard iOS provisioning profiles are fetched.
- For Watch apps and extensions, profiles are requested with `subPlatform: "watchOS"` and `deviceType: .appleWatch`.
- Free Apple IDs enforce an App ID limit (10 registered App IDs). Profiles are matched and registered dynamically without revoking active certificates.
- For App Groups (`group.com.ribhupanwar.strap`), group association is attempted with the watchOS platform marker, tolerating non-fatal rejections if the free tier restricts multi-platform App Groups.

---

## 3. Inside-Out Code Signing Pipeline

`ResignAppOperation` implements strict topological inside-out signing:
```mermaid
flowchart TD
    A["1. Sign Nested Watch Extensions & Frameworks<br/>(Watch/*.app/PlugIns/*.appex)"] --> B["2. Sign Watch Companion App<br/>(Watch/*.app)"]
    B --> C["3. Sign iOS Extensions & Frameworks<br/>(PlugIns/*.appex)"]
    C --> D["4. Sign Main iPhone App Container<br/>(Payload/App.app)"]
    D --> E["5. Verify Complete Bundle Graph<br/>(_CodeSignature, mobileprovision, bundle IDs)"]
```

1. **Watch Extensions**: Written with dedicated `embedded.mobileprovision`, stripped of old signatures, signed with extension entitlements.
2. **Watch App**: Written with watchOS `embedded.mobileprovision`, signed with Watch entitlements and updated `WKCompanionAppBundleIdentifier`.
3. **iOS Extensions**: Signed with iOS extension profiles.
4. **Main App**: Signed last, sealing the entire container directory including the already-signed `Watch/` directory into the main `_CodeSignature/CodeResources`.
5. **Post-Signing Verification**: `WatchBundleGraphValidator.verifySignedBundle` confirms every component has non-empty `_CodeSignature/CodeResources` and `embedded.mobileprovision`, and validates companion links.

---

## 4. On-Device Watch Installation Transport Analysis

### Technical Blocker on Standalone iOS
A common assumption is that iOS's `installation_proxy` (used by SideStore over local loopback via `minimuxer`) automatically installs embedded Watch companions. **This assumption is technically false for sideloaded/developer-signed applications.**

1. **`installation_proxy` Scope**:
   - `installation_proxy` installs the `.app` bundle onto the host iPhone only.
   - For App Store applications, daemon `watchd` synchronizes metadata with the Watch through the system companion pipeline.
   - For developer-signed apps on free Apple IDs, watchOS rejects implicit synchronization because the Watch requires explicit developer-mode trust and a separate installation session.

2. **The Actual Transport Protocol (as proven in WatchBridge)**:
   - Connect to `com.apple.companion_proxy` on the iPhone.
   - Call `companion_proxy.start_forwarding_service_port(62078, "com.apple.mobile.lockdownd")`.
   - Perform an SSL/Lockdown handshake with the Watch's `lockdownd` using the **host pairing record**.
   - Start the service `com.apple.streaming_zip_conduit` on the Apple Watch.
   - Forward that service port via `companion_proxy.start_forwarding_service_port(remote_port, "com.apple.streaming_zip_conduit")`.
   - Stream the zipped Watch app package directly over the forwarded TCP socket.
   - Observe installation phases (`CreatingStagingDirectory` $\rightarrow$ `ExtractingPackage` $\rightarrow$ `VerifyingApplication` $\rightarrow$ `InstallComplete`).

3. **Why Sandboxed iOS Cannot Execute This Transport**:
   - **Missing Host Pairing Record**: Pairing with Watch `lockdownd` requires the pairing file established between the host computer and the devices. An iOS application cannot access or forge this pairing record.
   - **Network Sandbox**: Unprivileged iOS apps cannot bind arbitrary loopback ports or handle incoming forwarded connections from `companion_proxy`.
   - **`minimuxer` Limitation**: `minimuxer` only bridges `usbmuxd` to the local iPhone lockdown, with no implementation of `companion_proxy` port forwarding.

---

## 5. Safe Workflow and Fallback Integration

1. **Truthful Status Reporting**:
   - SideStore completes full inside-out signing and installs the iPhone app.
   - It identifies that the on-device Watch install transport is unavailable.
   - It informs the user truthfully: `"iPhone app installed. Apple Watch companion is signed and ready for Watch deployment via WatchBridge."`

2. **WatchBridge Windows/Mac Fallback**:
   - The resigned IPA (containing signed host, signed Watch companion, and valid profiles) is preserved and exported to `Documents/`.
   - The user connects to WatchBridge on Windows/Mac/Linux.
   - WatchBridge installs the pre-signed companion directly onto the Watch without re-signing, avoiding Apple ID certificate limit errors (`error 7460`).

3. **Safe Refresh**:
   - When renewing apps before 7-day expiration, SideStore renews both iPhone and Watch provisioning profiles simultaneously, maintaining identifier parity.
