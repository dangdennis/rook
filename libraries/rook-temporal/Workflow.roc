## A replay cursor for a pure Temporal workflow. Pass each returned cursor to the next operation.
Workflow :: {
	signals : List({ name : Str, position : U64 }),
	schedules : List(Scheduled),
	results : Dict(Str, [Succeeded, Failed]),
	ids : Set(Str),
}.{
	Activity : { id : Str, name : Str }

	Error : [UnknownWorkflow, UnsupportedHistory, Halt(Stop)]

	Decision : [Wait, Complete, Fail(Str), Schedule(Activity)]

	Event :: {
		eventId : Str,
		eventType : Str,
		workflowExecutionSignaledEventAttributes ?: { signalName : Str },
		activityTaskScheduledEventAttributes ?: { activityId : Str, activityType : { name : Str } },
		activityTaskCompletedEventAttributes ?: { scheduledEventId : Str },
		activityTaskFailedEventAttributes ?: { scheduledEventId : Str },
		activityTaskTimedOutEventAttributes ?: { scheduledEventId : Str },
		activityTaskCanceledEventAttributes ?: { scheduledEventId : Str },
	}.{
		parser_for : _
	}

	## Consume one occurrence by name. Other signals remain buffered for later waits.
	signal : Workflow, Str -> Try(Workflow, Error)
	signal = |flow, name| {
		if name.is_empty() {
			return Err(UnsupportedHistory)
		}
		match flow.signals.find_first_index(|s| s.name == name) {
			Ok(i) => {
				signal_position = (flow.signals.get(i) ? |_| UnsupportedHistory).position
				match flow.schedules.first() {
					Ok(next) if next.position <= signal_position => Err(UnsupportedHistory)
					_ => Ok({ ..flow, signals: flow.signals.drop_at(i) })
				}
			}
			Err(_) if flow.schedules.is_empty() => Err(Halt(Stop.Wait))
			Err(_) => Err(UnsupportedHistory)
		}
	}

	## Schedule a unit-returning activity once and resume after its recorded completion.
	activity : Workflow, Activity -> Try(Workflow, Error)
	activity = |flow, spec| {
		if spec.id.is_empty() or spec.name.is_empty() {
			return Err(UnsupportedHistory)
		}
		match flow.schedules.first() {
			Ok(next) => {
				if next.activity != spec {
					return Err(UnsupportedHistory)
				}
				match flow.results.get(next.event_id) {
					Ok(Succeeded) => Ok({ ..flow, schedules: flow.schedules.drop_first(1) })
					Ok(Failed) if flow.schedules.len() == 1 => Err(Halt(Stop.Fail("Activity failed: ${spec.id}")))
					Ok(Failed) => Err(UnsupportedHistory)
					Err(_) => Err(Halt(Stop.Wait))
				}
			}
			Err(_) if flow.ids.contains(spec.id) => Err(UnsupportedHistory)
			Err(_) => Err(Halt(Stop.Schedule(spec)))
		}
	}

	## End an execution with an application failure after replaying its scheduled activities.
	fail : Workflow, Str -> Try(Workflow, Error)
	fail = |flow, reason| {
		if !flow.schedules.is_empty() {
			return Err(UnsupportedHistory)
		}
		Err(Halt(Stop.Fail(reason)))
	}

	## Rebuild a cursor from an ordered history and resolve one workflow task.
	replay : List(Event), (Workflow -> Try(Workflow, Error)) -> Try(Decision, [UnknownWorkflow, UnsupportedHistory])
	replay = |events, handle| {
		cursor = from_history(events)?
		match handle(cursor) {
			Ok(done) if done.schedules.is_empty() => Ok(Complete)
			Ok(_) => Err(UnsupportedHistory)
			Err(Halt(Stop.Wait)) => Ok(Wait)
			Err(Halt(Stop.Schedule(spec))) => Ok(Schedule(spec))
			Err(Halt(Stop.Fail(reason))) => Ok(Fail(reason))
			Err(UnknownWorkflow) => Err(UnknownWorkflow)
			Err(UnsupportedHistory) => Err(UnsupportedHistory)
		}
	}
}

