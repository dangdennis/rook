app [main!] {
	llm: "../main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	rook: "../../rook/main.roc",
}

import pf.Env
import pf.Http
import pf.OsStr
import pf.Sleep
import pf.Stderr
import pf.Stdout
import rook.JsonValue
import llm.Llm

## Asks a model a question. The model can call one tool, which counts words.
##
##     LLM_API_KEY=... example "How many words are in 'the quick brown fox'?"
##
## Environment variables:
## - `LLM_API`: `anthropic` (the default), `openai` for OpenAI's hosted API,
##   or `compatible` for an OpenAI-compatible message client.
## - `LLM_BASE_URL`: the server URL. `compatible` must have it, for example
##   `http://127.0.0.1:11434/v1`.
## - `LLM_MODEL`: the model. For Anthropic, the default is `claude-opus-5-5`.
main! = |args| {
	api = setting!("LLM_API") ?? "anthropic"
	key = setting!("LLM_API_KEY") ?? ""
	base_url = setting!("LLM_BASE_URL") ?? ""
	configured = match make_client(api, key, base_url) {
		Ok(made) => made
		Err(problem) => return fail!(problem, 2)
	}
	model = match setting!("LLM_MODEL") {
		Ok(name) => name
		Err(_) if api == "anthropic" => "claude-opus-5-5"
		Err(_) => return fail!("set LLM_MODEL", 2)
	}
	question = Str.join_with(args.map(OsStr.display), " ")
	if question.is_empty() {
		return fail!("ask a question: example WORDS...", 2)
	}
	extra = if (api == "anthropic") [("fallbacks", String("default"))] else []
	start = { ..Llm.chat(model, [Llm.user(question)]), system: "Use the word_count tool to count words.", tools: [word_count], extra }
	answer!(configured, start, 5)
}

## The client for the settings, or a sentence that names the setting at fault.
make_client : Str, Str, Str -> Try(Llm, Str)
make_client = |api, key, base_url| {
	bad_key = "LLM_API_KEY has a control character"
	bad_url = "LLM_BASE_URL requires HTTPS without a query or fragment. HTTP is limited to numeric loopback without credentials or custom headers."
	chosen = match api {
		"anthropic" => {
			anthropic = Llm.anthropic(key) ? |_| bad_key
			# If Claude refuses, this beta sends the request to a fallback model.
			anthropic.with_header("anthropic-beta", "server-side-fallback-2026-07-01") ? |_| "the anthropic-beta header is not valid"
		}
		"openai" => Llm.openai(key) ? |_| bad_key
		"compatible" =>
			Llm.openai_compatible({ base_url, api_key: key }) ? |problem|
				match problem {
					InvalidBaseUrl => bad_url
					InvalidKey => bad_key
				}
		_ => return Err("LLM_API must be anthropic, openai or compatible")
	}
	if base_url.is_empty() {
		Ok(chosen)
	} else {
		chosen.with_base_url(base_url).map_err(|_| bad_url)
	}
}

word_count : Llm.Tool
word_count = {
	name: "word_count",
	description: "Count the words in a text, splitting on spaces.",
	input_schema: Object([
		("type", String("object")),
		("properties", Object([("text", Object([("type", String("string"))]))])),
		("required", Array([String("text")])),
	]),
}

answer! : Llm, Llm.Chat, U64 => Try({}, [Exit(I32)])
answer! = |client, chat, rounds_left| {
	reply = match Llm.complete_retrying!(client, chat, 2, |req| Http.send!(req, {}), |ms| Sleep.millis!(ms) ?? {}) {
		Ok(r) => r
		Err(InvalidInput(problem)) => return fail!(problem, 2)
		Err(Transport(_)) => return fail!("the request could not be sent", 3)
		Err(Rejected(failure)) => return fail!("the API answered ${failure.status.to_str()} ${failure.kind}: ${failure.message}", 3)
		Err(InvalidResponse(problem)) => return fail!("unreadable response: ${problem}", 3)
	}
	usage = "${reply.model}: ${reply.usage.input_tokens.to_str()} tokens in, ${reply.usage.output_tokens.to_str()} out"
	Stderr.line!(usage) ?? {}
	match reply.stop {
		ToolUse if rounds_left > 0 => {
			results = Llm.tool_calls(reply).map(run_tool)
			next = { ..chat, messages: chat.messages.concat([Llm.assistant(reply), ToolResults(results)]) }
			answer!(client, next, rounds_left - 1)
		}
		Refusal(detail) => fail!("the model declined (${detail})", 4)
		_ => Stdout.line!(Llm.text(reply)).map_err(|_| Exit(5))
	}
}

run_tool : Llm.ToolCall -> Llm.ToolResult
run_tool = |call| {
	text = match JsonValue.parse(call.arguments) {
		Ok(input) => input.get("text") ?? Null
		Err(_) => Null
	}
	match (call.name, text.as_str()) {
		("word_count", Ok(words)) => { id: call.id, content: words.split_on(" ").drop_if(Str.is_empty).len().to_str(), is_error: False }
		_ => { id: call.id, content: "word_count needs a text argument", is_error: True }
	}
}

setting! : Str => Try(Str, [Missing])
setting! = |name|
	match Env.var_str!(OsStr.from_str(name)) {
		Ok(value) if !value.trim().is_empty() => Ok(value.trim())
		_ => Err(Missing)
	}

fail! : Str, I32 => Try({}, [Exit(I32)])
fail! = |message, code| {
	Stderr.line!("example: ${message}") ?? {}
	Err(Exit(code))
}
