app [Context, program] {
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	serve: "../../libraries/rook-server/main.roc",
}

import pf.Env
import pf.Path
import pf.UnixTime
import rook.KeyRing
import serve.Serve
import Web

Context : Serve.Running(Web.Context)

program = Serve.test_program({
	web: || Web.web,
	init!: || {
		now = UnixTime.now!()
		dir = Env.temp_dir!()
		path = Path.unix("${Path.display(dir)}/rook-todo-test-${now.nanos_since_epoch().to_str()}.db")
		Web.init!({ db_path: Path.display(path), keys: KeyRing.single("a test secret that is at least thirty-two bytes"), secure_cookies: Bool.False })
	},
	tests: Web.tests,
})
