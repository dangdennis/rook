## The tables that `Jobs` keeps, for your migrations. `Jobs.schema` is the same list.
JobTables :: [].{
	schema : List(Str)
	schema = [
		"CREATE TABLE rook_jobs (id TEXT PRIMARY KEY, trace TEXT NOT NULL, stage TEXT NOT NULL, input TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'pending', attempt INTEGER NOT NULL DEFAULT 0, generation INTEGER NOT NULL DEFAULT 0, available INTEGER NOT NULL, wait_key TEXT NOT NULL DEFAULT '', error TEXT NOT NULL DEFAULT '', created INTEGER NOT NULL, updated INTEGER NOT NULL) WITHOUT ROWID",
		"CREATE TABLE rook_signals (job TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(job,name)) WITHOUT ROWID",
		"CREATE INDEX rook_jobs_ready ON rook_jobs(available,id) WHERE state IN ('pending','running') AND wait_key=''",
		"CREATE INDEX rook_jobs_state ON rook_jobs(state,updated)",
	]
}
