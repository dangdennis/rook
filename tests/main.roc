app [main!] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
}

import pf.OsStr
import pf.Stderr
import Assets
import Check
import Consumers
import Dbos
import DbosContract
import Examples
import Features
import Gallery
import Jobs
import Logs
import Orders
import Postgres
import PostgresPackage
import Routes
import Sql
import Temporal
import TemporalTls
import Verify

usage =
	\\usage: rook-tests test MANUAL HELLO COUNTER
	\\       rook-tests manual MANUAL [OUTPUT_DIR]
	\\       rook-tests starter HELLO
	\\       rook-tests sqlite-counter COUNTER
	\\       rook-tests assets HELPER
	\\       rook-tests logs
	\\       rook-tests consumers HELPER
	\\       rook-tests routes HELPER
	\\       rook-tests sql HELPER
	\\       rook-tests dbos WORKER DBOS_APP COUNTER
	\\       rook-tests postgres COUNTER PROBE
	\\       rook-tests postgres-package HELPER
	\\       rook-tests features HELPER
	\\       rook-tests orders-sqlite WORKER PROBE SERVICES
	\\       rook-tests orders-ssr WORKER CLIENT_DIR
	\\       rook-tests temporal EXAMPLE
	\\       rook-tests temporal-tls WORKER
	\\       rook-tests dbos-contract HELPER
	\\       rook-tests jobs APP PROBE
	\\
	\\Run from examples/:
	\\       rook-tests examples
	\\       rook-tests gallery HELPER
	\\       rook-tests gallery-postgres HELPER

main! = |args| {
	result = match args.map(OsStr.display) {
		["test", manual, hello, counter] => test!(manual, hello, counter)
		["manual", binary] => manual!(binary, Err(None))
		["manual", binary, output] => manual!(binary, Ok(output))
		["starter", binary] => Verify.starter!(binary)
		["sqlite-counter", binary] => Verify.sqlite_counter!(binary)
		["assets", helper] => Assets.run!(helper)
		["logs"] => Logs.run!({})
		["consumers", helper] => Consumers.run!(helper)
		["routes", helper] => Routes.run!(helper)
		["sql", helper] => Sql.run!(helper)
		["dbos", worker, probe, counter] => Dbos.run!(worker, probe, counter)
		["postgres", counter, probe] => Postgres.run!(counter, probe)
		["postgres-package", helper] => PostgresPackage.run!(helper)
		["features", helper] => Features.run!(helper)
		["orders-sqlite", worker, probe, services] => Orders.sqlite!(worker, probe, services)
		["orders-ssr", worker, client] => Orders.ssr!(worker, client)
		["temporal", example] => Temporal.run!(example)
		["temporal-tls", worker] => TemporalTls.run!(worker)
		["dbos-contract", helper] => DbosContract.run!(helper)
		["jobs", binary, probe] => Jobs.run!(binary, probe)
		["examples"] => Examples.run!({})
		["gallery", helper] => Gallery.run!(helper)
		["gallery-postgres", helper] => Gallery.postgres!(helper)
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

test! = |manual, hello, counter| {
	pages = Verify.manual!(manual, Err(None))?
	Verify.starter!(hello)?
	Verify.sqlite_counter!(counter)?
	Check.say!("Passed ${pages.to_str()} docs pages and SQLite counter, retries, restart, rollback and migration drift.")
}

manual! = |binary, output| {
	pages = Verify.manual!(binary, output)?
	Check.say!("Checked ${pages.to_str()} manual pages.")
}
