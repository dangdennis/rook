## A durable activity contract. Both input and output are inferred at its declaration.
Activity(input, output) :: { name : Str, attempts : U32, encode : input -> Try(Str, [Failed]), decode : Str -> Try(output, [Failed]) }.{

	## Set the total number of tries, including the first, from 1 through 20.
	define = |wire, policy| Activity.{
		name: wire,
		attempts: policy.attempts,
		encode: |value| Json.to_str_try(value).map_err(|_| Failed),
		decode: |text| Json.parse(text).map_err(|_| Failed),
	}

	attempts : Activity(input, output) -> U32
	attempts = |activity| activity.attempts

	name : Activity(input, output) -> Str
	name = |activity| activity.name

	encode : Activity(input, output), input -> Try(Str, [Failed])
	encode = |activity, value| (activity.encode)(value)

	decode : Activity(input, output), Str -> Try(output, [Failed])
	decode = |activity, text| (activity.decode)(text)
}
