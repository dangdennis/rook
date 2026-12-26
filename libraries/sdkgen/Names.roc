## How names in a spec become Roc names. The package does not expose this
## module.
Names :: [].{

	## `checkout.session` and `requires_payment_method` become
	## `CheckoutSession` and `RequiresPaymentMethod`. Characters other than
	## ASCII letters and digits separate words; a name that would start
	## with a digit gets a `V` in front.
	pascal : Str -> Str
	pascal = |text| {
		var $out = []
		var $upper = True
		for byte in text.to_utf8() {
			if is_alnum(byte) {
				$out = $out.append(if ($upper) to_upper(byte) else byte)
				$upper = False
			} else {
				$upper = True
			}
		}
		word = Str.from_utf8_lossy($out)
		match $out.first() {
			Ok(first) if first >= '0' and first <= '9' => "V${word}"
			Ok(_) => word
			Err(_) => "Empty"
		}
	}

	## A field or parameter name as a Roc field: lower case snake case as
	## Stripe writes it, with `_` added to a word Roc reserves (`for_`).
	field : Str -> Str
	field = |text| {
		bytes = text.to_utf8().map(|b| if (is_alnum(b)) to_lower(b) else '_')
		name = Str.from_utf8_lossy(bytes)
		if (reserved.contains(name)) "${name}_" else name
	}

	## The first paragraph of a description as `##` lines of at most
	## `width` characters, indented by `indent` tabs. Markdown links keep
	## only their text.
	doc : Str, U64, U64 -> List(Str)
	doc = |description, indent, width| {
		paragraph = match description.trim().split_first("\n\n") {
			Ok({ before, after: _ }) => before
			Err(_) => description.trim()
		}
		text = unlink(untag(paragraph.replace_each("\n", " ")))
		prefix = "${Str.repeat("\t", indent)}##"
		wrap(text, width).map(|line| "${prefix} ${line}")
	}

	## Text as a Roc string literal.
	quote : Str -> Str
	quote = |text| {
		escaped = text.replace_each("\\", "\\\\").replace_each("\"", "\\\"").replace_each("$", "\\$")
		"\"${escaped}\""
	}
}

reserved : List(Str)
reserved = ["and", "app", "as", "break", "crash", "dbg", "else", "expect", "exposes", "for", "has", "if", "import", "imports", "in", "interface", "match", "module", "or", "package", "platform", "return", "var", "where", "while", "with"]

is_alnum : U8 -> Bool
is_alnum = |b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9')

to_upper : U8 -> U8
to_upper = |b| if (b >= 'a' and b <= 'z') b - 32 else b

to_lower : U8 -> U8
to_lower = |b| if (b >= 'A' and b <= 'Z') b + 32 else b

## HTML tags such as `<p>` are dropped; the text between them stays.
untag : Str -> Str
untag = |text| {
	var $out = []
	var $inside = False
	for byte in text.to_utf8() {
		if byte == '<' {
			$inside = True
		} else if byte == '>' and $inside {
			$inside = False
		} else if !$inside {
			$out = $out.append(byte)
		}
	}
	Str.from_utf8_lossy($out)
}

## `[text](url)` becomes `text`; other text stays.
unlink : Str -> Str
unlink = |text| {
	var $out = []
	var $rest = text.to_utf8()
	while !$rest.is_empty() {
		match split_link($rest) {
			Ok({ before, label, after }) => {
				$out = $out.concat(before).concat(label)
				$rest = after
			}
			Err(_) => {
				$out = $out.concat($rest)
				$rest = []
			}
		}
	}
	Str.from_utf8_lossy($out)
}

## The bytes before the first `[label](url)`, its label and the bytes after.
split_link : List(U8) -> Try({ before : List(U8), label : List(U8), after : List(U8) }, [NoLink])
split_link = |bytes| {
	open = index_of(bytes, '[', 0) ? |_| NoLink
	close = index_of(bytes, ']', open) ? |_| NoLink
	if bytes.get(close + 1) != Ok('(') {
		return Ok({ before: bytes.take_first(close + 1), label: [], after: bytes.drop_first(close + 1) })
	}
	end = index_of(bytes, ')', close) ? |_| NoLink
	Ok({ before: bytes.take_first(open), label: bytes.sublist({ start: open + 1, len: close - open - 1 }), after: bytes.drop_first(end + 1) })
}

index_of : List(U8), U8, U64 -> Try(U64, [NotFound])
index_of = |bytes, wanted, from| {
	var $at = from
	while $at < bytes.len() {
		if bytes.get($at) == Ok(wanted) {
			return Ok($at)
		}
		$at = $at + 1
	}
	Err(NotFound)
}

## Words joined into lines of at most `width` characters; a longer word
## gets a line of its own.
wrap : Str, U64 -> List(Str)
wrap = |text, width| {
	words = text.split_on(" ").keep_if(|word| !word.is_empty())
	var $lines = []
	var $line = ""
	for word in words {
		if $line.is_empty() {
			$line = word
		} else if $line.count_utf8_bytes() + 1 + word.count_utf8_bytes() <= width {
			$line = "${$line} ${word}"
		} else {
			$lines = $lines.append($line)
			$line = word
		}
	}
	if ($line.is_empty()) $lines else $lines.append($line)
}

expect Names.pascal("checkout.session") == "CheckoutSession"
expect Names.pascal("requires_payment_method") == "RequiresPaymentMethod"
expect Names.pascal("3d_secure") == "V3dSecure"
expect Names.field("for") == "for_"
expect Names.field("tax_exempt") == "tax_exempt"
expect Names.doc("See [the docs](https://x.test/a) for more.\n\nSecond.", 1, 80) == ["\t## See the docs for more."]
expect Names.doc("one two three four", 0, 10) == ["## one two", "## three four"]
expect Names.quote("a\"b\\c\${d}") == "\"a\\\"b\\\\c\\\${d}\""
expect Names.doc("<p>Retrieves a <code>Customer</code>.</p>", 0, 80) == ["## Retrieves a Customer."]
