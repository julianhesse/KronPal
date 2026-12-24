import Foundation

/// The app's answer to one tool call.
struct AssistantReply: Codable, Equatable {
  var text: String
  var isError = false
}

extension AssistantTools {
  /// Answers a request sent through the link: a JSON object with a tool name and its arguments.
  func answer(_ request: Data) -> Data {
    let reply: AssistantReply
    do {
      guard let json = try JSONSerialization.jsonObject(with: request) as? JSON,
        let name = json["name"] as? String
      else { throw AssistantError("Invalid request") }
      let result = try JSONSerialization.data(
        withJSONObject: call(name, json["arguments"] as? JSON ?? [:]),
        options: [.sortedKeys, .withoutEscapingSlashes])
      reply = AssistantReply(text: String(decoding: result, as: UTF8.self))
    } catch { reply = AssistantReply(text: error.localizedDescription, isError: true) }
    return try! JSONEncoder().encode(reply)
  }
}

#if os(macOS)
  /// Connects the process an AI app starts (`KronPal --mcp`) with the open KronPal app, through a
  /// socket inside the app's own container. Nothing is reachable from the network. Each connection
  /// carries one request line and one response line.
  nonisolated enum AssistantLink {
    /// Socket paths can only be about 100 characters long, so this stays near the container's root.
    static func path(_ args: [String] = CommandLine.arguments) -> String {
      let name = "KronPal.sock"
      if let i = args.firstIndex(of: "--data-dir"), i + 1 < args.count {
        return URL(fileURLWithPath: args[i + 1]).appending(path: name).path
      }
      return URL.libraryDirectory.appending(path: name).path
    }

    /// Runs as the AI app's server until it closes the input.
    @MainActor static func runServer() -> Never {
      let path = path()
      var server = MCP { name, arguments in
        guard
          let request = try? JSONSerialization.data(
            withJSONObject: ["name": name, "arguments": arguments]),
          let data = send(request, to: path),
          let reply = try? JSONDecoder().decode(AssistantReply.self, from: data)
        else {
          return AssistantReply(
            text: "KronPal did not answer. Ask the user to open KronPal, then check the plan "
              + "before repeating a change.", isError: true)
        }
        return reply
      }
      while let line = readLine() {
        guard !line.isEmpty, let answer = server.respond(to: line) else { continue }
        FileHandle.standardOutput.write(Data((answer + "\n").utf8))
      }
      exit(0)
    }

    /// Answers requests on the main thread, one after another, for as long as the app runs.
    @discardableResult
    static func listen(at path: String, answer: @escaping @MainActor (Data) -> Data) -> Bool {
      let server = socket(AF_UNIX, SOCK_STREAM, 0)
      guard server >= 0 else { return false }
      // Left behind when the app did not quit normally.
      unlink(path)
      guard withAddress(path, { bind(server, $0, $1) }) == 0, chmod(path, 0o600) == 0,
        Darwin.listen(server, 8) == 0
      else {
        close(server)
        return false
      }
      Thread.detachNewThread {
        while true {
          let client = accept(server, nil, nil)
          guard client >= 0 else {
            usleep(100_000)
            continue
          }
          configure(client, timeout: 5)
          if let request = readMessage(client) {
            let reply = DispatchQueue.main.sync { MainActor.assumeIsolated { answer(request) } }
            writeMessage(client, reply)
          }
          close(client)
        }
      }
      return true
    }

    static func send(_ request: Data, to path: String) -> Data? {
      let client = socket(AF_UNIX, SOCK_STREAM, 0)
      guard client >= 0 else { return nil }
      defer { close(client) }
      configure(client, timeout: 30)
      guard withAddress(path, { connect(client, $0, $1) }) == 0, writeMessage(client, request)
      else { return nil }
      return readMessage(client)
    }

    private static func withAddress(
      _ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Int32 {
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      let bytes = Array(path.utf8)
      guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
      withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
      return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
    }
    private static func configure(_ fd: Int32, timeout seconds: Int) {
      var time = timeval(tv_sec: seconds, tv_usec: 0)
      let size = socklen_t(MemoryLayout<timeval>.size)
      setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, size)
      setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, size)
      // Without this, the other side hanging up would end the whole app.
      var on: Int32 = 1
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }
    /// JSON never contains a raw line break, so one ends the message.
    private static func readMessage(_ fd: Int32) -> Data? {
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 65536)
      while data.count < 16_000_000 {
        let count = read(fd, &buffer, buffer.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { return nil }
        data.append(contentsOf: buffer[..<count])
        if data.last == 10 { return data.dropLast() }
      }
      return nil
    }
    @discardableResult private static func writeMessage(_ fd: Int32, _ message: Data) -> Bool {
      (message + [10]).withUnsafeBytes { bytes in
        var sent = 0
        while sent < bytes.count {
          let count = write(fd, bytes.baseAddress! + sent, bytes.count - sent)
          if count < 0, errno == EINTR { continue }
          guard count > 0 else { return false }
          sent += count
        }
        return true
      }
    }
  }
#endif
