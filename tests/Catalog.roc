import Server
import Tool
import Value

Catalog :: [].{
	Content : { media : Str, schema : Str }

	Param : { name : Str, required : Bool, schema : Str }

	Response : { status : U16, location : Bool, content : List(Content) }

	Action : {
		body : List(Content),
		method : Str,
		name : Str,
		params : List(Param),
		path : Str,
		query : List(Param),
		responses : List(Response),
	}

	inspect! : Str, List((Str, Str)) => Try({ text : Str, actions : List(Action) }, Str)
	inspect! = |binary, env| {
		output = Server.run!(binary, [], env.append(("ROOK_INSPECT", "routes")), 10)?
		text = Str.from_utf8_lossy(output.stdout_bytes)
		if output.status != Exited(0) {
			return Err("${binary} could not list its routes: ${Str.inspect(output)}")
		}
		actions = Json.parse(text) ? |_| "${binary} printed no route catalog: ${text}"
		Ok({ text, actions })
	}

	openapi! : Str, Str, List(Action) => Try(Try(Str, Str), Str)
	openapi! = |helper, title, actions| {
		result = Tool.run!(helper, ["rook", "openapi", "--stdin", title], Json.to_str(actions))?
		Ok(if (result.ok) Ok(result.stdout) else Err(result.stderr))
	}

	spec! : Str, Str, List(Action) => Try(Value, Str)
	spec! = |helper, title, actions| {
		match openapi!(helper, title, actions)? {
			Ok(text) => Value.parse(text).map_err(|err| "Not an OpenAPI document (${err}): ${text}")
			Err(message) => Err("rook openapi rejected the catalog: ${message}")
		}
	}

	at : Value, List(Str) -> Try(Value, Str)
	at = |spec, path| Value.at(spec, ["paths"].concat(path))

	endpoints : Value -> List((Str, Str))
	endpoints = |spec| {
		paths = Value.at(spec, ["paths"]) ?? spec
		Value.keys(paths).join_map(
			|path| {
				methods = Value.at(paths, [path]) ?? paths
				Value.keys(methods).map(|method| (method.with_ascii_uppercased(), path))
			},
		)
	}
}
