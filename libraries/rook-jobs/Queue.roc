import sql.SQLite

## The SQL that finds and claims due jobs, shared by `Jobs` and `Runner`.
Queue :: [].{

	## The job that has been due longest and waits for no signal.
	due =
		\\SELECT id FROM rook_jobs
		\\WHERE state IN ('pending','running') AND wait_key='' AND available<=:now
		\\ORDER BY available,id LIMIT 1

	## Lease the `due` job until `:until`, counting one more attempt.
	claim =
		\\UPDATE rook_jobs
		\\SET state='running',available=:until,generation=generation+1,attempt=attempt+1,updated=:now
		\\WHERE id=(${due})
		\\RETURNING id,trace,stage,input,attempt,generation

	## Run a query that returns at most one id. True when it returned one.
	returned_id! = |connection, query, params| {
		id : [Some(Str), None]
		id = SQLite.query(query).optional!(connection, params)?
		Ok(id != None)
	}
}
