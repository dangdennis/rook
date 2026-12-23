Ascii :: [].{
	lower : U8 -> U8
	lower = |b| if (b >= 'A' and b <= 'Z') b + 32 else b

	## Search for a lowercase ASCII token without copying the input.
	find : List(U8), List(U8), U64 -> Try(U64, [NotFound])
	find = |bytes, token, from| {
		first = token.first() ? |_| NotFound
		var $at = from
		while $at < bytes.len() and token.len() <= bytes.len() - $at {
			if lower(bytes.get($at) ?? 0) == first {
				var $i = 1.U64
				while $i < token.len() and lower(bytes.get($at + $i) ?? 0) == (token.get($i) ?? 0) {
					$i = $i + 1
				}
				if $i == token.len() {
					return Ok($at)
				}
			}
			$at = $at + 1
		}
		Err(NotFound)
	}
}
