## Encode bytes as hex, base64 or base64url. Decoders reject invalid
## characters, padding and lengths.
##
## ```roc
## Codec.hex_encode("hi".to_utf8())  # "6869"
## Codec.base64url_decode("-_8")    # Ok([0xFB, 0xFF])
## digest = Codec.sha256(body)
## ```
##
## Compare `Digest` and `Mac` values with `==`, which takes constant time. Inspection
## hides their bytes.
Codec :: [].{

	## A SHA-256 digest. To check a password or token, compare digests: this also hides
	## the secret's length.
	Digest :: { bytes : List(U8) }.{

		from_bytes : List(U8) -> Digest
		from_bytes = |bytes| Digest.{ bytes }

		from_hex : Str -> Try(Digest, [InvalidHex])
		from_hex = |text| hex_decode(text).map_ok(|bytes| Digest.{ bytes })

		to_bytes : Digest -> List(U8)
		to_bytes = |digest| digest.bytes

		to_hex : Digest -> Str
		to_hex = |digest| hex_encode(digest.bytes)

		to_base64url : Digest -> Str
		to_base64url = |digest| base64url_encode(digest.bytes)

		## Compares in constant time.
		is_eq : Digest, Digest -> Bool
		is_eq = |a, b| constant_time_eq(a.bytes, b.bytes)

		to_inspect : Digest -> Str
		to_inspect = |_| "Digest(<redacted>)"
	}

	## A message authentication code from `Secret.sign`.
	Mac :: { bytes : List(U8) }.{

		from_bytes : List(U8) -> Mac
		from_bytes = |bytes| Mac.{ bytes }

		from_base64url : Str -> Try(Mac, [InvalidBase64])
		from_base64url = |text| base64url_decode(text).map_ok(|bytes| Mac.{ bytes })

		to_bytes : Mac -> List(U8)
		to_bytes = |mac| mac.bytes

		to_hex : Mac -> Str
		to_hex = |mac| hex_encode(mac.bytes)

		to_base64url : Mac -> Str
		to_base64url = |mac| base64url_encode(mac.bytes)

		## Compares in constant time.
		is_eq : Mac, Mac -> Bool
		is_eq = |a, b| constant_time_eq(a.bytes, b.bytes)

		to_inspect : Mac -> Str
		to_inspect = |_| "Mac(<redacted>)"
	}

	## Lowercase hex.
	hex_encode : List(U8) -> Str
	hex_encode = |bytes| {
		var $out = List.with_capacity(bytes.len() * 2)
		for byte in bytes {
			$out = $out.append(hex_char(byte // 16)).append(hex_char(byte % 16))
		}
		Str.from_utf8_lossy($out)
	}

	hex_value : U8 -> Try(U8, [NotHex])
	hex_value = |byte|
		if byte >= '0' and byte <= '9' {
			Ok(byte - '0')
		} else if byte >= 'a' and byte <= 'f' {
			Ok(byte - 'a' + 10)
		} else if byte >= 'A' and byte <= 'F' {
			Ok(byte - 'A' + 10)
		} else {
			Err(NotHex)
		}

	## Decode hex in either case.
	hex_decode : Str -> Try(List(U8), [InvalidHex])
	hex_decode = |text| {
		chars = text.to_utf8()
		n = chars.len()
		if n % 2 != 0 {
			return Err(InvalidHex)
		}
		var $out = List.with_capacity(n // 2)
		var $i = 0
		while $i < n {
			match (hex_value(chars.get($i) ?? 0), hex_value(chars.get($i + 1) ?? 0)) {
				(Ok(high), Ok(low)) => {
					$out = $out.append(high * 16 + low)
				}

				_ => return Err(InvalidHex)
			}
			$i = $i + 2
		}
		Ok($out)
	}

	base64_encode : List(U8) -> Str
	base64_encode = |bytes| encode_base64(bytes, Standard)

	## Decode standard base64 with exact padding.
	base64_decode : Str -> Try(List(U8), [InvalidBase64])
	base64_decode = |text| decode_base64(text, Standard)

	## URL- and cookie-safe base64 without padding.
	base64url_encode : List(U8) -> Str
	base64url_encode = |bytes| encode_base64(bytes, Url)

	## Decode base64url, with or without padding.
	base64url_decode : Str -> Try(List(U8), [InvalidBase64])
	base64url_decode = |text| decode_base64(text, Url)

	sha256 : List(U8) -> Digest
	sha256 = |bytes| Digest.{ bytes: sha256_bytes(bytes) }

	## A lowercase hex digest for checksums and lookup keys. For secrets, compare
	## `sha256` digests.
	sha256_hex : List(U8) -> Str
	sha256_hex = |bytes| hex_encode(sha256_bytes(bytes))

	## HMAC-SHA256 (RFC 2104) as bytes, for protocols that use a MAC as the next key
	## (AWS Signature Version 4). For a MAC to compare later, use `Secret.sign`.
	##
	## ```roc
	## Codec.hex_encode(Codec.hmac_sha256("Jefe".to_utf8(), "what do ya want for nothing?".to_utf8()))
	## # "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
	## ```
	hmac_sha256 : List(U8), List(U8) -> List(U8)
	hmac_sha256 = |key, message| {
		block_key = if (key.len() > 64) sha256_bytes(key) else key
		padded = block_key.concat(List.repeat(0, 64 - block_key.len()))
		inner_pad = padded.map(|byte| byte.bitwise_xor(0x36))
		outer_pad = padded.map(|byte| byte.bitwise_xor(0x5c))
		inner = Crypto.SHA256.Hasher.empty().write(inner_pad).write(message).finish().to_bytes()
		Crypto.SHA256.Hasher.empty().write(outer_pad).write(inner).finish().to_bytes()
	}

	## Compare in time that depends only on length, which is not treated as secret.
	constant_time_eq : List(U8), List(U8) -> Bool
	constant_time_eq = |a, b|
		if a.len() != b.len() {
			False
		} else {
			var $diff = 0.U8
			var $i = 0
			for x in a {
				$diff = $diff.bitwise_or(x.bitwise_xor(b.get($i) ?? 0))
				$i = $i + 1
			}
			$diff == 0
		}
}

sha256_bytes : List(U8) -> List(U8)
sha256_bytes = |bytes| Crypto.SHA256.hash(bytes).to_bytes()

hex_char : U8 -> U8
hex_char = |n| if (n < 10) '0' + n else 'a' + n - 10

sextet_char : U8, [Standard, Url] -> U8
sextet_char = |n, alphabet|
	if n < 26 {
		'A' + n
	} else if n < 52 {
		'a' + (n - 26)
	} else if n < 62 {
		'0' + (n - 52)
	} else if n == 62 {
		if (alphabet == Url) '-' else '+'
	} else {
		if (alphabet == Url) '_' else '/'
	}

sextet_value : U8, [Standard, Url] -> Try(U8, [InvalidBase64])
sextet_value = |byte, alphabet|
	if byte >= 'A' and byte <= 'Z' {
		Ok(byte - 'A')
	} else if byte >= 'a' and byte <= 'z' {
		Ok(byte - 'a' + 26)
	} else if byte >= '0' and byte <= '9' {
		Ok(byte - '0' + 52)
	} else if alphabet == Url and byte == '-' {
		Ok(62)
	} else if alphabet == Url and byte == '_' {
		Ok(63)
	} else if alphabet == Standard and byte == '+' {
		Ok(62)
	} else if alphabet == Standard and byte == '/' {
		Ok(63)
	} else {
		Err(InvalidBase64)
	}

encode_base64 : List(U8), [Standard, Url] -> Str
encode_base64 = |bytes, alphabet| {
	n = bytes.len()
	char = |sextet| sextet_char(sextet, alphabet)
	var $out = List.with_capacity((n + 2) // 3 * 4)
	var $i = 0
	while $i + 3 <= n {
		b0 = bytes.get($i) ?? 0
		b1 = bytes.get($i + 1) ?? 0
		b2 = bytes.get($i + 2) ?? 0
		$out =
			$out
				.append(char(b0.shr_wrap(2)))
				.append(char(b0.bitwise_and(0x03).shl_wrap(4).bitwise_or(b1.shr_wrap(4))))
				.append(char(b1.bitwise_and(0x0F).shl_wrap(2).bitwise_or(b2.shr_wrap(6))))
				.append(char(b2.bitwise_and(0x3F)))
		$i = $i + 3
	}
	remaining = n - $i
	if remaining == 1 {
		b0 = bytes.get($i) ?? 0
		$out =
			$out
				.append(char(b0.shr_wrap(2)))
				.append(char(b0.bitwise_and(0x03).shl_wrap(4)))
		if alphabet == Standard {
			$out = $out.append('=').append('=')
		}
	} else if remaining == 2 {
		b0 = bytes.get($i) ?? 0
		b1 = bytes.get($i + 1) ?? 0
		$out =
			$out
				.append(char(b0.shr_wrap(2)))
				.append(char(b0.bitwise_and(0x03).shl_wrap(4).bitwise_or(b1.shr_wrap(4))))
				.append(char(b1.bitwise_and(0x0F).shl_wrap(2)))
		if alphabet == Standard {
			$out = $out.append('=')
		}
	}
	Str.from_utf8_lossy($out)
}

decode_base64 : Str, [Standard, Url] -> Try(List(U8), [InvalidBase64])
decode_base64 = |text, alphabet| {
	chars = text.to_utf8()
	total = chars.len()
	var $padding = 0
	while $padding < total and (chars.get(total - 1 - $padding) ?? 0) == '=' {
		$padding = $padding + 1
	}
	body = total - $padding
	tail = body % 4
	exact_padding = if (tail == 0) 0 else 4 - tail
	padding_ok =
		if alphabet == Standard {
			$padding == exact_padding
		} else {
			$padding == 0 or $padding == exact_padding
		}
	if tail == 1 or !padding_ok {
		return Err(InvalidBase64)
	}
	sextet = |at| sextet_value(chars.get(at) ?? 0, alphabet)
	var $out = List.with_capacity(body // 4 * 3 + 2)
	var $i = 0
	while $i + 4 <= body {
		match (sextet($i), sextet($i + 1), sextet($i + 2), sextet($i + 3)) {
			(Ok(v0), Ok(v1), Ok(v2), Ok(v3)) => {
				$out =
					$out
						.append(v0.shl_wrap(2).bitwise_or(v1.shr_wrap(4)))
						.append(v1.shl_wrap(4).bitwise_or(v2.shr_wrap(2)))
						.append(v2.shl_wrap(6).bitwise_or(v3))
			}

			_ => return Err(InvalidBase64)
		}
		$i = $i + 4
	}
	if tail == 2 {
		match (sextet($i), sextet($i + 1)) {
			(Ok(v0), Ok(v1)) =>
				if v1.bitwise_and(0x0F) == 0 {
					Ok($out.append(v0.shl_wrap(2).bitwise_or(v1.shr_wrap(4))))
				} else {
					Err(InvalidBase64)
				}

			_ => Err(InvalidBase64)
		}
	} else if tail == 3 {
		match (sextet($i), sextet($i + 1), sextet($i + 2)) {
			(Ok(v0), Ok(v1), Ok(v2)) =>
				if v2.bitwise_and(0x03) == 0 {
					first = v0.shl_wrap(2).bitwise_or(v1.shr_wrap(4))
					second = v1.shl_wrap(4).bitwise_or(v2.shr_wrap(2))
					Ok($out.append(first).append(second))
				} else {
					Err(InvalidBase64)
				}

			_ => Err(InvalidBase64)
		}
	} else {
		Ok($out)
	}
}

lcg_bytes : U64, U64 -> List(U8)
lcg_bytes = |seed, count| {
	var $state = seed
	var $out = List.with_capacity(count)
	for _ in (0.U64).until(count) {
		$state = $state.times_wrap(6364136223846793005).plus_wrap(1442695040888963407)
		$out = $out.append($state.shr_wrap(56).to_u8_wrap())
	}
	$out
}

expect Codec.hex_encode("foobar".to_utf8()) == "666f6f626172"
expect Codec.hex_decode("666F6F626172") == Ok("foobar".to_utf8())
expect Codec.hex_decode("666f6F626172") == Ok("foobar".to_utf8())
expect Codec.hex_encode([]) == "" and Codec.hex_decode("") == Ok([])
expect Codec.hex_encode([0x00, 0x0F, 0xF0, 0xFF]) == "000ff0ff"
expect Codec.hex_decode("abc") == Err(InvalidHex)
expect Codec.hex_decode("zz") == Err(InvalidHex)
expect Codec.hex_decode("0x12") == Err(InvalidHex)
expect Codec.hex_decode("12 34") == Err(InvalidHex)
expect Codec.hex_decode("１２") == Err(InvalidHex)

expect Codec.base64_encode([]) == ""
expect Codec.base64_encode("f".to_utf8()) == "Zg=="
expect Codec.base64_encode("fo".to_utf8()) == "Zm8="
expect Codec.base64_encode("foo".to_utf8()) == "Zm9v"
expect Codec.base64_encode("foob".to_utf8()) == "Zm9vYg=="
expect Codec.base64_encode("fooba".to_utf8()) == "Zm9vYmE="
expect Codec.base64_encode("foobar".to_utf8()) == "Zm9vYmFy"
expect Codec.base64_decode("") == Ok([])
expect Codec.base64_decode("Zg==") == Ok("f".to_utf8())
expect Codec.base64_decode("Zm8=") == Ok("fo".to_utf8())
expect Codec.base64_decode("Zm9v") == Ok("foo".to_utf8())
expect Codec.base64_decode("Zm9vYg==") == Ok("foob".to_utf8())
expect Codec.base64_decode("Zm9vYmE=") == Ok("fooba".to_utf8())
expect Codec.base64_decode("Zm9vYmFy") == Ok("foobar".to_utf8())

expect Codec.base64_encode([0xFB, 0xFF]) == "+/8="
expect Codec.base64url_encode([0xFB, 0xFF]) == "-_8"
expect Codec.base64_decode("+/8=") == Ok([0xFB, 0xFF])
expect Codec.base64url_decode("-_8") == Ok([0xFB, 0xFF])
expect Codec.base64url_decode("-_8=") == Ok([0xFB, 0xFF])
expect Codec.base64_decode("-_8=") == Err(InvalidBase64)
expect Codec.base64url_decode("+/8") == Err(InvalidBase64)
expect Codec.base64url_encode("foob".to_utf8()) == "Zm9vYg"
expect Codec.base64url_decode("Zm9vYg") == Ok("foob".to_utf8())
expect Codec.base64url_decode("Zm9vYg==") == Ok("foob".to_utf8())

expect Codec.base64_decode("Zg") == Err(InvalidBase64)
expect Codec.base64_decode("Zg=") == Err(InvalidBase64)
expect Codec.base64_decode("Zg===") == Err(InvalidBase64)
expect Codec.base64url_decode("Zg=") == Err(InvalidBase64)
expect Codec.base64url_decode("Zm9v=") == Err(InvalidBase64)
expect Codec.base64url_decode("Zm9v====") == Err(InvalidBase64)

expect Codec.base64_decode("A") == Err(InvalidBase64)
expect Codec.base64url_decode("A") == Err(InvalidBase64)
expect Codec.base64url_decode("AAAAA") == Err(InvalidBase64)
expect Codec.base64_decode("A===") == Err(InvalidBase64)
expect Codec.base64_decode("====") == Err(InvalidBase64)
expect Codec.base64url_decode("=") == Err(InvalidBase64)
expect Codec.base64_decode("Zg==Zg==") == Err(InvalidBase64)
expect Codec.base64_decode("Z=g=") == Err(InvalidBase64)
expect Codec.base64_decode("Zm9v YmFy") == Err(InvalidBase64)
expect Codec.base64_decode("Zm9vYmFy\n") == Err(InvalidBase64)
expect Codec.base64url_decode("Zm9v.mFy") == Err(InvalidBase64)
expect Codec.base64url_decode("Zm9vYmF\u(0)") == Err(InvalidBase64)
expect Codec.base64url_decode("Zm9vYmé") == Err(InvalidBase64)

expect Codec.base64_decode("Zh==") == Err(InvalidBase64)
expect Codec.base64_decode("Zm9=") == Err(InvalidBase64)
expect Codec.base64url_decode("Zh") == Err(InvalidBase64)
expect Codec.base64url_decode("Zm9") == Err(InvalidBase64)

expect {
	List.from_iter((0.U64).until(100)).all(
		|n| {
			bytes = lcg_bytes(n + 1, n)
			Codec.base64_decode(Codec.base64_encode(bytes)) == Ok(bytes)
				and Codec.base64url_decode(Codec.base64url_encode(bytes)) == Ok(bytes)
				and Codec.hex_decode(Codec.hex_encode(bytes)) == Ok(bytes)
				and Codec.base64url_encode(bytes).count_utf8_bytes() == (n * 4 + 2) // 3
				and Codec.base64_encode(bytes).count_utf8_bytes() == (n + 2) // 3 * 4
		},
	)
}

expect {
	all_bytes = List.from_iter((0.U64).until(256)).map(|n| n.to_u8_wrap())
	Codec.base64_decode(Codec.base64_encode(all_bytes)) == Ok(all_bytes) and Codec.base64url_decode(Codec.base64url_encode(all_bytes)) == Ok(all_bytes)
}

expect Codec.sha256("abc".to_utf8()).to_hex() == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
expect Codec.sha256_hex("abc".to_utf8()) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

expect Codec.hex_encode(Codec.hmac_sha256(List.repeat(0x0b, 20), "Hi There".to_utf8())) == "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"

expect Codec.hex_encode(Codec.hmac_sha256("Jefe".to_utf8(), "what do ya want for nothing?".to_utf8())) == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"

expect Codec.hex_encode(Codec.hmac_sha256(List.repeat(0xaa, 20), List.repeat(0xdd, 50))) == "773ea91e36800e46854db8ebd09181a72959098b3ef8c122d9635514ced565fe"

expect Codec.hex_encode(Codec.hmac_sha256(List.from_iter((1.U64).until(26)).map(|n| n.to_u8_wrap()), List.repeat(0xcd, 50))) == "82558a389a443c0ea4cc819899f2083a85f0faa3e578f8077a2e3ff46729665b"

expect Codec.hex_encode(Codec.hmac_sha256(List.repeat(0x0c, 20), "Test With Truncation".to_utf8()).take_first(16)) == "a3b6167473100ee06e0c796c2955552b"

expect Codec.hex_encode(Codec.hmac_sha256(List.repeat(0xaa, 131), "Test Using Larger Than Block-Size Key - Hash Key First".to_utf8())) == "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"

expect Codec.hex_encode(Codec.hmac_sha256(List.repeat(0xaa, 131), "This is a test using a larger than block-size key and a larger than block-size data. The key needs to be hashed before being used by the HMAC algorithm.".to_utf8())) == "9b09ffa71b942fcb27635fbcd5b0e944bfdc63644f0713938a7f51535c3a35e2"

expect Codec.hex_encode(Codec.hmac_sha256(List.repeat('k', 64), "msg".to_utf8())) == "d62ad25bb128e96ab6ef43464aaf2bb91b5b85f013381e9ba6be747e8d0911b2"
expect Codec.hex_encode(Codec.hmac_sha256(List.repeat('k', 65), "msg".to_utf8())) == "c65585780e821bd312cfaa440c33cb28d6af6b323d4977ae83934834ce589e38"
expect Codec.hex_encode(Codec.hmac_sha256([], [])) == "b613679a0814d9ec772f95d778c35fc5ff1697c493715653c6c712144292c5ad"

expect {
	key = List.repeat(0x42, 65)
	Codec.hmac_sha256(key, "m".to_utf8()) == Codec.hmac_sha256(Codec.sha256(key).to_bytes(), "m".to_utf8())
}

expect Codec.constant_time_eq([], [])
expect Codec.constant_time_eq([1, 2, 3], [1, 2, 3])
expect !Codec.constant_time_eq([1, 2, 3], [1, 2, 4])
expect !Codec.constant_time_eq([0, 2, 3], [1, 2, 3])
expect !Codec.constant_time_eq([1, 2, 3], [1, 2])
expect !Codec.constant_time_eq([1, 2], [1, 2, 3])
expect !Codec.constant_time_eq([], [0])
expect !Codec.constant_time_eq([0x80], [0x00])

expect {
	mac = Codec.hmac_sha256("key".to_utf8(), "message".to_utf8())
	Codec.constant_time_eq(mac, Codec.hmac_sha256("key".to_utf8(), "message".to_utf8()))
		and !Codec.constant_time_eq(mac, Codec.hmac_sha256("key".to_utf8(), "messagf".to_utf8()))
}

expect Codec.sha256("abc".to_utf8()) == Codec.sha256("abc".to_utf8())
expect Codec.sha256("abc".to_utf8()) != Codec.sha256("abd".to_utf8())
expect Codec.sha256([]).to_bytes().len() == 32
expect Codec.Digest.from_hex("BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD") == Ok(Codec.sha256("abc".to_utf8()))
expect Codec.Digest.from_hex("not hex").is_err()
expect Codec.Digest.from_bytes(Codec.sha256("abc".to_utf8()).to_bytes()) == Codec.sha256("abc".to_utf8())
expect Codec.Digest.from_bytes([1, 2]) != Codec.Digest.from_bytes([1, 2, 3])
expect Codec.sha256("f".to_utf8()).to_base64url() == Codec.base64url_encode(Codec.sha256("f".to_utf8()).to_bytes())
expect Str.inspect(Codec.sha256("password".to_utf8())) == "Digest(<redacted>)"
expect Str.inspect({ token: Codec.Mac.from_bytes([1, 2, 3]) }) == "{ token: Mac(<redacted>) }"
expect Codec.Mac.from_base64url("AQID") == Ok(Codec.Mac.from_bytes([1, 2, 3]))
expect Codec.Mac.from_base64url("A") == Err(InvalidBase64)
expect Codec.Mac.from_bytes([1, 2, 3]).to_hex() == "010203"
expect Codec.Mac.from_bytes([0xFB, 0xFF]).to_base64url() == "-_8"
expect Codec.Mac.from_bytes([1, 2, 3]) != Codec.Mac.from_bytes([1, 2, 4])
expect Codec.Mac.from_bytes([1, 2, 3]).to_bytes() == [1, 2, 3]
