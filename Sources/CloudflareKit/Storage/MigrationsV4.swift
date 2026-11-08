extension Migrator {
    static let v4 = """
    CREATE TABLE usage_windows (source TEXT NOT NULL, metric TEXT NOT NULL, span TEXT NOT NULL, value REAL NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (source, metric, span));
    CREATE TABLE usage_daily (date TEXT NOT NULL, source TEXT NOT NULL, metric TEXT NOT NULL, value REAL NOT NULL, PRIMARY KEY (date, source, metric));
    CREATE TABLE r2_storage (bucket TEXT PRIMARY KEY, payload_bytes INTEGER NOT NULL, metadata_bytes INTEGER NOT NULL, objects INTEGER NOT NULL, updated_at REAL NOT NULL);
    CREATE TABLE subscriptions (id TEXT PRIMARY KEY, name TEXT NOT NULL, price REAL NOT NULL, currency TEXT NOT NULL, frequency TEXT NOT NULL, state TEXT NOT NULL, period_end TEXT, updated_at REAL NOT NULL);
    CREATE TABLE invoices (id TEXT PRIMARY KEY, occurred_at TEXT NOT NULL, amount REAL NOT NULL, currency TEXT NOT NULL, status TEXT NOT NULL, updated_at REAL NOT NULL);
    """
}
