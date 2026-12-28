app [main!] {
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
}

import pf.Cmd
import pf.Duration
import pf.OsStr
import pf.Path
import pf.Tcp

# roc install accepts URLs only. Serve exactly one local bundle to the real
# installer so checkout and release tests exercise the same installation path.
main! = |args| {
	(file, compiler) = match args {
		[archive] => (archive, "roc")
		[archive, roc] => (archive, roc)
		_ => return Err(Usage("roc run tools/install/main.roc PATH/TO/HASH.tar.zst [ROC]"))
	}
	archive = Path.unix(Str.from_utf8(file.to_bytes()) ? |_| BadPath)
	name = archive.filename()?.display()
	bytes = archive.read_bytes!()?
	timeout = Duration.seconds(10)
	listener = Tcp.listen!("127.0.0.1", 0, timeout)?
	port = listener.local_port!()?.to_str()
	path = "/${name}"
	url = OsStr.from_str("http://127.0.0.1:${port}${path}")
	child = Cmd.new(compiler).args(["install", "rook", url]).inherit_stdio().spawn!()?
	result = install!(listener, child, path, bytes, timeout)
	_ = listener.close!()
	_ = child.close!()
	result
}

# Roc can reject the shorthand before making any HTTP request. Check for
# an early exit while keeping the original ten-second connection deadline.
install! = |listener, child, path, bytes, timeout| {
	var $attempts = 40.U64
	while $attempts > 0 {
		match listener.accept!({ accept_timeout: After(Duration.millis(250)), io_timeout: timeout }) {
			Ok(connection) => {
				respond!(connection, path, bytes)?
				return status(child.wait!()?)
			}
			Err(TcpErr(TimedOut)) => match child.poll!()? {
				Finished(output) => return status(output)
				Running => {}
			}
			Err(reason) => return Err(reason)
		}
		$attempts = $attempts - 1
	}
	Err(InstallTimeout)
}

status : Cmd.Output -> Try({}, [InstallFailed])
status = |output| if (output.status == Exited(0)) Ok({}) else Err(InstallFailed)

respond! = |connection, path, bytes| {
	request = connection.read_line!()?
	if (!request.starts_with("GET ${path} HTTP/")) return Err(UnexpectedRequest)
	var $remaining = 64.U64
	while !connection.read_line!()?.is_empty() {
		if ($remaining == 0) return Err(TooManyHeaders)
		$remaining = $remaining - 1
	}
	connection.write_utf8!("HTTP/1.1 200 OK\r\nContent-Length: ${bytes.len().to_str()}\r\nConnection: close\r\n\r\n")?
	connection.write_bytes!(bytes)?
	Ok({})
}
