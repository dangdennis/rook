app [main!] {
	common: "../common/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
}

import pf.OsStr
import pf.Stderr
import Examples
import Manual

main! = |args| {
	result = match args.map(OsStr.display) {
		["check", .. as paths] => Examples.check!(paths)
		["export", harness, manual] => Manual.export!(harness, manual)
		_ => Err("Usage: roc run tools/docs/main.roc check [PATH...] | export HARNESS MANUAL")
	}
	match result {
		Ok(_) => Ok({})
		Err(message) => {
			_ = Stderr.line!(message)
			Err(Exit(1.I32))
		}
	}
}
