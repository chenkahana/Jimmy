// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ThemeCatalogLock",
    dependencies: [
        .package(url: "https://github.com/chenkahana/suite-theme-catalog.git", from: "1.0.0"),
    ],
    targets: [
        .target(name: "ThemeCatalogLock", dependencies: [
            .product(name: "SuiteThemeCatalog", package: "suite-theme-catalog"),
        ]),
    ]
)
