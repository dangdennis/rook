import rook.Attr
import rook.Html

Highlight :: [].{

	render : Str, Str -> Html
	render = |language, source| {
		bytes = source.to_utf8()
		Html.fragment(scan(language, bytes, []))
	}

	scan = |language, bytes, out| {
		size = bytes.len()
		match bytes {
			[] => out
			[first, .. as tail] => {
				token = if first == '"' or first == 39 {
					{ length: quoted(tail, first, 1), style: "str" }
				} else if first == '#' or (language == "sql" and bytes.starts_with("--".to_utf8())) {
					{ length: until_newline(bytes, 0), style: "com" }
				} else if word(first) {
					length = word_length(tail, 1)
					value = Str.from_utf8_lossy(bytes.sublist({ start: 0, len: length }))
					style = if keywords.contains(value) {
						"kw"
					} else if first >= '0' and first <= '9' {
						"num"
					} else if first >= 'A' and first <= 'Z' {
						"type"
					} else if bytes.get(length) == Ok('(') {
						"fn"
					} else {
						""
					}
					{ length, style }
				} else if operators.contains(first) {
					{ length: 1, style: "op" }
				} else {
					{ length: 1, style: "" }
				}
				content = Html.text(Str.from_utf8_lossy(bytes.sublist({ start: 0, len: token.length })))
				value = if token.style.is_empty() {
					content
				} else {
					Html.span([Attr.class(token.style)], [content])
				}
				scan(language, bytes.sublist({ start: token.length, len: size - token.length }), out.append(value))
			}
		}
	}

	keywords = ["app", "import", "match", "if", "else", "return", "expect", "platform", "where", "as", "SELECT", "FROM", "WHERE", "ORDER", "BY", "LIMIT", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "CREATE", "TABLE", "BEGIN", "COMMIT", "PRIMARY", "KEY", "mise", "curl"]

	operators = "=|>-<?:+*/&".to_utf8()

	word = |c| (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_' or c == '!' or c >= 128

	word_length = |bytes, n| match bytes {
		[c, .. as rest] if word(c) => word_length(rest, n + 1)
		_ => n
	}

	until_newline = |bytes, n| match bytes {
		[c, .. as rest] if c != 10 => until_newline(rest, n + 1)
		_ => n
	}

	quoted = |bytes, quote, n| match bytes {
		[92, _, .. as rest] => quoted(rest, quote, n + 2)
		[c, ..] if c == quote => n + 1
		[_, .. as rest] => quoted(rest, quote, n + 1)
		[] => n
	}
}
