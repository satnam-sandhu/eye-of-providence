import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite persistence for the optional long-term history: 5-minute rollups
/// (kept 30 days on disk, last 7 days loaded into memory) and alert events.
/// Timestamps stored here are wall-clock (epoch seconds) so they survive
/// reboots; the in-memory history uses monotonic uptime seconds.
public final class HistoryDatabase {
    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "eyeofprovidence.historydb", qos: .utility)

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        let directory = base.appending(path: "Eye of Providence", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "history.sqlite")
    }

    public init?(path: String) {
        guard sqlite3_open(path, &handle) == SQLITE_OK else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        _ = exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        _ = exec("""
        CREATE TABLE IF NOT EXISTS rollups (
            metric TEXT NOT NULL, bucket INTEGER NOT NULL, mean REAL NOT NULL,
            peak REAL NOT NULL, count INTEGER NOT NULL, PRIMARY KEY (metric, bucket)
        );
        """)
        _ = exec("""
        CREATE TABLE IF NOT EXISTS events (
            id TEXT PRIMARY KEY, rule TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,
            level INTEGER NOT NULL, firedAt REAL NOT NULL, clearedAt REAL
        );
        """)
    }

    deinit {
        sqlite3_close(handle)
    }

    /// Saves completed 5-minute rollups newer than the per-metric wall-clock
    /// watermark. Returns updated watermarks through `lastSaved`.
    public func saveNewRollups(
        store: HistoryStore,
        uptimeNow: TimeInterval,
        wallNow: TimeInterval,
        lastSaved: inout [String: TimeInterval]
    ) {
        queue.sync {
            let nowBucket = (wallNow / 300.0).rounded(.down) * 300.0
            guard let insert = prepare("INSERT OR REPLACE INTO rollups (metric, bucket, mean, peak, count) VALUES (?, ?, ?, ?, ?);") else { return }
            defer { sqlite3_finalize(insert) }
            _ = exec("BEGIN IMMEDIATE;")
            for (name, series) in store.fiveMinuteSeries() {
                let watermark = lastSaved[name] ?? -.infinity
                var newest = watermark
                for rollup in series.fiveMinuteRollups where rollup.bucketStart + 300 <= uptimeNow + 1 {
                    let wallBucket = ((wallNow + (rollup.bucketStart - uptimeNow)) / 300.0).rounded(.down) * 300.0
                    guard wallBucket > watermark, wallBucket <= nowBucket + 300 else { continue }
                    sqlite3_reset(insert)
                    sqlite3_clear_bindings(insert)
                    sqlite3_bind_text(insert, 1, name, -1, sqliteTransient)
                    sqlite3_bind_int64(insert, 2, Int64(wallBucket))
                    sqlite3_bind_double(insert, 3, rollup.mean)
                    sqlite3_bind_double(insert, 4, rollup.peak)
                    sqlite3_bind_int(insert, 5, Int32(rollup.count))
                    if sqlite3_step(insert) == SQLITE_DONE { newest = max(newest, wallBucket) }
                }
                lastSaved[name] = newest
            }
            if let prune = prepare("DELETE FROM rollups WHERE bucket < ?;") {
                sqlite3_bind_int64(prune, 1, Int64(nowBucket - 30 * 86_400))
                sqlite3_step(prune)
                sqlite3_finalize(prune)
            }
            _ = exec("COMMIT;")
        }
    }

    /// Loads persisted rollups with wall bucket >= `wallTime`, grouped by metric, oldest first.
    public func loadRollups(since wallTime: TimeInterval) -> [String: [RollupSample]] {
        queue.sync {
            var result: [String: [RollupSample]] = [:]
            guard let statement = prepare("SELECT metric, bucket, mean, peak, count FROM rollups WHERE bucket >= ? ORDER BY bucket ASC;") else { return result }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(wallTime))
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let namePointer = sqlite3_column_text(statement, 0) else { continue }
                let name = String(cString: namePointer)
                let rollup = RollupSample(
                    bucketStart: Double(sqlite3_column_int64(statement, 1)),
                    mean: sqlite3_column_double(statement, 2),
                    peak: sqlite3_column_double(statement, 3),
                    count: Int(sqlite3_column_int(statement, 4))
                )
                result[name, default: []].append(rollup)
            }
            return result
        }
    }

    /// Replaces the stored event log (events carry wall-clock timestamps here).
    public func replaceEvents(_ events: [AlertEvent]) {
        queue.sync {
            _ = exec("BEGIN IMMEDIATE;")
            _ = exec("DELETE FROM events;")
            if let insert = prepare("INSERT OR REPLACE INTO events (id, rule, title, body, level, firedAt, clearedAt) VALUES (?, ?, ?, ?, ?, ?, ?);") {
                for event in events {
                    sqlite3_reset(insert)
                    sqlite3_clear_bindings(insert)
                    sqlite3_bind_text(insert, 1, event.id, -1, sqliteTransient)
                    sqlite3_bind_text(insert, 2, event.rule.rawValue, -1, sqliteTransient)
                    sqlite3_bind_text(insert, 3, event.title, -1, sqliteTransient)
                    sqlite3_bind_text(insert, 4, event.body, -1, sqliteTransient)
                    sqlite3_bind_int(insert, 5, Int32(event.level.rawValue))
                    sqlite3_bind_double(insert, 6, event.firedAt)
                    if let cleared = event.clearedAt {
                        sqlite3_bind_double(insert, 7, cleared)
                    } else {
                        sqlite3_bind_null(insert, 7)
                    }
                    sqlite3_step(insert)
                }
                sqlite3_finalize(insert)
            }
            _ = exec("COMMIT;")
        }
    }

    public func loadEvents() -> [AlertEvent] {
        queue.sync {
            var result: [AlertEvent] = []
            guard let statement = prepare("SELECT id, rule, title, body, level, firedAt, clearedAt FROM events ORDER BY firedAt ASC;") else { return result }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let idC = sqlite3_column_text(statement, 0),
                      let ruleC = sqlite3_column_text(statement, 1),
                      let titleC = sqlite3_column_text(statement, 2),
                      let bodyC = sqlite3_column_text(statement, 3),
                      let rule = AlertRule(rawValue: String(cString: ruleC))
                else { continue }
                let level = StatusLevel(rawValue: Int(sqlite3_column_int(statement, 4))) ?? .elevated
                let fired = sqlite3_column_double(statement, 5)
                let cleared: TimeInterval? = sqlite3_column_type(statement, 6) == SQLITE_NULL
                    ? nil
                    : sqlite3_column_double(statement, 6)
                result.append(AlertEvent(
                    id: String(cString: idC),
                    rule: rule,
                    title: String(cString: titleC),
                    body: String(cString: bodyC),
                    level: level,
                    firedAt: fired,
                    clearedAt: cleared
                ))
            }
            return result
        }
    }

    private func exec(_ sql: String) -> Bool {
        sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var statement: OpaquePointer?
        return sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK ? statement : nil
    }
}
