app [workflows] {
	pf: platform "../../../platforms/web/dbos/linear/main.roc",
	roc: "0.1.0",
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
