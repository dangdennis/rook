import pf.Cmd
import pf.Duration
import pf.Http
import pf.Monotonic
import pf.Sleep
import pf.Tcp
import http.Request

## Start an example server, wait until it answers, and stop it with
## everything it started.
Server :: [].{

	## Refuse to test, or stop, somebody else's server on `port`.
	require_free! : U16 => Try({}, Str)
	require_free! = |port| {
		probe = Tcp.listen!("127.0.0.1", port, Duration.seconds(5)) ? |_| "Port ${port.to_str()} is busy. Stop its server before running this."
		probe.close!() ? |_| "Cannot release the probe socket"
		Ok({})
	}

	## Spawn `command` and wait up to 15 seconds for `url` to answer 200.
	## Configure the command's output first: `Capture` keeps it for [stop!].
	start! = |command, url| {
		server = command.manage_tree(True).spawn!() ? |err| "Cannot start the server: ${Str.inspect(err)}"
		started = Monotonic.now!()
		while !answers!(url) {
			if server.poll!() != Ok(Running) {
				return Err("The server exited during startup:\n${stop!(server)}")
			}
			if Monotonic.elapsed!(started).is_gt(Duration.seconds(15)) {
				return Err("The server did not answer within 15 seconds:\n${stop!(server)}")
			}
			Sleep.millis!(50) ? |_| "Interrupted"
		}
		Ok(server)
	}

	## Kill the server and what it started, and return what it printed.
	stop! = |server| {
		_ = server.kill!()
		match server.wait!() {
			Ok(output) => Str.from_utf8_lossy(output.stdout_bytes)
			Err(_) => ""
		}
	}
}

answers! = |url|
	match Http.send!(Request.from_method(GET).with_uri(url).with_timeout(TimeoutMilliseconds(1000)), {}) {
		Ok(response) => response.status() == 200
		Err(_) => False
	}
