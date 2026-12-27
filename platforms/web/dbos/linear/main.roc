platform "rook-dbos-worker"
	requires {
		workflows : List(Workflow)
	}
	exposes [Activity, Workflow]
	packages { roc: "nightly-2026-12-26-fe36e5c" }
	provides { "rook_workflow_run": run! }
	hosted {
		"rook_workflow_name": Host.name!,
		"rook_workflow_read": Host.read!,
		"rook_workflow_submit": Host.submit!,
		"rook_workflow_write": Host.write!,
	}
	targets: {
		x64glibc: {
			inputs: [app],
			output: Archive,
		},
		arm64glibc: {
			inputs: [app],
			output: Archive,
		},
	}

import Host
import Activity
import Workflow

run! : () => U8
run! = || match Workflow.dispatch!(workflows) {
	Ok({}) => 0
	Err(Suspend) => 1
	Err(Failed) => 2
}
