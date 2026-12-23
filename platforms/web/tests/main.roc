app [main!] {
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import pf.OsStr
import pf.Stderr
import DbosVerify

usage = "usage: web-tests dbos PROBE WORKER"

main! = |args| {
	result = match args.map(OsStr.display) {
		["dbos", probe, worker] => DbosVerify.run!(probe, worker)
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
