import Foundation
import SQLite3

/// One value of a row, in the form it has in the database and in exported files.
nonisolated enum Value: Equatable {
  case null
  case bool(Bool)
  case int(Int)
  case real(Double)
  case text(String)

  var text: String? { if case .text(let v) = self { v } else { nil } }
  var bool: Bool? {
    switch self {
    case .bool(let v): v
    case .int(let v): v != 0
    default: nil
    }
  }
  var int: Int? {
    switch self {
    case .int(let v): v
    case .real(let v): Int(exactly: v)
    default: nil
    }
  }
  var real: Double? {
    switch self {
    case .int(let v): Double(v)
    case .real(let v): v
    default: nil
    }
  }
  /// Any fixed order works. It only has to be the same on every device.
  var rank: String {
    switch self {
    case .null: ""
    case .bool(let v): v ? "1" : "0"
    case .int(let v): "\(Double(v))"
    case .real(let v): "\(v)"
    case .text(let v): "t" + v
    }
  }
}
nonisolated extension Value: Codable {
  init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self = .null
    } else if let v = try? c.decode(Bool.self) {
      self = .bool(v)
    } else if let v = try? c.decode(Int.self) {
      self = .int(v)
    } else if let v = try? c.decode(Double.self) {
      self = .real(v)
    } else {
      self = .text(try c.decode(String.self))
    }
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let v): try c.encode(v)
    case .int(let v): try c.encode(v)
    case .real(let v): try c.encode(v)
    case .text(let v): try c.encode(v)
    }
  }
}

nonisolated struct DataError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// A thin layer over the SQLite library that comes with the system.
final class SQLite {
  private nonisolated(unsafe) var handle: OpaquePointer?
  private nonisolated(unsafe) var statements: [String: OpaquePointer] = [:]

  init(_ path: String) throws {
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
      let error = failure()
      close()
      throw error
    }
    sqlite3_busy_timeout(handle, 2000)
  }
  deinit { close() }
  nonisolated func close() {
    statements.values.forEach { sqlite3_finalize($0) }
    statements = [:]
    sqlite3_close_v2(handle)
    handle = nil
  }
  private func failure() -> DataError { DataError(String(cString: sqlite3_errmsg(handle))) }

  @discardableResult func run(_ sql: String, _ values: [Value] = []) throws -> [[String: Value]] {
    let statement: OpaquePointer
    if let ready = statements[sql] {
      statement = ready
    } else {
      var new: OpaquePointer?
      guard sqlite3_prepare_v2(handle, sql, -1, &new, nil) == SQLITE_OK, let new else {
        throw failure()
      }
      statements[sql] = new
      statement = new
    }
    defer {
      sqlite3_reset(statement)
      sqlite3_clear_bindings(statement)
    }
    // Tells SQLite to copy the text, as Swift only lends it for the call.
    let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (i, value) in values.enumerated() {
      let n = Int32(i + 1)
      let status =
        switch value {
        case .null: sqlite3_bind_null(statement, n)
        case .bool(let v): sqlite3_bind_int64(statement, n, v ? 1 : 0)
        case .int(let v): sqlite3_bind_int64(statement, n, Int64(v))
        case .real(let v): sqlite3_bind_double(statement, n, v)
        case .text(let v):
          sqlite3_bind_text(statement, n, v, Int32(v.utf8.count), copy)
        }
      guard status == SQLITE_OK else { throw failure() }
    }
    var rows: [[String: Value]] = []
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_DONE: return rows
      case SQLITE_ROW:
        var row: [String: Value] = [:]
        for i in 0..<sqlite3_column_count(statement) {
          let value: Value
          switch sqlite3_column_type(statement, i) {
          case SQLITE_INTEGER: value = .int(Int(sqlite3_column_int64(statement, i)))
          case SQLITE_FLOAT: value = .real(sqlite3_column_double(statement, i))
          case SQLITE_TEXT:
            let bytes = UnsafeRawBufferPointer(
              start: sqlite3_column_text(statement, i),
              count: Int(sqlite3_column_bytes(statement, i)))
            value = .text(String(decoding: bytes, as: UTF8.self))
          default: value = .null
          }
          row[String(cString: sqlite3_column_name(statement, i))] = value
        }
        rows.append(row)
      default: throw failure()
      }
    }
  }
  /// Applies everything or nothing.
  func transaction<T>(_ body: () throws -> T) throws -> T {
    try run("BEGIN IMMEDIATE")
    do {
      let result = try body()
      try run("COMMIT")
      return result
    } catch {
      _ = try? run("ROLLBACK")
      throw error
    }
  }
}