Stop :: [Wait, Schedule(Workflow.Activity), Fail(Str)]

Scheduled : { activity : Workflow.Activity, event_id : Str, position : U64 }

from_history : List(Workflow.Event) -> Try(Workflow, [UnsupportedHistory])
from_history = |events| {
	var $signals = []
	var $schedules = []
	var $ids = Set.empty()
	var $results = Dict.empty()
	var $open = ""
	var $position = 0.U64
	match events.first() {
		Ok(first) if first.eventType == "EVENT_TYPE_WORKFLOW_EXECUTION_STARTED" => {}
		_ => return Err(UnsupportedHistory)
	}
	for event in events.drop_first(1) {
		$position = $position + 1
		match event.eventType {
			"EVENT_TYPE_WORKFLOW_EXECUTION_SIGNALED" => {
				attr = event.?workflowExecutionSignaledEventAttributes ? |_| UnsupportedHistory
				$signals = $signals.append({ name: attr.signalName, position: $position })
			}
			"EVENT_TYPE_ACTIVITY_TASK_SCHEDULED" => {
				attr = event.?activityTaskScheduledEventAttributes ? |_| UnsupportedHistory
				if !$open.is_empty() or event.eventId.is_empty() or $results.contains(event.eventId) or $ids.contains(attr.activityId) {
					return Err(UnsupportedHistory)
				}
				activity = { id: attr.activityId, name: attr.activityType.name }
				$schedules = $schedules.append({ activity, event_id: event.eventId, position: $position })
				$ids = $ids.insert(attr.activityId)
				$open = event.eventId
			}
			"EVENT_TYPE_ACTIVITY_TASK_COMPLETED" | "EVENT_TYPE_ACTIVITY_TASK_FAILED" | "EVENT_TYPE_ACTIVITY_TASK_TIMED_OUT" | "EVENT_TYPE_ACTIVITY_TASK_CANCELED" => {
				ref = match event.eventType {
					"EVENT_TYPE_ACTIVITY_TASK_COMPLETED" => event.?activityTaskCompletedEventAttributes
					"EVENT_TYPE_ACTIVITY_TASK_FAILED" => event.?activityTaskFailedEventAttributes
					"EVENT_TYPE_ACTIVITY_TASK_TIMED_OUT" => event.?activityTaskTimedOutEventAttributes
					_ => event.?activityTaskCanceledEventAttributes
				}
				attr = ref ? |_| UnsupportedHistory
				if $open.is_empty() or attr.scheduledEventId != $open {
					return Err(UnsupportedHistory)
				}
				result = if (event.eventType == "EVENT_TYPE_ACTIVITY_TASK_COMPLETED") Succeeded else Failed
				$results = $results.insert($open, result)
				$open = ""
			}
			"EVENT_TYPE_WORKFLOW_TASK_SCHEDULED" | "EVENT_TYPE_WORKFLOW_TASK_STARTED" | "EVENT_TYPE_WORKFLOW_TASK_COMPLETED" | "EVENT_TYPE_WORKFLOW_TASK_FAILED" | "EVENT_TYPE_WORKFLOW_TASK_TIMED_OUT" | "EVENT_TYPE_ACTIVITY_TASK_STARTED" => {}
			_ => return Err(UnsupportedHistory)
		}
	}
	Ok(Workflow.{ signals: $signals, schedules: $schedules, results: $results, ids: $ids })
}

signal_event : Str -> Workflow.Event
signal_event = |name| Workflow.Event.{ eventId: "2", eventType: "EVENT_TYPE_WORKFLOW_EXECUTION_SIGNALED", workflowExecutionSignaledEventAttributes: { signalName: name } }

