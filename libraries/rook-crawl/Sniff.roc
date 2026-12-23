import rook.MediaType

## Identify a file by its leading bytes, never by its URL or `Content-Type`, so an HTML
## error page sent for an image is caught before it is stored.
Sniff :: [].{

	Format : [Png, Jpeg, Gif, Webp]

	media_type : Format -> MediaType
	media_type = |format| match format {
		Png => "image/png"
		Jpeg => "image/jpeg"
		Gif => "image/gif"
		Webp => "image/webp"
	}

	from_media_type : Str -> Try(Format, [Unsupported])
	from_media_type = |text| {
		found = [Png, Jpeg, Gif, Webp].find_first(|format| media_type(format).to_str() == text)
		found.map_err(|_| Unsupported)
	}

	extension : Format -> Str
	extension = |format| match format {
		Png => "png"
		Jpeg => "jpg"
		Gif => "gif"
		Webp => "webp"
	}

	## Identify the signature in at least 32 bytes. Success does not mean the file
	## decodes.
	image : List(U8) -> Try(Format, [Truncated, Unsupported])
	image = |bytes| {
		if bytes.len() < 32 {
			return Err(Truncated)
		}
		if bytes.take_first(8) == [137, 80, 78, 71, 13, 10, 26, 10] {
			Ok(Png)
		}
		else if bytes.take_first(3) == [255, 216, 255] {
			Ok(Jpeg)
		}
		else if bytes.take_first(6) == "GIF89a".to_utf8() or bytes.take_first(6) == "GIF87a".to_utf8() {
			Ok(Gif)
		}
		else if bytes.take_first(4) == "RIFF".to_utf8() and bytes.sublist({ start: 8, len: 4 }) == "WEBP".to_utf8() {
			# A RIFF container whose form type, after the 4-byte size, is WEBP.
			Ok(Webp)
		}
		else {
			Err(Unsupported)
		}
	}

	Info : { format : Format, width : U32, height : U32 }

	## Read the format and nonzero dimensions from the header without decoding pixels.
	inspect : List(U8) -> Try(Info, [Truncated, Unsupported])
	inspect = |bytes| {
		format = image(bytes)?
		size = match format {
			Png => png_size(bytes)
			Jpeg => jpeg_size(bytes)
			Gif => Ok({ width: le16(bytes, 6), height: le16(bytes, 8) })
			Webp => webp_size(bytes)
		}?
		if size.width == 0 or size.height == 0 {
			Err(Unsupported)
		} else {
			Ok({ format, width: size.width, height: size.height })
		}
	}
}

byte : List(U8), U64 -> U32
byte = |bytes, at| (bytes.get(at) ?? 0).to_u32()

be16 : List(U8), U64 -> U32
be16 = |bytes, at| byte(bytes, at) * 256 + byte(bytes, at + 1)

le16 : List(U8), U64 -> U32
le16 = |bytes, at| byte(bytes, at) + byte(bytes, at + 1) * 256

le24 : List(U8), U64 -> U32
le24 = |bytes, at| le16(bytes, at) + byte(bytes, at + 2) * 65536

be32 : List(U8), U64 -> U32
be32 = |bytes, at| be16(bytes, at) * 65536 + be16(bytes, at + 2)

png_size : List(U8) -> Try({ width : U32, height : U32 }, [Truncated, Unsupported])
png_size = |bytes|
	if bytes.sublist({ start: 12, len: 4 }) == "IHDR".to_utf8() {
		Ok({ width: be32(bytes, 16), height: be32(bytes, 20) })
	} else {
		Err(Unsupported)
	}

jpeg_size : List(U8) -> Try({ width : U32, height : U32 }, [Truncated, Unsupported])
jpeg_size = |bytes| {
	var $at = 2.U64
	while True {
		if $at + 9 > bytes.len() {
			return Err(Truncated)
		}
		if bytes.get($at) != Ok(255) {
			return Err(Unsupported)
		}
		marker = bytes.get($at + 1) ?? 0
		if marker == 255 {
			$at = $at + 1
		} else if marker == 1 or (marker >= 208 and marker <= 215) {
			$at = $at + 2
		} else if marker == 217 or marker == 218 {
			return Err(Unsupported)
		} else if marker >= 192 and marker <= 207 and marker != 196 and marker != 200 and marker != 204 {
			return Ok({ width: be16(bytes, $at + 7), height: be16(bytes, $at + 5) })
		} else {
			length = be16(bytes, $at + 2).to_u64()
			if length < 2 {
				return Err(Unsupported)
			}
			$at = $at + 2 + length
		}
	}
}

