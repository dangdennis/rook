import rook.JsonValue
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
		raw = TemporalRpc.call!("PollWorkflowTaskQueue", poll(config))?
		task = match workflow_task(raw)? {
			Idle => return Ok(Idle)
			Ready(value) => value
		}
		choice = Workflow.replay(task.events, |flow| decide(task.name, flow))?
		(body, result) = response(config, task.token, choice)
		_ = TemporalRpc.call!("RespondWorkflowTaskCompleted", body)?
		Ok(result)
	}

	## Handle one activity. Deduplicate retries by `(run_id, id)`.
	activity_once! : Config, (Activity => Try({}, Str)) => Try(Result, Error)
	activity_once! = |config, handle!| {
		raw = TemporalRpc.call!("PollActivityTaskQueue", poll(config))?
		task = match activity_task(raw)? {
			Idle => return Ok(Idle)
			Ready(value) => value
		}
		common = reply(config, task.token)
		match handle!(task.activity) {
			Ok({}) => {
				_ = TemporalRpc.call!("RespondActivityTaskCompleted", Json.to_str(common))?
				Ok(ActivityCompleted)
			}
			Err(reason) => {
				{ namespace, taskToken, identity } = common
				body = Json.to_str({ namespace, taskToken, identity, failure: { message: reason, applicationFailureInfo: { type: "ActivityFailed" } } })
				_ = TemporalRpc.call!("RespondActivityTaskFailed", body)?
				Ok(ActivityFailed)
			}
		}
	}
}

# An empty poll omits the task fields. Require them before handing a task to the app.
WorkflowPoll :: {
	taskToken : Str ?? "",
	nextPageToken : Str ?? "",
	query ?: {},
	queries ?: {},
	messages ?: List({}),
	workflowType ?: { name : Str },
	history ?: { events : List(Workflow.Event) },
}.{
	parser_for : _
}

ActivityPoll :: {
	taskToken : Str ?? "",
	activityType ?: { name : Str },
	workflowExecution ?: { workflowId : Str, runId : Str },
	activityId ?: Str,
	attempt ?: I32,
}.{
	parser_for : _
}

WorkflowTask : { token : Str, name : Str, events : List(Workflow.Event) }

workflow_task : Str -> Try([Idle, Ready(WorkflowTask)], TemporalWorker.Error)
workflow_task = |raw| {
	task : WorkflowPoll
	task = JsonValue.parse_typed(raw) ? |_| InvalidResponse
	if task.taskToken.is_empty() {
		return Ok(Idle)
	}
	if !task.nextPageToken.is_empty() {
		return Err(UnsupportedHistory)
	}
	if task.?query.is_ok() or task.?queries.is_ok() or task.?messages.is_ok() {
		return Err(UnsupportedTask)
	}
	kind = task.?workflowType ? |_| InvalidResponse
	history = task.?history ? |_| InvalidResponse
	Ok(Ready({ token: task.taskToken, name: kind.name, events: history.events }))
}

ActivityTask : { token : Str, activity : TemporalWorker.Activity }

activity_task : Str -> Try([Idle, Ready(ActivityTask)], TemporalWorker.Error)
activity_task = |raw| {
	task : ActivityPoll
	task = JsonValue.parse_typed(raw) ? |_| InvalidResponse
	if task.taskToken.is_empty() {
		return Ok(Idle)
	}
	kind = task.?activityType ? |_| InvalidResponse
	execution = task.?workflowExecution ? |_| InvalidResponse
	activity = {
		id: task.?activityId ? |_| InvalidResponse,
		name: kind.name,
		workflow_id: execution.workflowId,
		run_id: execution.runId,
		attempt: task.?attempt ? |_| InvalidResponse,
	}
	Ok(Ready({ token: task.taskToken, activity }))
}

poll : TemporalWorker.Config -> Str
poll = |config| Json.to_str({ namespace: config.namespace, taskQueue: { name: config.queue }, identity: "rook-roc" })

reply : TemporalWorker.Config, Str -> { namespace : Str, taskToken : Str, identity : Str }
reply = |config, token| { namespace: config.namespace, taskToken: token, identity: "rook-roc" }

with_command = |{ namespace, taskToken, identity }, command|
	Json.to_str({ namespace, taskToken, identity, commands: [command] })

response : TemporalWorker.Config, Str, Workflow.Decision -> (Str, TemporalWorker.Result)
response = |config, token, choice| {
	common = reply(config, token)
	match choice {
		Wait => (Json.to_str(common), Waiting)
		Complete => {
			command = { commandType: "COMMAND_TYPE_COMPLETE_WORKFLOW_EXECUTION", completeWorkflowExecutionCommandAttributes: {} }
			(with_command(common, command), Completed)
		}
		Fail(reason) => {
			failure = { message: reason, applicationFailureInfo: { type: "WorkflowFailed", nonRetryable: Bool.True } }
			command = { commandType: "COMMAND_TYPE_FAIL_WORKFLOW_EXECUTION", failWorkflowExecutionCommandAttributes: { failure: failure } }
			(with_command(common, command), Failed)
		}
		Schedule(activity) => {
			attrs = {
				activityId: activity.id,
				activityType: { name: activity.name },
				taskQueue: { name: config.queue },
				startToCloseTimeout: "30s",
				scheduleToCloseTimeout: "180s",
				retryPolicy: { maximumAttempts: 3.I32 },
			}
			command = { commandType: "COMMAND_TYPE_SCHEDULE_ACTIVITY_TASK", scheduleActivityTaskCommandAttributes: attrs }
			(with_command(common, command), Scheduled)
		}
	}
}

expect {
	read = |raw| workflow_task(raw).map_ok(
		|result| match result {
			Idle => Idle
			Ready(task) => Ready(task.token, task.name, task.events.len())
		},
	)
	read("{}") == Ok(Idle)
		and read("{\"taskToken\":\"t\"}") == Err(InvalidResponse)
		and read("{\"taskToken\":\"t\",\"nextPageToken\":\"p\"}") == Err(UnsupportedHistory)
		and read("{\"taskToken\":\"t\",\"query\":{}}") == Err(UnsupportedTask)
		and read("{\"taskToken\":\"t\",\"workflowType\":{\"name\":\"Order\"},\"history\":{\"events\":[{\"eventId\":\"1\",\"eventType\":\"EVENT_TYPE_WORKFLOW_EXECUTION_STARTED\"}]}}") == Ok(Ready("t", "Order", 1))
}

expect activity_task("{}") == Ok(Idle)
expect activity_task("{\"taskToken\":\"t\"}") == Err(InvalidResponse)

expect {
	raw = Json.to_str({ taskToken: "t", activityId: "a", activityType: { name: "Ship" }, workflowExecution: { workflowId: "w", runId: "r" }, attempt: 2.I32 })
	activity_task(raw) == Ok(Ready({ token: "t", activity: { id: "a", name: "Ship", workflow_id: "w", run_id: "r", attempt: 2 } }))
}

expect {
	config = { namespace: "ns", queue: "q" }
	(wait, waiting) = response(config, "token", Wait)
	(complete, completed) = response(config, "token", Complete)
	(fail, failed) = response(config, "token", Fail("reason"))
	(schedule, scheduled) = response(config, "token", Schedule({ id: "a", name: "Ship" }))
	waiting == Waiting and !wait.contains("commands")
		and completed == Completed and complete.contains("COMMAND_TYPE_COMPLETE_WORKFLOW_EXECUTION")
		and failed == Failed and fail.contains("reason")
		and scheduled == Scheduled and schedule.contains("Ship") and schedule.contains("token")
}
