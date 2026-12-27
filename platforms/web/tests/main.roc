app [main!] {
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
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
