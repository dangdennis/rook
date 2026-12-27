app [Context, program] {
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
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
