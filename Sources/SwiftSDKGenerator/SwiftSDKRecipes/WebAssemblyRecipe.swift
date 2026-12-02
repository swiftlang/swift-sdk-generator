//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2022-2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Helpers
import Logging

import struct SystemPackage.FilePath

package struct WebAssemblyRecipe: SwiftSDKRecipe {
  let hostSwiftPackage: HostToolchainPackage?

  /// Optional to allow creating WebAssembly Swift SDKs that don't include Swift support and therefore can only target C/C++.
  let targetSwiftPackagePath: FilePath?
  let targetSysroot: FilePath
  let swiftVersion: String
  let targetTriple: Triple
  package let logger: Logger

  package struct HostToolchainPackage: Sendable {
    let path: FilePath
    let triples: [Triple]

    package init(path: FilePath, triples: [Triple]) {
      self.path = path
      self.triples = triples
    }
  }

  package init(
    hostSwiftPackage: HostToolchainPackage?,
    targetSwiftPackagePath: FilePath?,
    targetSysroot: FilePath,
    swiftVersion: String,
    targetTriple: Triple,
    logger: Logger
  ) {
    self.hostSwiftPackage = hostSwiftPackage
    self.targetSwiftPackagePath = targetSwiftPackagePath
    self.targetSysroot = targetSysroot
    self.swiftVersion = swiftVersion
    self.targetTriple = targetTriple
    self.logger = logger
  }

  /// True when this recipe's target triple is an Emscripten triple
  /// (e.g. `wasm32-unknown-emscripten`). False for any wasi flavor.
  var isEmscripten: Bool {
    targetTriple.os == .emscripten
  }

  /// Subdirectory name inside the Swift SDK root where the platform sysroot
  /// is copied. `WASI.sdk` for wasi targets, `Emscripten.sdk` for emscripten.
  var sdkSubdirName: String {
    isEmscripten ? "Emscripten.sdk" : "WASI.sdk"
  }

  /// Platform name used in Swift toolchain layout subdirectories
  /// (e.g. `usr/lib/swift/<name>`, `usr/lib/swift_static/<name>`).
  /// Mirrors the unversioned OS name produced by the swift toolchain build:
  /// `wasi` for any wasi flavor, `emscripten` for emscripten.
  var swiftPlatformDirName: String {
    isEmscripten ? "emscripten" : "wasi"
  }

  /// Suffix appended to `defaultArtifactID` to disambiguate wasm flavors
  /// when multiple Swift SDKs share a single `.artifactbundle`.
  private var artifactIDSuffix: String {
    if isEmscripten {
      return "wasm-emscripten"
    }
    return targetTriple.environmentName == "threads" ? "wasm-threads" : "wasm"
  }

  package var defaultArtifactID: String {
    if hostSwiftPackage == nil && targetSwiftPackagePath == nil {
      return artifactIDSuffix
    }
    return "\(self.swiftVersion)_\(artifactIDSuffix)"
  }

  package let shouldSupportEmbeddedSwift = true

  package func applyPlatformOptions(toolset: inout Toolset, targetTriple: Triple, isForEmbeddedSwift: Bool) {
    // We only support static linking for WebAssembly for now, so make it the default.
    toolset.swiftCompiler = Toolset.ToolProperties(extraCLIOptions: ["-static-stdlib"])

    if isForEmbeddedSwift {
      let ccOptions = ["-D__EMBEDDED_SWIFT__"]
      toolset.cCompiler = Toolset.ToolProperties(extraCLIOptions: ccOptions)
      toolset.cxxCompiler = Toolset.ToolProperties(extraCLIOptions: ccOptions)

      toolset.swiftCompiler?.extraCLIOptions?.append(
        contentsOf: [
          "-enable-experimental-feature", "Embedded", "-wmo",
        ]
      )

      toolset.swiftCompiler?.extraCLIOptions?.append(
        // libraries required for concurrency
        contentsOf: ["-lc++", "-lswift_Concurrency"].flatMap {
          ["-Xlinker", $0]
        }
      )

      // The Embedded Swift standard library calls into a platform abstraction
      // layer (see `swift/EmbeddedPlatform.h` in the Swift toolchain) for
      // memory allocation, output, and locking. Link the toolchain's POSIX
      // implementation of it, along with the locking implementation that
      // matches the threading model.
      let platformLockingLibrary =
        targetTriple.environmentName == "threads"
        ? "-lswiftEmbeddedPlatformMultiThreadedPOSIX"
        : "-lswiftEmbeddedPlatformSingleThreaded"
      toolset.swiftCompiler?.extraCLIOptions?.append(
        contentsOf: ["-lswiftEmbeddedPlatformPOSIX", platformLockingLibrary].flatMap {
          ["-Xlinker", $0]
        }
      )
    }

    if targetTriple.environmentName == "threads" {
      // Enable features required for threading support
      let ccOptions = [
        "-matomics", "-mbulk-memory", "-mthread-model", "posix",
        "-pthread", "-ftls-model=local-exec",
      ]
      // Tell LLVM codegen in swiftc to enable those features via clang options
      toolset.swiftCompiler?.extraCLIOptions?.append(
        contentsOf: ccOptions.flatMap {
          ["-Xcc", $0]
        }
      )
      // Tell the C and C++ compilers to enable those features
      toolset.cCompiler = Toolset.ToolProperties(extraCLIOptions: ccOptions)
      toolset.cxxCompiler = Toolset.ToolProperties(extraCLIOptions: ccOptions)

      let linkerOptions = [
        // Shared memory is required for WASI threads ABI
        // See https://github.com/WebAssembly/wasi-threads for more information.
        "--import-memory", "--export-memory", "--shared-memory",
        // Set the maximum memory size to 1GB because shared memory must specify
        // a maximum size. 1GB is chosen as a conservative default, but it can be
        // overridden by the user-provided --max-memory linker option.
        "--max-memory=1073741824",
      ]
      toolset.linker = Toolset.ToolProperties(extraCLIOptions: linkerOptions)

      // Appended to SwiftPM's default WasmKit runner, which rejects shared memory without it.
      let runner = Toolset.ToolProperties(extraCLIOptions: ["--wasi-threads"])
      toolset.debugger = runner
      toolset.testRunner = runner
    }
  }

  package func applyPlatformOptions(
    metadata: inout SwiftSDKMetadataV4,
    paths: PathsConfiguration,
    targetTriple: Triple,
    isForEmbeddedSwift: Bool
  ) {
    var relativeToolchainDir = paths.toolchainDirPath
    guard relativeToolchainDir.removePrefix(paths.swiftSDKRootPath) else {
      fatalError(
        "The toolchain bin directory path must be a subdirectory of the Swift SDK root path."
      )
    }

    var tripleProperties = metadata.targetTriples[targetTriple.triple]!
    tripleProperties.swiftStaticResourcesPath =
      relativeToolchainDir.appending("usr/lib/swift_static").string
    tripleProperties.swiftResourcesPath =
      isForEmbeddedSwift
      ? relativeToolchainDir.appending("usr/lib/swift").string
      : tripleProperties.swiftStaticResourcesPath

    metadata.targetTriples[targetTriple.triple] = tripleProperties
  }

  package func makeSwiftSDK(
    generator: SwiftSDKGenerator,
    engine: QueryEngine,
    httpClient: some HTTPClientProtocol
  ) async throws -> SwiftSDKProduct {
    let pathsConfiguration = generator.pathsConfiguration
    var hostTriples: [Triple]? = nil
    if let targetSwiftPackagePath = self.targetSwiftPackagePath {
      let targetSwiftLibPath = targetSwiftPackagePath.appending("usr/lib")
      logger.info("Copying Swift binaries for the host triple...")
      if let hostSwiftPackage {
        hostTriples = hostSwiftPackage.triples
        try await generator.rsync(
          from: hostSwiftPackage.path.appending("usr"),
          to: pathsConfiguration.toolchainDirPath
        )

        logger.info("Removing unused toolchain components...")
        let liblldbNames: [String] = try await {
          let libDirPath = pathsConfiguration.toolchainDirPath.appending("usr/lib")
          guard await generator.doesFileExist(at: libDirPath) else {
            return []
          }
          return try await generator.contentsOfDirectory(at: libDirPath).filter { dirEntry in
            // liblldb is version suffixed: liblldb.so.17.0.0
            dirEntry.hasPrefix("liblldb")
          }
        }()
        try await generator.removeToolchainComponents(
          pathsConfiguration.toolchainDirPath,
          platforms: unusedTargetPlatforms,
          libraries: unusedHostLibraries + liblldbNames,
          binaries: unusedHostBinaries + ["lldb", "lldb-argdumper", "lldb-server"]
        )
        // Merge target Swift package with the host package.
        try await self.mergeTargetSwift(from: targetSwiftLibPath, generator: generator)
      } else {
        // Simply copy the target Swift package into the Swift SDK bundle when building host-agnostic Swift SDK.
        try await generator.createDirectoryIfNeeded(
          at: pathsConfiguration.toolchainDirPath.appending("usr")
        )
        try await generator.copy(
          from: targetSwiftLibPath,
          to: pathsConfiguration.toolchainDirPath.appending("usr/lib")
        )
      }
      try await self.copySwiftPlatformHeaders(from: targetSwiftPackagePath, generator: generator)

      let autolinkExtractPath = pathsConfiguration.toolchainBinDirPath.appending(
        "swift-autolink-extract"
      )

      // WebAssembly object file requires `swift-autolink-extract`
      if await !generator.doesFileExist(at: autolinkExtractPath),
        await generator.doesFileExist(
          at: generator.pathsConfiguration.toolchainBinDirPath.appending("swift")
        )
      {
        logger.info("Fixing `swift-autolink-extract` symlink...")
        try await generator.createSymlink(at: autolinkExtractPath, pointingTo: "swift")
      }

      // TODO: Remove this once we drop support for Swift 6.2
      // Embedded Swift looks up clang compiler-rt in a different path.
      // This workaround is only meaningful for wasi targets — emscripten has
      // a different toolchain layout and does not need it.
      if !isEmscripten {
        let embeddedCompilerRTPath = pathsConfiguration.toolchainDirPath.appending(
          "usr/lib/swift/clang/lib/wasip1"
        )
        if await !generator.doesFileExist(at: embeddedCompilerRTPath) {
          try await generator.createSymlink(
            at: embeddedCompilerRTPath,
            pointingTo: "../../../swift_static/clang/lib/wasi"
          )
        }
      }
    }

    // Copy the platform sysroot into the Swift SDK bundle.
    let sdkDirPath = pathsConfiguration.swiftSDKRootPath.appending(sdkSubdirName)
    try await generator.rsyncContents(from: self.targetSysroot, to: sdkDirPath)

    return SwiftSDKProduct(sdkDirPath: sdkDirPath, hostTriples: hostTriples)
  }

  /// Merge the target Swift package into the Swift SDK bundle derived from the host Swift package.
  func mergeTargetSwift(from distributionPath: FilePath, generator: SwiftSDKGenerator) async throws {
    let pathsConfiguration = generator.pathsConfiguration
    logger.info("Copying Swift core libraries for the target triple into Swift SDK bundle...")
    let platformDir = swiftPlatformDirName
    for (pathWithinPackage, pathWithinSwiftSDK, isOptional) in [
      ("clang", pathsConfiguration.toolchainDirPath.appending("usr/lib"), false),
      ("swift/clang", pathsConfiguration.toolchainDirPath.appending("usr/lib/swift"), false),
      ("swift/\(platformDir)", pathsConfiguration.toolchainDirPath.appending("usr/lib/swift"), false),
      (
        "swift_static/clang", pathsConfiguration.toolchainDirPath.appending("usr/lib/swift_static"),
        false
      ),
      (
        "swift_static/\(platformDir)",
        pathsConfiguration.toolchainDirPath.appending("usr/lib/swift_static"),
        false
      ),
      (
        "swift_static/shims", pathsConfiguration.toolchainDirPath.appending("usr/lib/swift_static"),
        false
      ),
      // Mark CoreFoundation as optional until we set up build system to build it for WebAssembly
      (
        "swift_static/CoreFoundation",
        pathsConfiguration.toolchainDirPath.appending("usr/lib/swift_static"), true
      ),
    ] {
      if isOptional,
        await !(generator.doesFileExist(at: distributionPath.appending(pathWithinPackage)))
      {
        logger.debug("Skipping optional path \(pathWithinPackage)")
        continue
      }
      try await generator.rsync(
        from: distributionPath.appending(pathWithinPackage),
        to: pathWithinSwiftSDK
      )
    }
  }

  /// Copy `usr/include/SwiftPlatform` of the target Swift package into the Swift SDK bundle.
  func copySwiftPlatformHeaders(from targetSwiftPackagePath: FilePath, generator: SwiftSDKGenerator) async throws {
    let swiftPlatformPath = targetSwiftPackagePath.appending("usr/include/SwiftPlatform")
    guard await generator.doesDirectoryExist(at: swiftPlatformPath) else {
      logger.debug("Skipping optional path usr/include/SwiftPlatform")
      return
    }
    logger.info("Copying SwiftPlatform headers for the target triple into Swift SDK bundle...")
    let includePath = generator.pathsConfiguration.toolchainDirPath.appending("usr/include")
    try await generator.createDirectoryIfNeeded(at: includePath)
    try await generator.copy(from: swiftPlatformPath, to: includePath.appending("SwiftPlatform"))
  }
}
