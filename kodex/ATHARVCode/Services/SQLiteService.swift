import Foundation
import SQLite3

struct SQLExecutionResult {
    let columns: [String]
    let rows: [[String]]
    let messages: [String]
    let error: String?
    let elapsed: TimeInterval

    var formattedText: String {
        if let error { return "SQL ERROR\n\(error)\n\nCompleted before error:\n\(messages.joined(separator: "\n"))" }
        var output = messages.joined(separator: "\n")
        if !columns.isEmpty {
            if !output.isEmpty { output += "\n\n" }
            output += columns.joined(separator: " | ") + "\n"
            output += String(repeating: "─", count: min(120, max(12, columns.joined(separator: " | ").count))) + "\n"
            output += rows.map { $0.joined(separator: " | ") }.joined(separator: "\n")
            output += "\n\(rows.count) row(s) returned"
        }
        output += "\nFinished in \(String(format: "%.3f", elapsed))s"
        return output
    }
}

enum SQLiteService {
    static let databaseName = "ATHARV.sqlite"

    static func databaseURL(in projectDirectory: URL) -> URL {
        projectDirectory.appendingPathComponent(databaseName)
    }

    static func execute(_ script: String, in projectDirectory: URL) -> SQLExecutionResult {
        let started = Date()
        let dbURL = databaseURL(in: projectDirectory)
        var database: OpaquePointer?
        let openResult = sqlite3_open_v2(dbURL.path, &database,
                                         SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard openResult == SQLITE_OK, let db = database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open database"
            if let database { sqlite3_close(database) }
            return SQLExecutionResult(columns: [], rows: [], messages: [], error: message, elapsed: Date().timeIntervalSince(started))
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 3000)

        var columns: [String] = []
        var rows: [[String]] = []
        var messages: [String] = []
        var firstError: String?
        var cursor = script.startIndex

        while cursor < script.endIndex {
            let remaining = String(script[cursor...])
            var statement: OpaquePointer?
            var consumedBytes = 0
            let prepareStatus = remaining.withCString { cString -> Int32 in
                var tail: UnsafePointer<CChar>?
                let status = sqlite3_prepare_v2(db, cString, -1, &statement, &tail)
                if let tail { consumedBytes = cString.distance(to: tail) }
                return status
            }
            guard prepareStatus == SQLITE_OK else {
                firstError = String(cString: sqlite3_errmsg(db)); break
            }
            guard consumedBytes > 0 else { break }
            let startOffset = script.utf8.distance(from: script.utf8.startIndex, to: cursor)
            let nextUTF8 = script.utf8.index(script.utf8.startIndex, offsetBy: startOffset + consumedBytes)
            guard let nextCursor = nextUTF8.samePosition(in: script) else { break }
            defer { if let statement { sqlite3_finalize(statement) } }
            cursor = nextCursor
            guard let stmt = statement else { continue } // whitespace or SQL comments

            let count = Int(sqlite3_column_count(stmt))
            let statementColumns = (0..<count).map { index -> String in
                guard let name = sqlite3_column_name(stmt, Int32(index)) else { return "Column \(index + 1)" }
                return String(cString: name)
            }
            var statementRows: [[String]] = []
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                let row = (0..<count).map { index -> String in
                    if sqlite3_column_type(stmt, Int32(index)) == SQLITE_NULL { return "NULL" }
                    guard let value = sqlite3_column_text(stmt, Int32(index)) else { return "" }
                    return String(cString: value)
                }
                statementRows.append(row)
                step = sqlite3_step(stmt)
            }
            if step != SQLITE_DONE {
                firstError = String(cString: sqlite3_errmsg(db))
            } else if count > 0 {
                columns = statementColumns
                rows = statementRows
                messages.append("Query OK • \(statementRows.count) row(s)")
            } else {
                messages.append("Command OK • \(sqlite3_changes(db)) row(s) changed")
            }
            if firstError != nil { break }
        }
        return SQLExecutionResult(columns: columns, rows: rows, messages: messages,
                                  error: firstError, elapsed: Date().timeIntervalSince(started))
    }

}
