import Codec
import Host

## AES-256-GCM. Bind each value to a stable, record-specific context.
Aead :: [].{
	Key :: { bytes : List(U8) }.{
		from_bytes : List(U8) -> Try(Key, [InvalidKey])
		from_bytes = |bytes| if (bytes.len() == 32) Ok(Key.{ bytes: bytes }) else Err(InvalidKey)

		from_hex : Str -> Try(Key, [InvalidKey])
		from_hex = |text| {
			if text.count_utf8_bytes() != 64 {
				return Err(InvalidKey)
			}
			from_bytes(Codec.hex_decode(text) ? |_| InvalidKey)
		}

		to_inspect : Key -> Str
		to_inspect = |_| "Key(<redacted>)"

		seal! : Key, { plaintext : List(U8), associated_data : List(U8) } => Try(Ciphertext, [InputTooLarge, Unavailable])
		seal! = |key, { plaintext, associated_data }| {
			bytes = Host.aead_seal!({ key: key.bytes, plaintext, associated_data })?
			Ok(Ciphertext.{ bytes: bytes })
		}

		open! : Key, { ciphertext : Ciphertext, associated_data : List(U8) } => Try(List(U8), [InputTooLarge, InvalidCiphertext])
		open! = |key, { ciphertext, associated_data }|
			Host.aead_open!({ key: key.bytes, ciphertext: ciphertext.bytes, associated_data })
	}

	## Nonce, ciphertext and authentication tag. Decoding checks framing only.
	## Only open! verifies authenticity.
	Ciphertext :: { bytes : List(U8) }.{
		from_bytes : List(U8) -> Try(Ciphertext, [InvalidCiphertext])
		from_bytes = |bytes| {
			if bytes.len() < 28 or bytes.len() > 12028 {
				return Err(InvalidCiphertext)
			}
			Ok(Ciphertext.{ bytes: bytes })
		}

		from_base64 : Str -> Try(Ciphertext, [InvalidCiphertext])
		from_base64 = |text| {
			if text.count_utf8_bytes() > 16040 {
				return Err(InvalidCiphertext)
			}
			from_bytes(Codec.base64_decode(text) ? |_| InvalidCiphertext)
		}

		to_bytes : Ciphertext -> List(U8)
		to_bytes = |sealed| sealed.bytes

		to_base64 : Ciphertext -> Str
		to_base64 = |sealed| Codec.base64_encode(sealed.bytes)

		to_inspect : Ciphertext -> Str
		to_inspect = |_| "Ciphertext(<redacted>)"
	}
}
