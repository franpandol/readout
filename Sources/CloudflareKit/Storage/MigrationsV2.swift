extension Migrator {
    static let v2 = """
    CREATE TABLE account (id TEXT PRIMARY KEY, name TEXT NOT NULL, type TEXT, updated_at REAL NOT NULL);
    CREATE TABLE zones (id TEXT PRIMARY KEY, name TEXT NOT NULL, status TEXT NOT NULL, paused INTEGER, plan TEXT, updated_at REAL NOT NULL);
    CREATE TABLE workers (name TEXT PRIMARY KEY, modified_on TEXT, updated_at REAL NOT NULL);
    CREATE TABLE section_status (section TEXT PRIMARY KEY, ok INTEGER NOT NULL, error TEXT, updated_at REAL NOT NULL);
    """
}
