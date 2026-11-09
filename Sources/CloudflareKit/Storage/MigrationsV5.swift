extension Migrator {
    static let v5 = """
    CREATE TABLE ai_models (model TEXT PRIMARY KEY, neurons REAL NOT NULL, requests INTEGER NOT NULL, input_tokens INTEGER NOT NULL, output_tokens INTEGER NOT NULL, inference_ms INTEGER NOT NULL, updated_at REAL NOT NULL);
    CREATE TABLE ai_breakdown (kind TEXT NOT NULL, key TEXT NOT NULL, neurons REAL NOT NULL, requests INTEGER NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (kind, key));
    CREATE TABLE ai_hourly (hour TEXT PRIMARY KEY, neurons REAL NOT NULL, updated_at REAL NOT NULL);
    """
}
