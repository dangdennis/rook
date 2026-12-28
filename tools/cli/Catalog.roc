import rook.JsonValue
import common.Files

Catalog :: [].{
	table : Str, Bool -> Try(Str, Str)
	table = |text, public| {
		rows : List({ method : Str, path : Str, name : Str, guarded : Bool })
		rows = JsonValue.parse_typed(text) ? |_| "Invalid route catalog"
		var $out = "METHOD  GUARD  PATH                             NAME\n"
		for row in rows {
			if !public or !row.guarded {
				guard = if (row.guarded) "yes" else "none"
				$out = $out.concat("${pad(row.method, 7)} ${pad(guard, 6)} ${pad(row.path, 32)} ${row.name}\n")
			}
		}
		Ok($out)
	}

	openapi : Str, Str -> Try(Str, Str)
	openapi = |title, text| {
		actions : List(Action)
		actions = JsonValue.parse_typed(text) ? |_| "Invalid route catalog JSON"
		var $names = Set.empty()
		var $paths = Dict.empty()
		var $order = []
		for action in actions {
			if (action.name.is_empty() or $names.contains(action.name)) return Err("Missing or duplicate operationId: '${action.name}'")
			$names = $names.insert(action.name)
			{ path, operation } = describe(action)?
			verb = if (action.method == "*") "x-rook-any" else action.method.with_ascii_lowercased()
			if !$paths.contains(path) {
				$order = $order.append(path)
			}
			methods = $paths.get(path) ?? []
			if (methods.any(|(key, _)| key == verb)) return Err("Duplicate endpoint ${verb} ${path}")
			$paths = $paths.insert(path, methods.append((verb, operation)))
		}
		paths = $paths
		fields = $order.map(|path| (path, Object(paths.get(path) ?? [])))
		doc : JsonValue
		doc = Object([
			("openapi", String("3.1.0")),
			("info", Object([("title", String(title)), ("version", String("1.0.0"))])),
			("paths", Object(fields)),
		])
		Ok(pretty(doc, "").concat("\n"))
	}
}

pad : Str, U64 -> Str
pad = |str, width| {
	n = str.to_utf8().keep_if(|c| c < 128 or c >= 192).len()
	str.concat(Str.repeat(" ", width - width.min(n)))
}

Content : { media : Str, schema : Str }

Action : {
	name : Str,
	method : Str,
	path : Str,
	params : List({ name : Str, schema : Str }),
	query : List({ name : Str, schema : Str, required : Bool }),
	body : List(Content),
	responses : List({ status : U16, location : Bool, content : List(Content) }),
}

describe : Action -> Try({ path : Str, operation : JsonValue }, Str)
describe = |action| {
	var $parts = action.path.split_on("/")
	var $params = []
	var $seen = Set.empty()
	for capture in action.params {
		name = capture.name
		wildcard = $parts.contains("*${name}")
		token = if (wildcard) "*${name}" else ":${name}"
		if (!$parts.contains(token)) return Err("Missing capture ${name} in ${action.path}")
		if ($seen.contains(name)) return Err("Duplicate parameter in ${action.name}")
		$seen = $seen.insert(name)
		$parts = $parts.map(|p| if (p == token) "{${name}}" else p)
		param = parameter("path", name, True, capture.schema)?
		$params = $params.append(if (wildcard) param.with_field("x-rook-wildcard", Bool(True)) else param)
	}
	$seen = Set.empty()
	for q in action.query {
		if ($seen.contains(q.name)) return Err("Duplicate parameter in ${action.name}")
		$seen = $seen.insert(q.name)
		$params = $params.append(parameter("query", q.name, q.required, q.schema)?)
	}
	initial : JsonValue
	initial = Object([("operationId", String(action.name)), ("responses", responses(action)?)])
	var $operation = initial
	if !$params.is_empty() {
		$operation = $operation.with_field("parameters", Array($params))
	}
	if !action.body.is_empty() {
		body = content(action.body, action.name)?
		$operation = $operation.with_field("requestBody", Object([("required", Bool(True)), ("content", body)]))
	}
	Ok({ path: Str.join_with($parts, "/"), operation: $operation })
}

