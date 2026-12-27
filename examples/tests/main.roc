app [main!] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
}

## The todo example over real HTTP, and Rook's request benchmark against a
## server with no framework. `zig build examples/smoke` and
## `zig build examples/bench` build what each needs, then run this app from
## examples/.

import pf.OsStr
import pf.Stderr
import Bench
import Potluck
import Smoke

usage = "usage: http-tests smoke | potluck | bench [--rounds N] [--seconds N] [--connections N]"

main! = |args| {
	result = match args.map(OsStr.display) {
		["smoke"] => Smoke.run!()
		["potluck"] => Potluck.run!()
		["bench", .. as options] => Bench.run!(options)
		_ => Err(usage)
	}
	match result {
		Ok({}) => Ok({})
		Err(message) => {
			_ = Stderr.line!(message)
			Err(Exit(1.I32))
		}
	}
}
