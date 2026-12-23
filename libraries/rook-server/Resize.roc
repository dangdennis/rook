import pf.Cmd
import pf.Env
import pf.Path
import pf.Random
import rook.Codec

## The Rust helper gets only a generated local path and numeric options. Keep
## credentials out of the child, and remove the input even on timeout.
Resize :: [].{
	webp! : List(U8), { width : U64, height : U64, quality : U64 } => Try(List(U8), [Unavailable])
	webp! = |bytes, cover| {
		name = Codec.hex_encode(Random.bytes!(16) ? |_| Unavailable)
		dir = Env.temp_dir!().join("rook-${name}")
		dir.create_dir!() ? |_| Unavailable
		result = convert!(dir.join("source"), bytes, cover)
		dir.delete_all!() ? |_| Unavailable
		result
	}
}

convert! : Path, List(U8), { width : U64, height : U64, quality : U64 } => Try(List(U8), [Unavailable])
convert! = |file, bytes, cover| {
	file.write_bytes!(bytes) ? |_| Unavailable
	result = Cmd.new_str("./build/rook-resize")
		.clear_envs()
		.args_str([file.display(), cover.width.to_str(), cover.height.to_str(), cover.quality.to_str()])
		.with_timeout_millis(10000)
		.with_output_limits({ stdout_bytes: 4 * 1024 * 1024, stderr_bytes: 4096 })
		.exec_output_bytes!() ? |_| Unavailable
	Ok(result.stdout_bytes)
}
