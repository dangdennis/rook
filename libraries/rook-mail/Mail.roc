import http.Request
import http.Response
import rook.Duration
import rook.Instant
import rook.Io

## Send one message to one person through any provider. `Resend` and `Postmark` make a
## `Provider`, and `provider` makes one for a service this package does not know.
Mail :: [].{

	## A bare address such as `ada@example.com`, with no display name. Literals are
	## checked at compile time; use `parse` for run-time text.
	Address :: Str.{
		from_quote : Str -> Try(Address, [BadQuotedBytes(Str)])
		from_quote = |raw| Address.parse(raw).map_err(|_| BadQuotedBytes("an email address looks like ada@example.com"))

		## Spaces around the address are dropped. This checks the form only: the
		## mailbox may not exist.
		parse : Str -> Try(Address, [InvalidAddress])
		parse = |raw| {
			text = raw.trim()
			bytes = text.to_utf8()
			if bytes.len() > 254 or bytes.any(|c| c <= 32 or c == 127 or refused_in_address.contains(c)) {
				return Err(InvalidAddress)
			}
			match text.split_on("@") {
				[local, domain] if !local.is_empty() and domain.contains(".") and !domain.split_on(".").any(|label| label.is_empty()) => Ok(Address.(text))
				_ => Err(InvalidAddress)
			}
		}

		to_str : Address -> Str
		to_str = |Address.(text)| text
	}

	## Who a message is from: `updates@example.com` or `Example <updates@example.com>`.
	Sender :: { name : Str, address : Address }.{
		from_quote : Str -> Try(Sender, [BadQuotedBytes(Str)])
		from_quote = |raw| Sender.parse(raw).map_err(|_| BadQuotedBytes("a sender looks like updates@example.com or Example <updates@example.com>"))

		## The name may be in double quotes. It cannot hold a quote, a backslash, an
		## angle bracket or a control character.
		parse : Str -> Try(Sender, [InvalidSender])
		parse = |raw| {
			text = raw.trim()
			match text.split_first("<") {
				Err(_) => {
					address = Address.parse(text) ? |_| InvalidSender
					Ok(Sender.{ name: "", address })
				}
				Ok({ before, after }) => {
					if !after.ends_with(">") {
						return Err(InvalidSender)
					}
					address = Address.parse(after.drop_suffix(">")) ? |_| InvalidSender
					outer = before.trim()
					name = if (outer.count_utf8_bytes() > 1 and outer.starts_with("\"") and outer.ends_with("\"")) outer.drop_prefix("\"").drop_suffix("\"") else outer
					if name.to_utf8().any(|c| c < 32 or c == 127 or ['"', '\\', '>'].contains(c)) {
						Err(InvalidSender)
					} else {
						Ok(Sender.{ name, address })
					}
				}
			}
		}

		## The form a `From` header takes, with the name quoted where it has to be.
		to_str : Sender -> Str
		to_str = |sender| {
			address = sender.address.to_str()
			name = sender.name
			if name.is_empty() {
				address
			} else if name.to_utf8().any(|c| quoted_in_name.contains(c)) {
				"\"${name}\" <${address}>"
			} else {
				"${name} <${address}>"
			}
		}
	}

	## One line that is not blank.
	Subject :: Str.{
		from_quote : Str -> Try(Subject, [BadQuotedBytes(Str)])
		from_quote = |raw| Subject.parse(raw).map_err(|_| BadQuotedBytes("a subject is one line and not blank"))

		parse : Str -> Try(Subject, [InvalidSubject])
		parse = |raw| if (raw.trim().is_empty() or raw.to_utf8().any(|c| c < 32 or c == 127)) Err(InvalidSubject) else Ok(Subject.(raw))

		to_str : Subject -> Str
		to_str = |Subject.(text)| text
	}

	## Names one send. Use a value that stays the same when you try again, such as a job
	## id: 1 to 256 visible ASCII characters.
	Key :: Str.{
		from_quote : Str -> Try(Key, [BadQuotedBytes(Str)])
		from_quote = |raw| Key.parse(raw).map_err(|_| BadQuotedBytes("a key is 1 to 256 visible ASCII characters"))

		parse : Str -> Try(Key, [InvalidKey])
		parse = |raw| {
			bytes = raw.to_utf8()
			if bytes.is_empty() or bytes.len() > 256 or bytes.any(|c| c < 33 or c > 126) {
				Err(InvalidKey)
			} else {
				Ok(Key.(raw))
			}
		}

		to_str : Key -> Str
		to_str = |Key.(text)| text
	}

	## HTML comes with the text that a reader without HTML sees.
	Body : [Text(Str), Html({ html : Str, text : Str })]

	Message : { from : Sender, to : Address, subject : Subject, body : Body }

	## What a provider makes a request from. `at` is the time of this attempt, for
	## services whose requests are signed with it.
	Delivery : { at : Instant, key : Key, message : Message }

	## What a provider's response means: `Accepted` with the message's id, `Busy` if it
	## did not take the message now, `Refused` if it never will, and `Unclear` if it may
	## have taken it.
	Answer : [Accepted(Str), Busy(Duration), Refused(Str), Unclear]

	## Whether the provider sends once when it gets the same key twice.
	Repeats : [Deduplicated, MayDuplicate]

	## Inspection hides everything, because the functions hold the credential.
	Provider :: { repeats : Repeats, request : (Delivery -> Request), read : (Response -> Answer) }.{
		to_inspect : Provider -> Str
		to_inspect = |_| "Mail.Provider(<redacted>)"
	}

	## A provider for any service that takes mail in one HTTP request. Claim
	## `Deduplicated` only if `request` sends the key and the service honors it.
	provider : { repeats : Repeats, request : (Delivery -> Request), read : (Response -> Answer) } -> Provider
	provider = |parts| Provider.{ repeats: parts.repeats, request: parts.request, read: parts.read }

	## `Retry`: send again after the pause, with the same key and message. It cannot
	## deliver twice. `Refused`: do not send this again. `Unconfirmed`: the message may
	## have gone out and the provider cannot tell a repeat, so sending again may deliver
	## it twice.
	Problem : [Retry(Duration), Refused(Str), Unconfirmed]

	## Send a message once and return the provider's id for it. It does not retry.
	send! : Io, Provider, { key : Key, message : Message } => Try(Str, Problem)
	send! = |io, chosen, { key, message }| {
		now! = io.now!
		send_request! = io.send!
		match send_request!(Mail.request(chosen, { at: now!(), key, message })) {
			Ok(response) => Mail.read(chosen, response)
			Err(_) => Err(unclear(chosen))
		}
	}

	## The request that `send!` makes, without sending it.
	request : Provider, Delivery -> Request
	request = |chosen, delivery| {
		build = chosen.request
		build(delivery)
	}

	## What `send!` returns for a response.
	read : Provider, Response -> Try(Str, Problem)
	read = |chosen, response| {
		interpret = chosen.read
		match interpret(response) {
			Accepted(id) => Ok(id)
			Busy(pause) => Err(Retry(pause))
			Refused(reason) => Err(Refused(reason))
			Unclear => Err(unclear(chosen))
		}
	}
}

