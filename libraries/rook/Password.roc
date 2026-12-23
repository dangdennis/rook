import Codec

## A password that a client sent. It has no `==`, and `Str.inspect` hides it. A stored
## hash is not a `Password`.
Password :: { text : Str }.{

	## There is no `from_quote`: a password in the source code is a mistake.
	new : Str -> Password
	new = |text| Password.{ text }

	## Compare with a digest in constant time. Use this for a high-entropy shared
	## secret; for people's passwords, use rook-auth's `PasswordHash.verify!`.
	matches : Password, Codec.Digest -> Bool
	matches = |password, expected| Codec.sha256(password.text.to_utf8()) == expected

	## The text to give to a password hash. Comparing it with `==` can show through
	## timing how much of a guess is correct.
	reveal : Password -> Str
	reveal = |password| password.text

	to_inspect : Password -> Str
	to_inspect = |_| "Password(<redacted>)"
}

expect {
	password = Password.new("s3cret:with colon")
	password.matches(Codec.sha256("s3cret:with colon".to_utf8()))
		and !password.matches(Codec.sha256("s3cret".to_utf8()))
		and !password.matches(Codec.sha256("s3cret:with colon ".to_utf8()))
		and password.reveal() == "s3cret:with colon"
}

expect Str.inspect(Password.new("hunter2-hunter2")) == "Password(<redacted>)"
expect !Str.inspect({ user: "admin", password: Password.new("hunter2-hunter2") }).contains("hunter2")

expect Password.new("").reveal() == "" and !Password.new("").matches(Codec.sha256("x".to_utf8()))
