import pf.Sse
import Store

Live :: [].{

	stream! = |db, principal, id, cursor| Sse.unfold!(
		{ after: cursor, idle: 0.U8, done: False },
		|state| {
			if state.done or state.idle >= 30 {
				return Ok(End)
			}
			rows = Store.event_after!(db, { owner: principal.owner(), order: id }, state.after) ? |_| ReadFailed
			match rows {
				[row] => {
					event_id = Sse.event_id(row.generation.to_str()) ? |_| ReadFailed
					event = Sse.Event.named_with("order", [Json.to_str(row)], { id: event_id, retry: Sse.retry_after(3000) })
					Ok(Emit({ event, state: { after: row.generation, idle: 0, done: row.stage == "complete" or row.stage == "failed" }, wake: Immediately }))
				}
				_ => Ok(Wait({ state: { ..state, idle: state.idle + 1 }, wake: After(1000) }))
			}
		},
	)
}
