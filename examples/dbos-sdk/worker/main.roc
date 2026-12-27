app [workflows] {
	pf: platform "../../../platforms/web/dbos/linear/main.roc",
	roc: "nightly-2026-12-26-fe36e5c",
}

import pf.Workflow

import Registered

workflows = Registered.workflows({ echo!: echo! })

echo! : U64 => Try((U64, Try(Str, [Null])), Workflow.Error)
echo! = |value| {
	Workflow.set_event!("ready", Bool.True)?
	ack = match Workflow.receive!("ack", 90)? {
		Received(message) => Ok(message)
		TimedOut => Err(Null)
	}
	Ok((value, ack))
}
