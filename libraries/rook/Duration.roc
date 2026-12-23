## A length of time whose unit shows where it is made, such as `Duration.minutes(5)`.
## Lengths compare with `<`, `>` and `==`.
##
## The constructors crash if the milliseconds overflow `I64`.
Duration :: { ms : I64 }.{

	millis : I64 -> Duration
	millis = |n| Duration.{ ms: n }

	seconds : I64 -> Duration
	seconds = |n| Duration.{ ms: n * 1_000 }

	minutes : I64 -> Duration
	minutes = |n| Duration.{ ms: n * 60_000 }

	hours : I64 -> Duration
	hours = |n| Duration.{ ms: n * 3_600_000 }

	days : I64 -> Duration
	days = |n| Duration.{ ms: n * 86_400_000 }

	zero : Duration
	zero = Duration.{ ms: 0 }

	to_millis : Duration -> I64
	to_millis = |d| d.ms

	## Whole seconds, rounded down.
	to_seconds : Duration -> I64
	to_seconds = |d| d.ms // 1_000

	## Whole seconds, rounded up, so a wait sent in seconds does not end too early.
	to_seconds_rounded_up : Duration -> I64
	to_seconds_rounded_up = |d| d.ms // 1_000 + (if (d.ms % 1_000 > 0) 1 else 0)

	plus : Duration, Duration -> Duration
	plus = |a, b| Duration.{ ms: a.ms + b.ms }

	## `Duration.seconds(2).times(3)` is six seconds.
	times : Duration, I64 -> Duration
	times = |d, n| Duration.{ ms: d.ms * n }

	min : Duration, Duration -> Duration
	min = |a, b| if (a.ms <= b.ms) a else b

	max : Duration, Duration -> Duration
	max = |a, b| if (a.ms >= b.ms) a else b

	is_eq : Duration, Duration -> Bool
	is_eq = |a, b| a.ms == b.ms

	is_lt : Duration, Duration -> Bool
	is_lt = |a, b| a.ms < b.ms

	is_gt : Duration, Duration -> Bool
	is_gt = |a, b| a.ms > b.ms

	is_lte : Duration, Duration -> Bool
	is_lte = |a, b| a.ms <= b.ms

	is_gte : Duration, Duration -> Bool
	is_gte = |a, b| a.ms >= b.ms

	## Whether the length is longer than zero, as a timeout or a lease must be.
	is_positive : Duration -> Bool
	is_positive = |d| d.ms > 0

	to_inspect : Duration -> Str
	to_inspect = |d| "${d.ms.to_str()} ms"
}

expect Duration.seconds(90).to_millis() == 90_000
expect Duration.minutes(2) == Duration.seconds(120)
expect Duration.hours(1).plus(Duration.minutes(30)).to_seconds() == 5_400
expect Duration.days(1).to_seconds() == 86_400
expect Duration.millis(1_999).to_seconds() == 1
expect Duration.millis(1_001).to_seconds_rounded_up() == 2
expect Duration.millis(1_000).to_seconds_rounded_up() == 1
expect Duration.zero.to_seconds_rounded_up() == 0
expect Duration.millis(1).to_seconds_rounded_up() == 1
expect Duration.millis(-1_500).to_seconds_rounded_up() == -1
expect Duration.millis(9_223_372_036_854_775_807).to_seconds_rounded_up() == 9_223_372_036_854_776
expect Duration.seconds(5).times(3) == Duration.seconds(15)
expect Duration.seconds(5).min(Duration.seconds(2)) == Duration.seconds(2)
expect Duration.seconds(5).max(Duration.seconds(2)) == Duration.seconds(5)
expect Duration.millis(1) < Duration.millis(2) and !(Duration.millis(2) < Duration.millis(2))
expect !Duration.zero.is_positive()
expect Duration.seconds(2) > Duration.millis(1_999)
expect !(Duration.seconds(1) > Duration.millis(1_000))
expect Duration.seconds(1) <= Duration.millis(1_000) and Duration.zero <= Duration.millis(1)
expect !(Duration.millis(1) <= Duration.zero)
expect Duration.seconds(1) >= Duration.millis(1_000) and Duration.millis(1) >= Duration.zero
expect !(Duration.zero >= Duration.millis(1))
