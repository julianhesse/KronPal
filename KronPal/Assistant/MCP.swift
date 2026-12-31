import Foundation

/// The Model Context Protocol, spoken over standard input and output with the AI app that started
/// this process. Tool calls are passed on to the open KronPal app, which owns the data.
struct MCP {
  typealias JSON = [String: Any]
  nonisolated static let version = "2026-07-28"
  /// Before 2026-07-28 a client opens with `initialize`. Many AI apps still do.
  static let handshakeVersions = ["2025-11-25", "2025-06-18", "2024-11-05"]
  private static let meta = "io.modelcontextprotocol/"

  /// Sends a tool call to the app and returns its answer.
  let call: (_ name: String, _ arguments: JSON) -> AssistantReply
  /// Set by the older handshake. Without it, every request has to name its protocol version.
  private var initialized = false
  init(call: @escaping (_ name: String, _ arguments: JSON) -> AssistantReply) { self.call = call }

  private struct Failure: Error {
    let code: Int
    let message: String
    var data: JSON?
  }

  /// The answer to one line of input, or nil when none is expected.
  mutating func respond(to line: String) -> String? {
    guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
      return encode(["id": NSNull(), "error": ["code": -32700, "message": "Invalid JSON"]])
    }
    guard let request = message as? JSON, request["jsonrpc"] as? String == "2.0",
      let method = request["method"] as? String,
      request["id"].map({ $0 is String || $0 is NSNumber }) ?? true
    else {
      return encode(["id": NSNull(), "error": ["code": -32600, "message": "Invalid request"]])
    }
    // Notifications have no id and get no answer.
    guard let id = request["id"] else { return nil }
    do {
      return encode(["id": id, "result": try result(method, request["params"] as? JSON ?? [:])])
    } catch let failure as Failure {
      var error: JSON = ["code": failure.code, "message": failure.message]
      error["data"] = failure.data
      return encode(["id": id, "error": error])
    } catch {
      return encode(["id": id, "error": ["code": -32603, "message": "Internal error"]])
    }
  }

  private mutating func result(_ method: String, _ params: JSON) throws -> JSON {
    let info = params["_meta"] as? JSON
    if let requested = info?[Self.meta + "protocolVersion"] {
      guard requested as? String == Self.version else {
        throw Failure(
          code: -32022, message: "Unsupported protocol version",
          data: ["supported": [Self.version] + Self.handshakeVersions, "requested": requested])
      }
      guard info?[Self.meta + "clientCapabilities"] is JSON else {
        throw Failure(code: -32602, message: "Missing client capabilities")
      }
    } else if !initialized, method != "initialize", method != "ping" {
      throw Failure(code: -32602, message: "Missing protocol version")
    }
    let server: JSON = ["name": "KronPal", "version": Self.appVersion]
    let cache: JSON = ["ttlMs": 300_000, "cacheScope": "public"]
    var result: JSON
    switch method {
    case "initialize":
      initialized = true
      let requested = params["protocolVersion"] as? String ?? ""
      return [
        "protocolVersion": Self.handshakeVersions.contains(requested)
          ? requested : Self.handshakeVersions[0],
        "capabilities": ["tools": JSON()], "serverInfo": server,
        "instructions": AssistantCatalog.instructions,
      ]
    case "ping": result = [:]
    case "server/discover":
      result = cache
      result["supportedVersions"] = [Self.version] + Self.handshakeVersions
      result["capabilities"] = ["tools": JSON()]
      result["instructions"] = AssistantCatalog.instructions
    case "tools/list":
      result = cache
      result["tools"] = AssistantCatalog.tools
    case "tools/call":
      let name = params["name"] as? String ?? ""
      guard AssistantCatalog.tools.contains(where: { $0["name"] as? String == name }) else {
        throw Failure(code: -32602, message: "Unknown tool: \(name)")
      }
      guard let arguments = (params["arguments"] ?? JSON()) as? JSON else {
        throw Failure(code: -32602, message: "arguments must be an object")
      }
      let reply = call(name, arguments)
      result = ["content": [["type": "text", "text": reply.text]], "isError": reply.isError]
    default: throw Failure(code: -32601, message: "Method not found: \(method)")
    }
    result["resultType"] = "complete"
    result["_meta"] = [Self.meta + "serverInfo": server]
    return result
  }

  private static var appVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
  }
  private func encode(_ message: JSON) -> String {
    var message = message
    message["jsonrpc"] = "2.0"
    let data = try! JSONSerialization.data(
      withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
  }
}