schedule_event : Str -> Workflow.Event
schedule_event = |name| Workflow.Event.{ eventId: "5", eventType: "EVENT_TYPE_ACTIVITY_TASK_SCHEDULED", activityTaskScheduledEventAttributes: { activityId: "receipt", activityType: { name } } }

receipt = { id: "receipt", name: "RecordApproval" }

completed : Workflow.Event
completed = Workflow.Event.{ eventId: "7", eventType: "EVENT_TYPE_ACTIVITY_TASK_COMPLETED", activityTaskCompletedEventAttributes: { scheduledEventId: "5" } }

approval : Workflow -> Try(Workflow, Workflow.Error)
approval = |flow| flow.signal("approve")?.activity(receipt)

test_replay = |events, handle| {
	started = Workflow.Event.{ eventId: "1", eventType: "EVENT_TYPE_WORKFLOW_EXECUTION_STARTED" }
	Workflow.replay(events.prepend(started), handle)
}

expect Workflow.replay([], approval) == Err(UnsupportedHistory)
expect Workflow.replay([signal_event("approve")], approval) == Err(UnsupportedHistory)

expect test_replay([], approval) == Ok(Wait)
expect test_replay([signal_event("approve")], approval) == Ok(Schedule(receipt))
expect test_replay([signal_event("approve"), schedule_event("RecordApproval")], approval) == Ok(Wait)
expect test_replay([signal_event("approve"), schedule_event("RecordApproval"), completed], approval) == Ok(Complete)
expect test_replay([signal_event("approve"), schedule_event("OldName")], approval) == Err(UnsupportedHistory)
expect test_replay([schedule_event("RecordApproval"), signal_event("approve")], approval) == Err(UnsupportedHistory)
expect test_replay([schedule_event("RecordApproval")], |flow| Ok(flow)) == Err(UnsupportedHistory)
expect test_replay([schedule_event("RecordApproval")], |flow| flow.fail("declined")) == Err(UnsupportedHistory)
expect test_replay([], |flow| flow.fail("declined")) == Ok(Fail("declined"))

expect {
	failed = Workflow.Event.{ eventId: "7", eventType: "EVENT_TYPE_ACTIVITY_TASK_FAILED", activityTaskFailedEventAttributes: { scheduledEventId: "5" } }
	test_replay([signal_event("approve"), schedule_event("RecordApproval"), failed], approval) == Ok(Fail("Activity failed: receipt"))
}

expect {
	history = [signal_event("later"), signal_event("approve"), schedule_event("RecordApproval"), completed]
	wait_twice = |flow| approval(flow)?.signal("later")?.signal("later")
	test_replay(history, wait_twice) == Ok(Wait) and test_replay(history.append(signal_event("later")), wait_twice) == Ok(Complete)
}

expect {
	history = [signal_event("approve"), schedule_event("RecordApproval"), completed]
	test_replay(history, |flow| approval(flow)?.activity(receipt)) == Err(UnsupportedHistory)
}

expect {
	archive = { id: "archive", name: "ArchiveApproval" }
	workflow = |flow| approval(flow)?.activity(archive)
	first = [signal_event("approve"), schedule_event("RecordApproval"), completed]
	next = Workflow.Event.{ eventId: "10", eventType: "EVENT_TYPE_ACTIVITY_TASK_SCHEDULED", activityTaskScheduledEventAttributes: { activityId: "archive", activityType: { name: "ArchiveApproval" } } }
	end = Workflow.Event.{ eventId: "12", eventType: "EVENT_TYPE_ACTIVITY_TASK_COMPLETED", activityTaskCompletedEventAttributes: { scheduledEventId: "10" } }
	second = first.append(next)
	test_replay(first, workflow) == Ok(Schedule(archive))
		and test_replay(second, workflow) == Ok(Wait)
		and test_replay(second.append(end), workflow) == Ok(Complete)
		and test_replay(second, approval) == Err(UnsupportedHistory)
}
