# Write a structured event.
# Prints: {"event":"job.completed","attempt":2}
app [main!] {
	log: "../../libraries/rook-log/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
}

import pf.Stdout
import log.Log

main! = |_| Stdout.line!(Log.event("job.completed").field("attempt", Number(2)).line(Json))
