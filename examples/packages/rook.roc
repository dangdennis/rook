# Route a request and render its response, without a server.
# Prints: Hello, Roc!
app [main!] {
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	rook: "../../libraries/rook/main.roc",
}

import pf.Stdout
import rook.App
import rook.Req
import rook.Res
import rook.Route
import rook.Testing

web = App.new([Route.get("/hello").capture_with("name", Route.text).handle(|input| Ok(Res.text("Hello, ${input.params.to_str()}!")))])

main! = |_| {
	client = Testing.client(web, {})
	Stdout.line!(client.send!(Req.get("/hello/Roc")).body_text())
}
