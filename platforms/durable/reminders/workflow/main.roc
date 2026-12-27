app [workflows] {
	pf: platform "../../../../platforms/web/dbos/linear/main.roc",
	roc: "nightly-2026-12-26-fe36e5c",
}

import pf.Workflow
import pf.Activity

workflows = [Workflow.define("reminders.send.v1", send!)]

prepare : Activity(Str, Bool)
prepare = Activity.define("prepare", { attempts: 3 })

notify : Activity(Str, Bool)
notify = Activity.define("notify", { attempts: 3 })

send! : Str => Try(Bool, Workflow.Error)
send! = |run| {
	ready = Workflow.run!(prepare, run)?
	if !ready {
		return Err(Failed)
	}
	Workflow.child!(notify, run)
}
