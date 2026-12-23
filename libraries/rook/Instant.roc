import Duration

## A point in time: nanoseconds since the Unix epoch, in UTC. Get one from the
## platform's clock, such as
## `Instant.from_unix_nanos(UnixTime.now!().nanos_since_epoch())`. Instants compare with
## `<`, `>` and `==`.
Instant :: { unix_ns : I128 }.{

	from_unix_millis : I64 -> Instant
	from_unix_millis = |n| Instant.{ unix_ns: n.to_i128() * 1_000_000 }

	from_unix_seconds : I64 -> Instant
	from_unix_seconds = |n| Instant.{ unix_ns: n.to_i128() * 1_000_000_000 }

	from_unix_nanos : I128 -> Instant
	from_unix_nanos = |n| Instant.{ unix_ns: n }

	to_unix_nanos : Instant -> I128
	to_unix_nanos = |i| i.unix_ns

	## Whole milliseconds, rounded down.
	to_unix_millis : Instant -> I64
	to_unix_millis = |i| (i.unix_ns // 1_000_000).to_i64_wrap()

	## Whole seconds, rounded down.
	to_unix_seconds : Instant -> I64
	to_unix_seconds = |i| (i.unix_ns // 1_000_000_000).to_i64_wrap()

	plus : Instant, Duration -> Instant
	plus = |i, d| Instant.{ unix_ns: i.unix_ns + nanos(d) }

	minus : Instant, Duration -> Instant
	minus = |i, d| Instant.{ unix_ns: i.unix_ns - nanos(d) }

	## The time from `earlier` to `later` in whole milliseconds, negative if `later` is
	## before `earlier`.
	since : Instant, Instant -> Duration
	since = |later, earlier| {
		millis = (later.unix_ns - earlier.unix_ns) // 1_000_000
		Duration.millis(millis.to_i64_wrap())
	}

	is_lt : Instant, Instant -> Bool
	is_lt = |a, b| a.unix_ns < b.unix_ns

	is_gt : Instant, Instant -> Bool
	is_gt = |a, b| a.unix_ns > b.unix_ns

	is_lte : Instant, Instant -> Bool
	is_lte = |a, b| a.unix_ns <= b.unix_ns

	is_gte : Instant, Instant -> Bool
	is_gte = |a, b| a.unix_ns >= b.unix_ns

	is_eq : Instant, Instant -> Bool
	is_eq = |a, b| a.unix_ns == b.unix_ns

	to_inspect : Instant -> Str
	to_inspect = |i| "Instant(${i.unix_ns.to_str()} ns)"
}

nanos : Duration -> I128
nanos = |d| d.to_millis().to_i128() * 1_000_000

expect Instant.from_unix_seconds(1_700_000_000).to_unix_millis() == 1_700_000_000_000
expect Instant.from_unix_nanos(1_700_000_000_123_456_789).to_unix_millis() == 1_700_000_000_123
expect Instant.from_unix_nanos(1_700_000_000_123_456_789).to_unix_nanos() == 1_700_000_000_123_456_789
expect Instant.from_unix_millis(1_999).to_unix_seconds() == 1

expect {
	start = Instant.from_unix_seconds(100)
	later = start.plus(Duration.minutes(5))
	later.since(start) == Duration.seconds(300)
		and start < later
		and later > start
		and later.minus(Duration.minutes(5)) == start
}

expect {
	start = Instant.from_unix_seconds(100)
	later = Instant.from_unix_seconds(101)
	(start <= start and start <= later and !(later <= start))
		and (later >= later and later >= start and !(start >= later))
		and !(start < start)
		and !(start > start)
}

expect Instant.from_unix_nanos(1_000_000_001) < Instant.from_unix_nanos(1_000_000_002)
expect Instant.from_unix_nanos(5) != Instant.from_unix_nanos(6)
