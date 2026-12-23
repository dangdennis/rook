import pf.Env
import Server

Psql :: [].{

	query! : List((Str, Str)), Str => Try(Str, Str)
	query! = |env, sql| run!([], env, sql)

	query_at! : Str, Str => Try(Str, Str)
	query_at! = |url, sql| run!(["-d", url], [], sql)
}

run! = |target, env, sql| {
	program = Env.var_str!("PSQL") ?? "psql"
	output = Server.run!(program, target.concat(["-X", "-w", "-qAt", "-v", "ON_ERROR_STOP=1", "-c", sql]), env, 10)?
	if output.status != Exited(0) {
		return Err("psql failed on ${sql}: ${Str.from_utf8_lossy(output.stderr_bytes)}")
	}
	Ok(Str.from_utf8_lossy(output.stdout_bytes).trim())
}