webp_size : List(U8) -> Try({ width : U32, height : U32 }, [Truncated, Unsupported])
webp_size = |bytes| {
	chunk = Str.from_utf8_lossy(bytes.sublist({ start: 12, len: 4 }))
	if chunk == "VP8 " {
		if bytes.len() < 30 {
			Err(Truncated)
		} else if bytes.sublist({ start: 23, len: 3 }) != [157, 1, 42] {
			Err(Unsupported)
		} else {
			Ok({ width: le16(bytes, 26).bitwise_and(16383), height: le16(bytes, 28).bitwise_and(16383) })
		}
	} else if chunk == "VP8L" {
		if bytes.get(20) != Ok(47) {
			Err(Unsupported)
		} else {
			bits = le24(bytes, 21) + byte(bytes, 24) * 16777216
			Ok({ width: bits.bitwise_and(16383) + 1, height: (bits // 16384).bitwise_and(16383) + 1 })
		}
	} else if chunk == "VP8X" {
		Ok({ width: le24(bytes, 24) + 1, height: le24(bytes, 27) + 1 })
	} else {
		Err(Unsupported)
	}
}

expect Sniff.image([137, 80, 78, 71, 13, 10, 26, 10].concat(List.repeat(0, 24))) == Ok(Png)
expect Sniff.image([255, 216, 255].concat(List.repeat(0, 29))) == Ok(Jpeg)
expect Sniff.image("GIF89a".to_utf8().concat(List.repeat(0, 26))) == Ok(Gif)
expect Sniff.image("RIFF0000WEBP".to_utf8().concat(List.repeat(0, 20))) == Ok(Webp)
expect Sniff.image("<html>Denied: this is not an image</html>".to_utf8()) == Err(Unsupported)
expect Sniff.image([137, 80, 78, 71]) == Err(Truncated)

png_3x2 = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 3, 0, 0, 0, 2, 8, 6, 0, 0, 0, 0, 0, 0]

jpeg_640x480 = [255, 216, 255, 224, 0, 16, 74, 70, 73, 70, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0, 255, 192, 0, 17, 8, 1, 224, 2, 128, 3, 1, 34, 0, 2, 17, 1, 3, 17, 1]

gif_5x7 = "GIF89a".to_utf8().concat([5, 0, 7, 0]).concat(List.repeat(0, 22))

webp_lossy = "RIFF".to_utf8().concat([0, 0, 0, 0]).concat("WEBPVP8 ".to_utf8()).concat([0, 0, 0, 0, 0, 0, 0, 157, 1, 42, 32, 3, 88, 2, 0, 0])

webp_lossless = "RIFF".to_utf8().concat([0, 0, 0, 0]).concat("WEBPVP8L".to_utf8()).concat([0, 0, 0, 0, 47, 99, 64, 187, 0]).concat(List.repeat(0, 7))

webp_extended = "RIFF".to_utf8().concat([0, 0, 0, 0]).concat("WEBPVP8X".to_utf8()).concat([10, 0, 0, 0, 0, 0, 0, 0, 255, 3, 0, 199, 4, 0]).concat(List.repeat(0, 4))

expect Sniff.inspect(png_3x2) == Ok({ format: Png, width: 3, height: 2 })
expect Sniff.inspect(jpeg_640x480) == Ok({ format: Jpeg, width: 640, height: 480 })
expect Sniff.inspect(gif_5x7) == Ok({ format: Gif, width: 5, height: 7 })
expect Sniff.inspect(webp_lossy) == Ok({ format: Webp, width: 800, height: 600 })
expect Sniff.inspect(webp_lossless) == Ok({ format: Webp, width: 100, height: 750 })
expect Sniff.inspect(webp_extended) == Ok({ format: Webp, width: 1024, height: 1224 })

expect Sniff.inspect([255, 216, 255, 224, 0, 200].concat(List.repeat(0, 30))) == Err(Truncated)
expect Sniff.inspect([255, 216, 255, 218, 0, 2].concat(List.repeat(0, 30))) == Err(Unsupported)
expect Sniff.inspect(png_3x2.take_first(19).concat([0]).concat(png_3x2.drop_first(20))) == Err(Unsupported)
expect Sniff.inspect("<html>".to_utf8().concat(List.repeat(32, 30))) == Err(Unsupported)

expect [Png, Jpeg, Gif, Webp].all(|format| Sniff.from_media_type(Sniff.media_type(format).to_str()) == Ok(format))
expect Sniff.from_media_type("image/svg+xml") == Err(Unsupported)
expect Sniff.extension(Jpeg) == "jpg" and Sniff.extension(Webp) == "webp"