parameter : Str, Str, Bool, Str -> Try(JsonValue, Str)
parameter = |kind, name, required, schema| Ok(
	Object([
		("in", String(kind)),
		("name", String(name)),
		("required", Bool(required)),
		("schema", parse_schema(schema)?),
	]),
)

content : List(Content), Str -> Try(JsonValue, Str)
content = |formats, name| {
	var $fields = []
	for format in formats {
		media = match format.media.split_first(";") {
			Err(_) => format.media.with_ascii_lowercased()
			Ok(parts) => "${parts.before.with_ascii_lowercased()};${parts.after}"
		}
		if ($fields.any(|(key, _)| key == media)) return Err("Duplicate media type ${media} in ${name}")
		$fields = $fields.append((media, Object([("schema", parse_schema(format.schema)?)])))
	}
	Ok(Object($fields))
}

responses : Action -> Try(JsonValue, Str)
responses = |action| {
	if (action.responses.is_empty()) return Ok(Object([("default", Object([("description", String("Application response"))]))]))
	var $fields = []
	for response in action.responses {
		status = response.status.to_str()
		if ($fields.any(|(key, _)| key == status)) return Err("Duplicate response status ${status} in ${action.name}")
		initial : JsonValue
		initial = Object([("description", String(phrase(response.status)))])
		var $entry = initial
		if !response.content.is_empty() {
			$entry = $entry.with_field("content", content(response.content, action.name)?)
		}
		if response.location {
			schema = Object([("type", String("string"))])
			$entry = $entry.with_field("headers", Object([("Location", Object([("schema", schema)]))]))
		}
		$fields = $fields.append((status, $entry))
	}
	Ok(Object($fields))
}

parse_schema : Str -> Try(JsonValue, Str)
parse_schema = |raw| {
	schema = JsonValue.parse(raw) ? |_| "Invalid JSON in schema"
	validate(schema)?
	Ok(schema)
}

validate : JsonValue -> Try({}, Str)
validate = |schema| match schema {
	Bool(_) => Ok({})
	Object(fields) => {
		var $required = []
		var $properties = []
		var $patterns = False
		for (key, child) in fields {
			match key {
				"required" => {
					items = child.as_list() ? |_| "Schema required must be an array of property names"
					for item in items {
						name = item.as_str() ? |_| "Schema required must be an array of property names"
						if ($required.contains(name)) return Err("Duplicate required property")
						$required = $required.append(name)
					}
				}
				"properties" | "patternProperties" | "$defs" | "dependentSchemas" => match child {
					Object(pairs) => {
						if key == "properties" {
							$properties = pairs.map(|(name, _)| name)
						}
						if key == "patternProperties" {
							$patterns = !pairs.is_empty()
						}
						for (_, sub) in pairs {
							validate(sub)?
						}
					}
					_ => {
						return Err("Schema ${key} must be an object")
					}
				}
				"items" | "contains" | "additionalProperties" | "if" | "then" | "else" | "not" | "propertyNames" | "unevaluatedProperties" | "unevaluatedItems" => validate(child)?
				"allOf" | "anyOf" | "oneOf" | "prefixItems" => {
					items = child.as_list() ? |_| "Schema ${key} must be an array"
					for item in items {
						validate(item)?
					}
				}
				_ => {}
			}
		}
		if !$patterns and schema.get("additionalProperties") == Ok(Bool(False)) {
			properties = $properties
			missing = $required.drop_if(|name| properties.contains(name)).sort_with(Files.order)
			if (!missing.is_empty()) return Err("Required properties excluded by closed schema: ['${Str.join_with(missing, "', '")}']")
		}
		Ok({})
	}
	_ => Err("Expected a JSON Schema object or boolean")
}

