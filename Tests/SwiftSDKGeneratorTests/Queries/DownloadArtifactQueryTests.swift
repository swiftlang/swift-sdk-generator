//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Foundation
import Logging
import NIOCore
import NIOHTTP1
import SystemPackage
import Testing

@testable import Helpers
@testable import SwiftSDKGenerator

struct DownloadArtifactQueryTests {
  /// Writes part of a file, reports it as progress, and never finishes.
  private struct StalledHTTPClient: HTTPClientProtocol {
    let didStart: AsyncStream<Void>.Continuation

    static func with<Result: Sendable>(
      http1Only: Bool,
      _ body: @Sendable (any HTTPClientProtocol) async throws -> Result
    ) async throws -> Result {
      throw CancellationError()
    }

    func downloadFile(from url: URL, to path: FilePath) async throws {}

    func streamDownloadProgress(
      from url: URL,
      to path: FilePath
    ) -> AsyncThrowingStream<DownloadProgress, any Error> {
      AsyncThrowingStream { continuation in
        do {
          try Data("partial".utf8).write(to: URL(fileURLWithPath: path.string))
          continuation.yield(DownloadProgress(totalBytes: 100, receivedBytes: 7))
          self.didStart.yield()
        } catch {
          continuation.finish(throwing: error)
        }
      }
    }

    func get(url: String) async throws -> (status: HTTPResponseStatus, body: ByteBuffer?) {
      (.notFound, nil)
    }

    func head(url: String, headers: HTTPHeaders) async throws -> Bool { false }
  }

  @Test func cancelledDownloadIsNotCached() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloadArtifactQueryTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let logger = Logger(label: "DownloadArtifactQueryTests")
    let (started, didStart) = AsyncStream.makeStream(of: Void.self)
    let query = DownloadArtifactQuery(
      artifact: .init(
        remoteURL: URL(string: "https://example.com/artifact.tar.gz")!,
        localPath: FilePath(directory.appendingPathComponent("artifact.tar.gz").path),
        isPrebuilt: true
      ),
      httpClient: StalledHTTPClient(didStart: didStart),
      logger: logger
    )

    try await withQueryEngine(OSFileSystem(), logger, cacheLocation: .memory) { engine in
      let download = Task { try await engine[query] }
      for await _ in started { break }
      download.cancel()

      await #expect(throws: CancellationError.self) {
        _ = try await download.value
      }
    }
  }
}
