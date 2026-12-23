import Workflow
import pf.TemporalRpc

## Replay a non-sticky, single-page workflow history. The decision function is pure and
## runs anew on each task. The native platform polls Temporal over gRPC and bounds each
## response.
TemporalWorker :: [].{
	Config : { namespace : Str, queue : Str }

	Activity : { id : Str, name : Str, workflow_id : Str, run_id : Str, attempt : I32 }

	Result : [Idle, Waiting, Completed, Failed, Scheduled, ActivityCompleted, ActivityFailed]

	Error : [Transport, InvalidResponse, UnsupportedHistory, UnknownWorkflow, UnsupportedTask]

	## One bounded long poll, for a supervisor to repeat. Use a dedicated task queue for
	## supported workflows.
	run_once! : Config, (Str, Workflow -> Try(Workflow, Workflow.Error)) => Try(Result, Error)
	run_once! = |config, decide| {
		poll = Json.to_str({ namespace: config.namespace, taskQueue: { name: config.queue }, identity: "rook-roc" })
		raw = TemporalRpc.call!("PollWorkflowTaskQueue", poll)?
		token_result : Try(Envelope, _)
		token_result = Json.parse(raw)
		envelope = token_result ? |_| InvalidResponse
		token = envelope.taskToken
		if token.is_empty() {
			return Ok(Idle)
		}
		if !envelope.nextPageToken.is_empty() {
			return Err(UnsupportedHistory)
		}
		if envelope.?query.is_ok() or envelope.?queries.is_ok() or envelope.?messages.is_ok() {
			return Err(UnsupportedTask)
		}
		task_result : Try({ workflowType : { name : Str }, history : { events : List(Workflow.Event) } }, _)
		task_result = Json.parse(raw)
		task = task_result ? |_| InvalidResponse
		choice = Workflow.replay(task.history.events, |flow| decide(task.workflowType.name, flow))?
		common = { namespace: config.namespace, taskToken: token, identity: "rook-roc" }
		match choice {
			Wait => {
				_ = TemporalRpc.call!("RespondWorkflowTaskCompleted", Json.to_str(common))?
				Ok(Waiting)
			}
			Complete => {
				command = { commandType: "COMMAND_TYPE_COMPLETE_WORKFLOW_EXECUTION", completeWorkflowExecutionCommandAttributes: {} }
				body = Json.to_str({ namespace: config.namespace, taskToken: token, identity: "rook-roc", commands: [command] })
				_ = TemporalRpc.call!("RespondWorkflowTaskCompleted", body)?
				Ok(Completed)
			}
			Fail(reason) => {
				command = { commandType: "COMMAND_TYPE_FAIL_WORKFLOW_EXECUTION", failWorkflowExecutionCommandAttributes: { failure: { message: reason, applicationFailureInfo: { type: "WorkflowFailed", nonRetryable: Bool.True } } } }
				body = Json.to_str({ namespace: config.namespace, taskToken: token, identity: "rook-roc", commands: [command] })
				_ = TemporalRpc.call!("RespondWorkflowTaskCompleted", body)?
				Ok(Failed)
			}
			Schedule(activity) => {
				max_attempts : I32
				max_attempts = 3
				attrs = {
					activityId: activity.id,
					activityType: { name: activity.name },
					taskQueue: { name: config.queue },
					startToCloseTimeout: "30s",
					scheduleToCloseTimeout: "180s",
					retryPolicy: { maximumAttempts: max_attempts },
				}
				command = { commandType: "COMMAND_TYPE_SCHEDULE_ACTIVITY_TASK", scheduleActivityTaskCommandAttributes: attrs }
				body = Json.to_str({ namespace: config.namespace, taskToken: token, identity: "rook-roc", commands: [command] })
				_ = TemporalRpc.call!("RespondWorkflowTaskCompleted", body)?
				Ok(Scheduled)
			}
		}
	}

	## Handle one activity. Deduplicate retries by `(run_id, id)`.
	activity_once! : Config, (Activity => Try({}, Str)) => Try(Result, Error)
	activity_once! = |config, handle!| {
		poll = Json.to_str({ namespace: config.namespace, taskQueue: { name: config.queue }, identity: "rook-roc" })
		raw = TemporalRpc.call!("PollActivityTaskQueue", poll)?
		token_result : Try(Envelope, _)
		token_result = Json.parse(raw)
		envelope = token_result ? |_| InvalidResponse
		if envelope.taskToken.is_empty() {
			return Ok(Idle)
		}
		parsed : Try({ activityType : { name : Str }, workflowExecution : { workflowId : Str, runId : Str }, activityId : Str, attempt : I32 }, _)
		parsed = Json.parse(raw)
		task = parsed ? |_| InvalidResponse
		activity = { id: task.activityId, name: task.activityType.name, workflow_id: task.workflowExecution.workflowId, run_id: task.workflowExecution.runId, attempt: task.attempt }
		match handle!(activity) {
			Ok({}) => {
				body = Json.to_str({ namespace: config.namespace, taskToken: envelope.taskToken, identity: "rook-roc" })
				_ = TemporalRpc.call!("RespondActivityTaskCompleted", body)?
				Ok(ActivityCompleted)
			}
			Err(reason) => {
				body = Json.to_str({ namespace: config.namespace, taskToken: envelope.taskToken, identity: "rook-roc", failure: { message: reason, applicationFailureInfo: { type: "ActivityFailed" } } })
				_ = TemporalRpc.call!("RespondActivityTaskFailed", body)?
				Ok(ActivityFailed)
			}
		}
	}
}

Envelope :: {
	taskToken : Str ?? "",
	nextPageToken : Str ?? "",
	query ?: {},
	queries ?: {},
	messages ?: List({}),
}.{
	parser_for : _
}
