# Working HealthKit baseline and Watch integration boundary

User-confirmed working SideStore IPA: version 0.7.0, build 0700, bundle com.SideStore.SideStore, DTXcode 2641, SHA-256 2a7dd87a1d424b193e82d3e2154cd4d664c32adc6c618815e8143e7c868eddcb. The exact source revision of that binary has not been established. The IPA's own signed entitlements do not establish the entitlements of apps it subsequently signs. Keep that installation intact.

Stage 2 adds a pure, profile-ID-matched Watch plist transformation and regression tests. No changes to the installed-app HealthKit policy, provisioning portal requests, or signing engine in this commit. The helper is not wired into installation until actual Watch profiles and nested signing support are verified.

Remaining: establish exact working HealthKit source and dependencies; use registered Watch UDID and Apple-issued watchOS provisioning profile; verify the nested signing engine and final signatures; device-test HealthKit, refresh and companion install. Do not claim these tests from preflight CI. No fabricated entitlement or profile.
