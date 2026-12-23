import sql.Postgres

PgLedger :: [].{
	Key : { run : Str, step : Str }

	Outcome : [Applied(Str), Replayed(Str), InputConflict, InvalidKey]

	schema = [
		"CREATE TABLE rook_steps (run TEXT NOT NULL, step TEXT NOT NULL, input TEXT NOT NULL, result TEXT NOT NULL, PRIMARY KEY(run,step))",
		apply_function,
	]

	run! : Postgres, Key, Str, Str, Str => Try(Outcome, Postgres.Error)
	run! = |db, key, fingerprint, action, payload_json| {
		if key.run.is_empty() or key.step.is_empty() or key.run.to_utf8().len() > 256 or key.step.to_utf8().len() > 256 {
			return Ok(InvalidKey)
		}
		rows : List({ outcome : Str, value : Str })
		rows = db.query!("SELECT r.outcome, r.value FROM jsonb_to_record(rook_step_apply(${key.run}::text, ${key.step}::text, ${fingerprint}::text, ${action}::text, ${payload_json}::jsonb)) AS r(outcome text, value text)")?
		row = match rows {
			[entry] => entry
			_ => return Err(Committed(UnexpectedOutput))
		}
		match row.outcome {
			"applied" => Ok(Applied(row.value))
			"replayed" => Ok(Replayed(row.value))
			"conflict" => Ok(InputConflict)
			_ => Err(Committed(UnexpectedOutput))
		}
	}
}

apply_function =
	\\CREATE FUNCTION rook_step_apply(p_run text, p_step text, fingerprint text, action text, payload jsonb)
	\\RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER AS $fn$
	\\DECLARE v text; recorded text;
	\\BEGIN
	\\  INSERT INTO rook_steps(run,step,input,result) VALUES (p_run,p_step,fingerprint,'') ON CONFLICT DO NOTHING;
	\\  IF FOUND THEN
	\\    EXECUTE action INTO STRICT v USING payload;
	\\    IF v IS NULL THEN RAISE EXCEPTION 'action returned null'; END IF;
	\\    UPDATE rook_steps SET result = v WHERE run = p_run AND step = p_step;
	\\    RETURN jsonb_build_object('outcome','applied','value',v);
	\\  END IF;
	\\  SELECT input,result INTO STRICT recorded,v FROM rook_steps WHERE run = p_run AND step = p_step;
	\\  RETURN jsonb_build_object('outcome',CASE WHEN recorded = fingerprint THEN 'replayed' ELSE 'conflict' END,'value',v);
	\\END $fn$
