import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class Store: @unchecked Sendable {
    let path: String
    private var db: OpaquePointer?
    private let lock = NSLock()

    init(path: String) throws {
        self.path = path
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        lock.lock()
        defer { lock.unlock() }
        let rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK else { throw NSError(domain: "PowerTrack", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: "SQLite 打开失败"]) }
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA auto_vacuum=INCREMENTAL;")
        try exec("""
        CREATE TABLE IF NOT EXISTS events (
            ts INTEGER NOT NULL, type TEXT NOT NULL, source TEXT NOT NULL,
            battery INTEGER NOT NULL DEFAULT -1, approx INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (ts, type, source)
        );
        CREATE INDEX IF NOT EXISTS idx_events_ts ON events(ts);
        CREATE TABLE IF NOT EXISTS cycles (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            kind TEXT NOT NULL DEFAULT 'batt',
            start_ts INTEGER NOT NULL UNIQUE, end_ts INTEGER,
            start_battery INTEGER NOT NULL DEFAULT -1, end_battery INTEGER NOT NULL DEFAULT -1,
            usage_sec INTEGER NOT NULL DEFAULT 0, screen_sec INTEGER NOT NULL DEFAULT 0,
            approx INTEGER NOT NULL DEFAULT 0, note TEXT
        );
        """)
        // 兼容旧库：cycles 为可重建的缓存表，缺失 kind 列时补齐
        var hasKind = false
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(cycles);", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if String(cString: sqlite3_column_text(stmt, 1)) == "kind" { hasKind = true }
            }
            sqlite3_finalize(stmt)
        }
        if !hasKind { try exec("ALTER TABLE cycles ADD COLUMN kind TEXT NOT NULL DEFAULT 'batt';") }
    }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw NSError(domain: "PowerTrack", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    func insertEvent(_ e: PTEvent) {
        lock.lock(); defer { lock.unlock() }
        let sql = "INSERT OR IGNORE INTO events(ts,type,source,battery,approx) VALUES(?,?,?,?,?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(e.ts))
        sqlite3_bind_text(stmt, 2, e.type, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, e.source, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 4, Int32(e.battery))
        sqlite3_bind_int(stmt, 5, Int32(e.approx ? 1 : 0))
        sqlite3_step(stmt)
    }

    func events(sinceTs: Int = 0) -> [PTEvent] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        let sql = "SELECT ts,type,source,battery,approx FROM events WHERE ts >= ? ORDER BY ts ASC, source ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(sinceTs))
        var out: [PTEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let ts = Int(sqlite3_column_int64(stmt, 0))
            let type = String(cString: sqlite3_column_text(stmt, 1))
            let src = String(cString: sqlite3_column_text(stmt, 2))
            let bat = Int(sqlite3_column_int(stmt, 3))
            let approx = sqlite3_column_int(stmt, 4) != 0
            out.append(PTEvent(ts: ts, type: type, source: src, battery: bat, approx: approx))
        }
        return out
    }

    func latestEventTs() -> Int {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT MAX(ts) FROM events;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    func saveCycles(_ cycles: [PTCycle]) {
        lock.lock(); defer { lock.unlock() }
        do {
            try exec("BEGIN IMMEDIATE;")
            try exec("DELETE FROM cycles;")
            for c in cycles {
                var stmt: OpaquePointer?
                let sql = "INSERT INTO cycles(kind,start_ts,end_ts,start_battery,end_battery,usage_sec,screen_sec,approx,note) VALUES(?,?,?,?,?,?,?,?,?);"
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
                sqlite3_bind_text(stmt, 1, c.kind, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(stmt, 2, Int64(c.startTs))
                if let e = c.endTs { sqlite3_bind_int64(stmt, 3, Int64(e)) } else { sqlite3_bind_null(stmt, 3) }
                sqlite3_bind_int(stmt, 4, Int32(c.startBattery))
                sqlite3_bind_int(stmt, 5, Int32(c.endBattery))
                sqlite3_bind_int(stmt, 6, Int32(c.usageSec))
                sqlite3_bind_int(stmt, 7, Int32(c.screenSec))
                sqlite3_bind_int(stmt, 8, Int32(c.approx ? 1 : 0))
                sqlite3_bind_text(stmt, 9, c.note, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
        }
    }

    func pruneEvents(beforeTs: Int) {
        lock.lock(); defer { lock.unlock() }
        do {
            try exec("BEGIN IMMEDIATE;")
            try exec("DELETE FROM events WHERE ts < \(beforeTs);")
            try exec("COMMIT;")
            try exec("PRAGMA incremental_vacuum(100);")
        } catch {
            try? exec("ROLLBACK;")
        }
    }

    func checkpointIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        try? exec("PRAGMA wal_checkpoint(TRUNCATE);")
    }
}
