// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

/*
 * Copyright 2026 Jason Jamieson
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import PackageDescription

/// Pinned explicitly rather than inherited from the tools version, so a toolchain upgrade
/// cannot silently relax strict concurrency checking for this package.
let strictSwift6: [SwiftSetting] = [
    .swiftLanguageMode(.v6)
]

let package = Package(
    name: "MESA",
    platforms: [
        .iOS(.v17), // Primary target
        .macOS(.v14), // Helper target for fast local testing/indexing
    ],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "Trapezio",
            targets: ["Trapezio"]
        ),
        .library(
            name: "TrapezioNavigation",
            targets: ["TrapezioNavigation"]
        ),
        .library(
            name: "Strata",
            targets: ["Strata"]
        ),
        .library(
            name: "TrapezioTest",
            targets: ["TrapezioTest"]
        ),
    ],
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "Trapezio",
            path: "MESA/Sources/Trapezio",
            swiftSettings: strictSwift6
        ),
        .target(
            name: "TrapezioNavigation",
            dependencies: ["Trapezio"],
            path: "MESA/Sources/TrapezioNavigation",
            swiftSettings: strictSwift6
        ),
        .testTarget(
            name: "TrapezioTests",
            dependencies: ["Trapezio"],
            path: "MESA/Tests/TrapezioTests",
            swiftSettings: strictSwift6
        ),
        .target(
            name: "Strata",
            path: "MESA/Sources/Strata",
            swiftSettings: strictSwift6
        ),
        .testTarget(
            name: "TrapezioNavigationTests",
            dependencies: ["TrapezioNavigation"],
            path: "MESA/Tests/TrapezioNavigationTests",
            swiftSettings: strictSwift6
        ),
        .testTarget(
            name: "StrataTests",
            dependencies: ["Strata"],
            path: "MESA/Tests/StrataTests",
            swiftSettings: strictSwift6
        ),
        .target(
            name: "TrapezioTest",
            dependencies: ["Trapezio", "TrapezioNavigation"],
            path: "MESA/Sources/TrapezioTest",
            swiftSettings: strictSwift6
        ),
        .testTarget(
            name: "TrapezioTestTests",
            dependencies: ["TrapezioTest"],
            path: "MESA/Tests/TrapezioTestTests",
            swiftSettings: strictSwift6
        ),
    ]
)
