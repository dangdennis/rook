import Secret
import Codec

## The app's signing keys: the current key signs, and previous keys still verify during
## a rotation. Keep previous keys only until the values they signed have expired.
KeyRing :: { current : Secret, previous : List(Secret) }.{

	new : { current : Secret, previous : List(Secret) } -> KeyRing
	new = |keys| KeyRing.(keys)

	single : Secret -> KeyRing
	single = |current| new({ current, previous: [] })

	is_rotating : KeyRing -> Bool
	is_rotating = |keys| !keys.previous.is_empty()

	sign : KeyRing, Str, List(U8) -> Codec.Mac
	sign = |keys, purpose, bytes| keys.current.sign(purpose, bytes)

	## Whether any key of the ring made `mac`.
	verify : KeyRing, Str, List(U8), Codec.Mac -> Bool
	verify = |keys, purpose, bytes, mac|
		[keys.current].concat(keys.previous).any(|key| key.verify(purpose, bytes, mac))

	to_inspect : KeyRing -> Str
	to_inspect = |_| "KeyRing(<redacted>)"
}
