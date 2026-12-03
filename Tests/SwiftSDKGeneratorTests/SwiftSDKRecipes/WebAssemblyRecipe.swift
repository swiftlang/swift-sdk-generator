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

import Foundation
import Helpers
import Logging
import XCTest

import struct SystemPackage.FilePath

@testable import SwiftSDKGenerator

final class WebAssemblyRecipeTests: XCTestCase {
  let logger = Logger(label: "WebAssemblyRecipeTests")

  func createRecipe(targetTriple: Triple = Triple("wasm32-unknown-wasip1")) -> WebAssemblyRecipe {
    WebAssemblyRecipe(
      hostSwiftPackage: nil,
      targetSwiftPackagePath: "./target-toolchain",
      targetSysroot: "./target-sysroot",
      swiftVersion: "5.10",
      targetTriple: targetTriple,
      logger: logger
    )
  }

  // MARK: - Triple-aware path derivation

  /// For WASI targets, the SDK subdirectory inside the bundle is `WASI.sdk`
  /// (existing convention).
  func testSDKSubdirNameForWasi() {
    let recipe = self.createRecipe(targetTriple: Triple("wasm32-unknown-wasip1"))
    XCTAssertEqual(recipe.sdkSubdirName, "WASI.sdk")
  }

  /// For Emscripten targets, the SDK subdirectory is `Emscripten.sdk`.
  func testSDKSubdirNameForEmscripten() {
    let recipe = self.createRecipe(targetTriple: Triple("wasm32-unknown-emscripten"))
    XCTAssertEqual(recipe.sdkSubdirName, "Emscripten.sdk")
  }

  /// For WASI targets, target Swift package paths use the `wasi`
  /// platform subdirectory (matching the swift toolchain layout).
  func testSwiftPlatformDirNameForWasi() {
    let recipe = self.createRecipe(targetTriple: Triple("wasm32-unknown-wasip1"))
    XCTAssertEqual(recipe.swiftPlatformDirName, "wasi")
  }

  /// For Emscripten targets, target Swift package paths use the `emscripten`
  /// platform subdirectory.
  func testSwiftPlatformDirNameForEmscripten() {
    let recipe = self.createRecipe(targetTriple: Triple("wasm32-unknown-emscripten"))
    XCTAssertEqual(recipe.swiftPlatformDirName, "emscripten")
  }

  /// `defaultArtifactID` distinguishes WASI from Emscripten so that two
  /// invocations targeting different wasm flavors produce distinct artifact
  /// entries inside the same `.artifactbundle`.
  func testDefaultArtifactIDDistinguishesEmscripten() {
    let wasi = self.createRecipe(targetTriple: Triple("wasm32-unknown-wasip1"))
    let emscripten = self.createRecipe(targetTriple: Triple("wasm32-unknown-emscripten"))
    XCTAssertNotEqual(
      wasi.defaultArtifactID,
      emscripten.defaultArtifactID,
      "wasi and emscripten recipes must produce distinct default artifact IDs"
    )
  }

  // MARK: - Existing behavior (toolset/metadata)

  func testToolOptions() {
    let recipe = self.createRecipe()
    var toolset = Toolset(rootPath: nil)
    recipe.applyPlatformOptions(
      toolset: &toolset,
      targetTriple: Triple("wasm32-unknown-wasi"),
      isForEmbeddedSwift: false
    )
    XCTAssertEqual(toolset.swiftCompiler?.extraCLIOptions, ["-static-stdlib"])
    XCTAssertNil(toolset.cCompiler)
    XCTAssertNil(toolset.cxxCompiler)
    XCTAssertNil(toolset.linker)
    XCTAssertNil(toolset.debugger)
    XCTAssertNil(toolset.testRunner)
  }

  func testEmbeddedToolOptions() {
    let recipe = self.createRecipe()
    var toolset = Toolset(rootPath: nil)
    recipe.applyPlatformOptions(
      toolset: &toolset,
      targetTriple: Triple("wasm32-unknown-wasi"),
      isForEmbeddedSwift: true
    )
    XCTAssertEqual(
      toolset.swiftCompiler?.extraCLIOptions,
      [
        "-static-stdlib",
        "-enable-experimental-feature", "Embedded", "-wmo",
      ]
        + [
          "-lc++", "-lswift_Concurrency",
          "-lswiftEmbeddedPlatformPOSIX", "-lswiftEmbeddedPlatformSingleThreaded",
        ].flatMap {
          ["-Xlinker", $0]
        }
    )
    XCTAssertEqual(toolset.cCompiler?.extraCLIOptions, ["-D__EMBEDDED_SWIFT__"])
    XCTAssertEqual(toolset.cxxCompiler?.extraCLIOptions, ["-D__EMBEDDED_SWIFT__"])
    XCTAssertNil(toolset.linker)
    XCTAssertNil(toolset.debugger)
    XCTAssertNil(toolset.testRunner)
  }

