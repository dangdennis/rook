# Rook Log

A platform-independent Roc package for writing structured events. Add the URL from a [`rook-log` release](https://github.com/dangdennis/rook/releases) to your package dependencies as `log`, or `../rook-log/main.roc` inside Rook, and import `log.Log`.

```roc
import log.Log

completed = Log.event("job.completed")
    .field("trace_id", Text(trace_id))
    .field("attempt", Number(2))
    .field("replayed", Flag(Bool.False))

write!(completed.line(Json))
```

`line(Json)` produces one JSON object. `line(Text)` produces a console line with escaped values. The caller chooses the sink and supplies the values it intends to disclose. A repeated field replaces its previous value. A field name is a `Log.Key`: 1 to 64 UTF-8 bytes, and not `event`, which holds the event name. The compiler checks a quoted name, so `.field("event", ...)` does not compile. For a name that is known only when the program runs, use `Log.Key.parse(name)`, which gives `Err(InvalidKey)` for a name that is not allowed. An event name or text value over 512 bytes is represented as `[oversize]`.