pretty : JsonValue, Str -> Str
pretty = |value, indent| {
	next = indent.concat("  ")
	sep = ",\n${next}"
	match value {
		Object(fields) if !fields.is_empty() => {
			lines = fields.map(|(key, item)| "${Json.to_str(key)}: ${pretty(item, next)}")
			"{\n${next}${Str.join_with(lines, sep)}\n${indent}}"
		}
		Array(items) if !items.is_empty() => {
			lines = items.map(|item| pretty(item, next))
			"[\n${next}${Str.join_with(lines, sep)}\n${indent}]"
		}
		_ => value.to_str()
	}
}

expect parse_schema("{\"additionalProperties\":false,\"required\":[\"b\",\"a\"]}") == Err("Required properties excluded by closed schema: ['a', 'b']")
expect parse_schema("{\"items\":{\"required\":[\"a\",\"a\"]}}") == Err("Duplicate required property")
expect Catalog.openapi("App", "[]").is_ok()
expect Catalog.table("[{\"method\":\"GET\",\"path\":\"/\",\"name\":\"home\",\"guarded\":true}]", True) == Catalog.table("[]", False)

phrase : U16 -> Str
phrase = |status| match status {
	100 => "Continue"
	101 => "Switching Protocols"
	102 => "Processing"
	103 => "Early Hints"
	200 => "OK"
	201 => "Created"
	202 => "Accepted"
	203 => "Non-Authoritative Information"
	204 => "No Content"
	205 => "Reset Content"
	206 => "Partial Content"
	207 => "Multi-Status"
	208 => "Already Reported"
	226 => "IM Used"
	300 => "Multiple Choices"
	301 => "Moved Permanently"
	302 => "Found"
	303 => "See Other"
	304 => "Not Modified"
	305 => "Use Proxy"
	307 => "Temporary Redirect"
	308 => "Permanent Redirect"
	400 => "Bad Request"
	401 => "Unauthorized"
	402 => "Payment Required"
	403 => "Forbidden"
	404 => "Not Found"
	405 => "Method Not Allowed"
	406 => "Not Acceptable"
	407 => "Proxy Authentication Required"
	408 => "Request Timeout"
	409 => "Conflict"
	410 => "Gone"
	411 => "Length Required"
	412 => "Precondition Failed"
	413 => "Content Too Large"
	414 => "URI Too Long"
	415 => "Unsupported Media Type"
	416 => "Range Not Satisfiable"
	417 => "Expectation Failed"
	418 => "I'm a Teapot"
	421 => "Misdirected Request"
	422 => "Unprocessable Content"
	423 => "Locked"
	424 => "Failed Dependency"
	425 => "Too Early"
	426 => "Upgrade Required"
	428 => "Precondition Required"
	429 => "Too Many Requests"
	431 => "Request Header Fields Too Large"
	451 => "Unavailable For Legal Reasons"
	500 => "Internal Server Error"
	501 => "Not Implemented"
	502 => "Bad Gateway"
	503 => "Service Unavailable"
	504 => "Gateway Timeout"
	505 => "HTTP Version Not Supported"
	506 => "Variant Also Negotiates"
	507 => "Insufficient Storage"
	508 => "Loop Detected"
	510 => "Not Extended"
	511 => "Network Authentication Required"
	_ => "HTTP ${status.to_str()}"
}

expect Catalog.openapi("App", "[]").is_ok()
expect Catalog.openapi("App", "[{\"method\":\"GET\",\"path\":\"/\",\"name\":\"\",\"params\":[],\"query\":[],\"body\":[],\"responses\":[]}]") == Err("Missing or duplicate operationId: ''")
expect parse_schema("{\"additionalProperties\":false,\"required\":[\"b\",\"a\"]}") == Err("Required properties excluded by closed schema: ['a', 'b']")
expect parse_schema("{\"items\":{\"required\":[\"a\",\"a\"]}}") == Err("Duplicate required property")
expect Catalog.table("[{\"method\":\"GET\",\"path\":\"/staff\",\"name\":\"staff\",\"guarded\":true}]", True) == Catalog.table("[]", True)
expect !Catalog.table("[{\"method\":\"GET\",\"path\":\"/staff\",\"name\":\"staff\"}]", True).is_ok()
