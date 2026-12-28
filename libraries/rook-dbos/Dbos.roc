import sql.Postgres
import sql.Statement

## Compose DBOS operations with application writes in PostgreSQL.
Dbos :: [].{

	## `Default` lets DBOS select the application version.
	Workflow(arg) : { name : Str, queue : Str, id : Str, application : [Default, Named(Str)], args : List(arg) }

	## A message to a workflow, sent as JSON.
	Message(payload) : { workflow_id : Str, id : Str, topic : Str, payload : payload }

	enqueue_statement : Workflow(_) -> Try(Statement, Postgres.Error)
	enqueue_statement = |work| {
		application = match work.application {
			Default => ""
			Named(name) if !bad_key(name) => name
			Named(_) => return Err(InvalidInput)
		}
		if bad_key(work.id) or bad_key(work.name) or bad_key(work.queue) {
			return Err(InvalidInput)
		}
		args = Json.to_str_try(work.args) ? |_| InvalidInput
		Ok("SELECT dbos.enqueue_workflow(workflow_name => ${work.name}::text, queue_name => ${work.queue}::text, positional_args => ARRAY(SELECT value FROM json_array_elements(${args}::json)), workflow_id => ${work.id}::text, application_name => NULLIF(${application}::text, ''))")
	}

	send_statement : Message(_) -> Try(Statement, Postgres.Error)
	send_statement = |msg| {
		if bad_key(msg.id) or bad_key(msg.workflow_id) or msg.topic.count_utf8_bytes() > 512 {
			return Err(InvalidInput)
		}
		payload = Json.to_str_try(msg.payload) ? |_| InvalidInput
		Ok("SELECT dbos.send_message(${msg.workflow_id}::text, ${payload}::json, ${msg.topic}::text, ${msg.id}::text)")
	}

	enqueue! : Postgres, Workflow(_) => Try(Str, Postgres.Error)
	enqueue! = |db, work| {
		rows : List({ enqueue_workflow : Str })
		rows = db.query!(enqueue_statement(work)?)?
		if rows == [{ enqueue_workflow: work.id }] {
			Ok(work.id)
		} else {
			Err(Committed(UnexpectedOutput))
		}
	}

	send! : Postgres, Message(_) => Try({}, Postgres.Error)
	send! = |db, msg| {
		_rows : List({})
		_rows = db.query!(send_statement(msg)?)?
		Ok({})
	}

	enqueue_and_send! : Postgres, Workflow(_), Message(_) => Try({}, Postgres.Error)
	enqueue_and_send! = |db, work, msg| {
		if work.id != msg.workflow_id {
			return Err(InvalidInput)
		}
		_rows : List({})
		_rows = db.transaction!([enqueue_statement(work)?, send_statement(msg)?])?
		Ok({})
	}
}

bad_key : Str -> Bool
bad_key = |key| key.is_empty() or key.count_utf8_bytes() > 512

expect bad_key("") and bad_key(Str.repeat("k", 513)) and !bad_key(Str.repeat("k", 512)) and !bad_key("w1")

expect {
	work = { name: "roc_increment", queue: "jobs", id: "w1", application: Default, args: [7.I64] }
	match Dbos.enqueue_statement(work) {
		Ok(statement) => statement.params() == ["roc_increment", "jobs", "[7]", "w1", ""]
		Err(_) => False
	}
}

expect {
	work = { name: "roc_increment", queue: "jobs", id: "w1", application: Named(""), args: ["x"] }
	Dbos.enqueue_statement(work).is_err()
}

expect {
	msg = { workflow_id: "w1", id: "m1", topic: "ack", payload: "quoted ' value" }
	match Dbos.send_statement(msg) {
		Ok(statement) => statement.params() == ["w1", "\"quoted ' value\"", "ack", "m1"]
		Err(_) => False
	}
}

expect {
	message = { workflow_id: "run", id: "msg", topic: Str.repeat("é", 256), payload: "ack" }
	Dbos.send_statement(message).is_ok()
		and Dbos.send_statement({ ..message, topic: "${message.topic}x" }).is_err()
		and Dbos.send_statement({ ..message, id: "" }).is_err()
}
