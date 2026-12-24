# Ask a model a question. `send!` answers with a fixed reply here.
# On basic-cli a real one is `|request| Http.send!(request, {})`.
# Prints: Io
app [main!] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	llm: "../../libraries/llm/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
}

import pf.Stdout
import http.Response
import llm.Llm

reply = "{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"m\",\"content\":[{\"type\":\"text\",\"text\":\"Io\"}],\"stop_reason\":\"end_turn\",\"usage\":{\"input_tokens\":1,\"output_tokens\":1}}"

main! = |_| {
	client = Llm.anthropic("key") ? |_| Exit(1)
	answer = Llm.complete!(client, Llm.chat("m", [Llm.user("Name a moon.")]), |_| Ok(Response.from_status(200).with_body(reply.to_utf8()))) ? |_| Exit(1)
	Stdout.line!(Llm.text(answer))
}