  func testEmbeddedToolOptionsWithThreads() {
    let recipe = self.createRecipe()
    var toolset = Toolset(rootPath: nil)
    recipe.applyPlatformOptions(
      toolset: &toolset,
      targetTriple: Triple("wasm32-unknown-wasip1-threads"),
      isForEmbeddedSwift: true
    )
    XCTAssertEqual(
      toolset.swiftCompiler?.extraCLIOptions,
      [
        "-static-stdlib",
        "-enable-experimental-feature", "Embedded", "-wmo",
      ]
        + [
          "-lc++", "-lswift_Concurrency",
          "-lswiftEmbeddedPlatformPOSIX", "-lswiftEmbeddedPlatformMultiThreadedPOSIX",
        ].flatMap {
          ["-Xlinker", $0]
        }
        + [
          "-matomics", "-mbulk-memory", "-mthread-model", "posix",
          "-pthread", "-ftls-model=local-exec",
        ].flatMap {
          ["-Xcc", $0]
        }
    )
    XCTAssertNil(toolset.debugger?.path)
    XCTAssertEqual(toolset.debugger?.extraCLIOptions, ["--wasi-threads"])
    XCTAssertNil(toolset.testRunner?.path)
    XCTAssertEqual(toolset.testRunner?.extraCLIOptions, ["--wasi-threads"])
  }

  func testToolOptionsWithThreads() {
    let recipe = self.createRecipe()
    var toolset = Toolset(rootPath: nil)
    recipe.applyPlatformOptions(
      toolset: &toolset,
      targetTriple: Triple("wasm32-unknown-wasip1-threads"),
      isForEmbeddedSwift: false
    )
    XCTAssertEqual(
      toolset.swiftCompiler?.extraCLIOptions,
      [
        "-static-stdlib",
        "-Xcc", "-matomics",
        "-Xcc", "-mbulk-memory",
        "-Xcc", "-mthread-model",
        "-Xcc", "posix",
        "-Xcc", "-pthread",
        "-Xcc", "-ftls-model=local-exec",
      ]
    )

    let ccOptions = [
      "-matomics", "-mbulk-memory", "-mthread-model", "posix",
      "-pthread", "-ftls-model=local-exec",
    ]
    XCTAssertEqual(toolset.cCompiler?.extraCLIOptions, ccOptions)
    XCTAssertEqual(toolset.cxxCompiler?.extraCLIOptions, ccOptions)
    XCTAssertEqual(
      toolset.linker?.extraCLIOptions,
      [
        "--import-memory", "--export-memory", "--shared-memory", "--max-memory=1073741824",
      ]
    )
    XCTAssertNil(toolset.debugger?.path)
    XCTAssertEqual(toolset.debugger?.extraCLIOptions, ["--wasi-threads"])
    XCTAssertNil(toolset.testRunner?.path)
    XCTAssertEqual(toolset.testRunner?.extraCLIOptions, ["--wasi-threads"])
  }

  func testMetadataWithEmbedded() {
    testMetadataWithEmbedded(targetTriple: Triple("wasm32-unknown-wasip1"))
    testMetadataWithEmbedded(targetTriple: Triple("wasm32-unknown-wasip1-threads"))
  }

  func testMetadataWithEmbedded(targetTriple: Triple) {
    let recipe = self.createRecipe()
    var metadata = SwiftSDKMetadataV4(
      targetTriples: [
        targetTriple.triple: .init(sdkRootPath: "./WASI.sdk")
      ]
    )
    let paths = PathsConfiguration(
      sourceRoot: "./",
      artifactID: "any-sdk-id",
      targetTriple: targetTriple
    )
    recipe.applyPlatformOptions(
      metadata: &metadata,
      paths: paths,
      targetTriple: targetTriple,
      isForEmbeddedSwift: true
    )
    // Should include the target we started with.
    XCTAssertNotNil(metadata.targetTriples[targetTriple.triple])
  }

  // MARK: - SwiftPlatform headers

  /// Writes `contents` to `path` and creates the parent directories.
  private func writeFile(_ contents: String, at path: FilePath) throws {
    try FileManager.default.createDirectory(
      atPath: path.removingLastComponent().string,
      withIntermediateDirectories: true
    )
    try contents.write(toFile: path.string, atomically: true, encoding: .utf8)
  }

  private func readFile(at path: FilePath) throws -> String {
    try String(contentsOfFile: path.string, encoding: .utf8)
  }

  private func fileExists(_ path: FilePath) -> Bool {
    FileManager.default.fileExists(atPath: path.string)
  }