/// What the AI is told about KronPal and its tools.
enum AssistantCatalog {
  static let instructions = """
    KronPal plans the user's tasks on a calendar. Look things up first: list_projects for ids and \
    get_agenda for free time. Plan into the free slots. Days work best with at most 80% of the \
    working hours planned. That is a gentle recommendation, never a limit, so follow the user if \
    they want more. All times are in the user's local time. The user can undo each change in \
    KronPal with Command-Z, until KronPal is closed. Those steps start with "AI:" in the Edit menu.
    """
  private typealias JSON = [String: Any]
  private static func text(_ about: String) -> JSON { ["type": "string", "description": about] }
  private static func number(_ about: String, _ low: Int, _ high: Int) -> JSON {
    ["type": "integer", "description": about, "minimum": low, "maximum": high]
  }
  private static func flag(_ about: String) -> JSON { ["type": "boolean", "description": about] }
  private static func object(_ properties: JSON, required: [String] = []) -> JSON {
    [
      "type": "object", "properties": properties, "required": required,
      "additionalProperties": false,
    ]
  }
  private static func list(_ item: JSON, _ about: String, _ low: Int, _ high: Int) -> JSON {
    ["type": "array", "description": about, "items": item, "minItems": low, "maxItems": high]
  }
  /// `changes` is for tools that can alter what is there already, not just add to it.
  private static func tool(
    _ name: String, _ title: String, _ about: String, reads: Bool, changes: Bool, _ input: JSON
  ) -> JSON {
    [
      "name": name, "title": title, "description": about, "inputSchema": input,
      "annotations": [
        "readOnlyHint": reads, "destructiveHint": changes, "openWorldHint": false,
      ],
    ]
  }
  private static let taskFields: JSON = [
    "title": [
      "type": "string", "maxLength": AssistantTools.titleLimit,
      "description": "Short name of the task in one line. Details belong in notes",
    ] as JSON,
    "estimate_minutes": number("Expected effort. 30 if left out", 1, 1440),
    "start": text("Local start time like 2026-12-24T14:00. Leave out to keep it unscheduled"),
    "deadline": text("Date like 2026-12-24"),
    "notes": text("Details as plain text, such as an address, a link or the reason"),
    "tags": list(
      ["type": "string"], "Names without #. Prefer those from list_projects over new ones", 0,
      AssistantTools.tagLimit),
    "important": flag("Only for what clearly matters more than the rest"),
  ]
  static func schema(of tool: String) -> [String: Any]? {
    tools.first { $0["name"] as? String == tool }?["inputSchema"] as? [String: Any]
  }
  static let tools: [[String: Any]] = [
    tool(
      "list_projects", "List projects",
      "Lists all projects with their groups, deadline and progress, and the tags in use. Archived "
        + "projects and groups are left out, here and in the other tools. Only get_agenda still "
        + "shows what was finished in them.", reads: true, changes: false, object([:])),
    tool(
      "list_tasks", "List tasks",
      "Lists tasks. Shows open tasks unless status says otherwise. Tasks with repeats are habits: "
        + "they stay open and start over each time they are done. Their health_percent falls from "
        + "100 to 0 until next_due.", reads: true, changes: false,
      object([
        "project_id": text("Only tasks of this project"),
        "status": ["type": "string", "enum": ["open", "done", "all"]] as JSON,
        "unscheduled_only": flag("Only tasks without a time on the calendar"),
        "needs_attention_only": flag(
          "Only tasks that are overdue or untouched for three weeks, and habits that are nearly due"),
        "search": text(
          "Only tasks whose title or tags contain this, or their notes if the user shares them"),
        "tag": text("Only tasks with this tag"),
        "include_notes": flag(
          "Adds the notes of tasks marked with has_notes, if the user shares them"),
        "limit": number("Most tasks to return. 200 if left out", 1, 500),
      ])),
    tool(
      "get_agenda", "Get agenda",
      "Shows scheduled tasks, events, planned time and free slots within working hours for each "
        + "day. Events may appear only as Busy. Items of type project_time are reserved for the "
        + "tasks of that project or group, so plan those tasks there.", reads: true, changes: false,
      object([
        "from": text("First date, like 2026-12-24. Today if left out"),
        "days": number("How many days. 7 if left out", 1, 31),
      ])),
    tool(
      "create_tasks", "Create tasks",
      "Creates one or more tasks, optionally with subtasks and a time on the calendar. Create "
        + "related tasks in one call, so the user can undo them together. At most "
        + "\(AssistantTools.createLimit) tasks per call, counting subtasks.", reads: false,
      changes: false,
      object(
        [
          "tasks": list(
            object(
              taskFields.merging(
                [
                  "project_id": text("Project to add it to"),
                  "group_id": text("Group in the project. The first group if left out"),
                  "parent_id": text("Existing task to add it to as a subtask"),
                  "subtasks": list(
                    object(taskFields, required: ["title"]), "Smaller steps of this task", 0, 50),
                ], uniquingKeysWith: { first, _ in first }), required: ["title"]),
            "The tasks to create", 1, 100)
        ], required: ["tasks"])),
    tool(
      "schedule_tasks", "Schedule tasks",
      "Puts existing open tasks on the calendar, moves them or takes them off again. Make related "
        + "changes in one call, so the user can undo them together.", reads: false, changes: true,
      object(
        [
          "changes": list(
            object(
              [
                "task_id": text("The task to change"),
                "start": [
                  "type": ["string", "null"],
                  "description":
                    "Local start time like 2026-12-24T14:00, or null to take it off the calendar",
                ] as JSON,
                "minutes": number(
                  "Length on the calendar. Unchanged if left out, which is the estimate at first",
                  1, 1440),
              ], required: ["task_id", "start"]), "The tasks to schedule", 1, 100)
        ], required: ["changes"])),
  ]
}