unclear : Mail.Provider -> Mail.Problem
unclear = |chosen| match chosen.repeats {
	Deduplicated => Retry(Duration.seconds(30))
	MayDuplicate => Unconfirmed
}

## `"`, `(`, `)`, `,`, `:`, `;`, `<`, `>`, `[`, `\` and `]`: they separate addresses or
## need quoting.
refused_in_address : List(U8)
refused_in_address = [34, 40, 41, 44, 58, 59, 60, 62, 91, 92, 93]

## `(`, `)`, `,`, `.`, `:`, `;`, `@`, `[` and `]`.
quoted_in_name : List(U8)
quoted_in_name = [40, 41, 44, 46, 58, 59, 64, 91, 93]

shown_address : Str -> Str
shown_address = |raw| Mail.Address.parse(raw).map_ok(|found| found.to_str()) ?? "invalid"

shown_sender : Str -> Str
shown_sender = |raw| Mail.Sender.parse(raw).map_ok(|found| found.to_str()) ?? "invalid"

expect shown_address(" ada@example.com ") == "ada@example.com"
expect ["", "ada", "ada@example", "a b@c.d", "a@b.co,c@d.co", "<a@b.co>", "a@@b.co", "@b.co", "a@.co", "a@b.co.", "a@b..co", "a@b.co\r\nBcc: x@y.z"].all(|raw| shown_address(raw) == "invalid")

expect shown_sender("updates@example.com") == "updates@example.com"
expect shown_sender("Example <updates@example.com>") == "Example <updates@example.com>"
expect shown_sender("\"Example, Inc.\" <updates@example.com>") == "\"Example, Inc.\" <updates@example.com>"
expect shown_sender("Example, Inc. <updates@example.com>") == "\"Example, Inc.\" <updates@example.com>"
expect ["", "Example", "Example <updates>", "Example <a@b.co> x", "Ex\"ample <a@b.co>", "Example\r\nBcc: x@y.z <a@b.co>", "A <a@b.co>, B <c@d.co>"].all(|raw| shown_sender(raw) == "invalid")

expect Mail.Subject.parse("Receipt").is_ok()
expect ["", "  ", "Receipt\r\nBcc: x@y.z", "Receipt\u(0000)"].all(|raw| Mail.Subject.parse(raw).is_err())

expect Mail.Key.parse("job-1").is_ok() and Mail.Key.parse(Str.repeat("k", 256)).is_ok()
expect ["", "job 1", "job-1\r\nX-Evil: 1", "jöb", Str.repeat("k", 257)].all(|raw| Mail.Key.parse(raw).is_err())

answering : Mail.Repeats, Mail.Answer -> Try(Str, Mail.Problem)
answering = |repeats, answer| {
	fixture = Mail.provider({ repeats, request: |_| Request.from_method(POST), read: |_| answer })
	Mail.read(fixture, Response.from_status(200))
}

expect answering(MayDuplicate, Accepted("1")) == Ok("1")
expect answering(MayDuplicate, Busy(Duration.seconds(5))) == Err(Retry(Duration.seconds(5)))
expect answering(Deduplicated, Refused("no")) == Err(Refused("no"))
expect answering(Deduplicated, Unclear) == Err(Retry(Duration.seconds(30)))
expect answering(MayDuplicate, Unclear) == Err(Unconfirmed)