  /// Creates a generator and a fake target Swift package in a temporary directory, then calls
  /// `copySwiftPlatformHeaders`.
  private func copySwiftPlatformHeaders(
    includesSwiftPlatform: Bool,
    prepareToolchain: ((FilePath) throws -> Void)? = nil
  ) async throws -> FilePath {
    let tempRoot = FilePath(
      FileManager.default.temporaryDirectory
        .appendingPathComponent("swift-sdk-generator-wasm-recipe-tests")
        .appendingPathComponent(UUID().uuidString)
        .path
    )
    addTeardownBlock {
      try? FileManager.default.removeItem(atPath: tempRoot.string)
    }

    let targetSwiftPackagePath = tempRoot.appending("target-toolchain")
    // The Swift build installs other headers in `usr/include` too. The Swift SDK does not need them.
    try writeFile("", at: targetSwiftPackagePath.appending("usr/include/swift/ExecutorImpl.h"))
    if includesSwiftPlatform {
      try writeFile(
        "module SwiftPlatform { header \"SwiftPlatform.h\" }",
        at: targetSwiftPackagePath.appending("usr/include/SwiftPlatform/module.modulemap")
      )
    }

    let targetTriple = Triple("wasm32-unknown-wasip1")
    let recipe = createRecipe(targetTriple: targetTriple)
    let generator = try await SwiftSDKGenerator(
      bundleVersion: "0.0.1",
      targetTriple: targetTriple,
      artifactID: recipe.defaultArtifactID,
      sourceRoot: tempRoot.appending("source-root"),
      isIncremental: false,
      isVerbose: false,
      logger: logger
    )
    let toolchainDirPath = await generator.pathsConfiguration.toolchainDirPath
    try prepareToolchain?(toolchainDirPath)

    try await recipe.copySwiftPlatformHeaders(from: targetSwiftPackagePath, generator: generator)
    return toolchainDirPath
  }

  /// `SwiftPlatform` is copied, so that the `extern module SwiftPlatform` declaration in
  /// `usr/lib/swift/module.modulemap` resolves. Other target headers are not copied.
  func testCopiesSwiftPlatformHeaders() async throws {
    let toolchainDirPath = try await copySwiftPlatformHeaders(includesSwiftPlatform: true)
    XCTAssertEqual(
      try readFile(at: toolchainDirPath.appending("usr/include/SwiftPlatform/module.modulemap")),
      "module SwiftPlatform { header \"SwiftPlatform.h\" }"
    )
    XCTAssertFalse(fileExists(toolchainDirPath.appending("usr/include/swift/ExecutorImpl.h")))
  }

  /// A target Swift package without `usr/include/SwiftPlatform` is not an error.
  func testSkipsMissingSwiftPlatformHeaders() async throws {
    let toolchainDirPath = try await copySwiftPlatformHeaders(includesSwiftPlatform: false)
    XCTAssertFalse(fileExists(toolchainDirPath.appending("usr/include")))
  }

  /// Headers that are already in `usr/include` (for example from a host toolchain) stay.
  func testKeepsExistingHeaders() async throws {
    let toolchainDirPath = try await copySwiftPlatformHeaders(includesSwiftPlatform: true) {
      try self.writeFile("host", at: $0.appending("usr/include/swift/host.h"))
    }
    XCTAssertEqual(try readFile(at: toolchainDirPath.appending("usr/include/swift/host.h")), "host")
    XCTAssertEqual(
      try readFile(at: toolchainDirPath.appending("usr/include/SwiftPlatform/module.modulemap")),
      "module SwiftPlatform { header \"SwiftPlatform.h\" }"
    )
    XCTAssertFalse(fileExists(toolchainDirPath.appending("usr/include/swift/ExecutorImpl.h")))
  }

  /// The target `SwiftPlatform` replaces an existing one, because the target module maps refer to
  /// it. The copy does not nest one `SwiftPlatform` directory in the other.
  func testReplacesExistingSwiftPlatformHeaders() async throws {
    let toolchainDirPath = try await copySwiftPlatformHeaders(includesSwiftPlatform: true) {
      try self.writeFile("old", at: $0.appending("usr/include/SwiftPlatform/Old.h"))
    }
    XCTAssertEqual(
      try readFile(at: toolchainDirPath.appending("usr/include/SwiftPlatform/module.modulemap")),
      "module SwiftPlatform { header \"SwiftPlatform.h\" }"
    )
    XCTAssertFalse(fileExists(toolchainDirPath.appending("usr/include/SwiftPlatform/Old.h")))
    XCTAssertFalse(fileExists(toolchainDirPath.appending("usr/include/SwiftPlatform/SwiftPlatform")))
  }
}
