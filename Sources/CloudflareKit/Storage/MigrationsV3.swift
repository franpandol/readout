extension Migrator {
    static let v3 = """
    CREATE TABLE pages_projects (name TEXT PRIMARY KEY, subdomain TEXT, deploy_status TEXT, deploy_env TEXT, deploy_url TEXT, deploy_at TEXT, updated_at REAL NOT NULL);
    CREATE TABLE tunnels (id TEXT PRIMARY KEY, name TEXT NOT NULL, status TEXT NOT NULL, updated_at REAL NOT NULL);
    CREATE TABLE r2_buckets (name TEXT PRIMARY KEY, created_at TEXT, updated_at REAL NOT NULL);
    CREATE TABLE d1_databases (id TEXT PRIMARY KEY, name TEXT NOT NULL, file_size INTEGER, num_tables INTEGER, updated_at REAL NOT NULL);
    CREATE TABLE kv_namespaces (id TEXT PRIMARY KEY, title TEXT NOT NULL, updated_at REAL NOT NULL);
    """
}
