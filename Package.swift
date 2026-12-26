// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SurgeQuota",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SurgeQuota", targets: ["SurgeQuota"])],
    targets: [
        .target(name: "QuotaCore"),
        .target(name: "QuotaSurge", dependencies: ["QuotaCore"]),
        .target(name: "QuotaPreferences", dependencies: ["QuotaCore"]),
        .executableTarget(name: "SurgeQuota", dependencies: ["QuotaCore", "QuotaSurge", "QuotaPreferences"]),
        .testTarget(name: "SurgeQuotaTests", dependencies: ["SurgeQuota", "QuotaCore"]),
        .testTarget(name: "QuotaCoreTests", dependencies: ["QuotaCore"]),
        .testTarget(name: "QuotaSurgeTests", dependencies: ["QuotaCore", "QuotaSurge"]),
        .testTarget(name: "QuotaPreferencesTests", dependencies: ["QuotaCore", "QuotaPreferences"])
    ]
)
