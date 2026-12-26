import rook.JsonValue
import Names

## What one resource module holds, read from the spec and the config: its
## types, the readers and form encoders they need, and its operations.
## `Emit` writes it as Roc. The package does not expose this module.
##
## The spec is OpenAPI 3 with Stripe's extensions where it has them:
## `x-stripeOperations` names a resource's methods and
## `x-expansionResources` marks a field that is an id unless expanded.
Model :: [].{

	## The type of one value. `Record` and `Choice` name a definition.
	Shape := [Text, Int, Float, Flag, Time, Currency, Limit, Ident(Str), Expandable(Str), Choice(Str), Many(Shape), Pairs, Json, Record(Str)]

	## A field of a record. `Clearable` is an optional request field that
	## Stripe erases when it gets an empty value.
	Field : { name : Str, json : Str, shape : Shape, presence : [Required, Optional, Clearable] }

	## A named type the module defines:
	## - `Object`: a record read from a response. `raw` keeps the whole JSON.
	## - `Enum`: a tag per value. A response enum also has `Other(Str)`.
	## - `Params`: a record of request fields with a default, `default`,
	##   that takes the required fields as arguments. `Update` params tell
	##   "leave alone" (`Keep`) from "erase" (`Clear`).
	Definition : [
		Object({ name : Str, doc : Str, fields : List(Field), raw : Bool }),
		Enum({ name : Str, values : List(Str), open : Bool }),
		Params({ name : Str, default : Str, fields : List(Field), style : [Create, Update], top : Bool }),
	]

	## What a call returns: the resource, the resource or the mark of its
	## deletion (getting a deleted customer), a page of it, nothing (a
	## delete), or JSON.
	Result : [Resource, ResourceOrDeleted, Page, Deleted, Json]

	Operation : {
		name : Str,
		doc : Str,
		verb : [Get, Post, Delete],
		path : List([Literal(Str), Param(Str)]),
		params : [None, Some(Str)],
		result : Result,
	}

	Module : {
		name : Str,
		doc : Str,
		resource : Str,
		kind : Str,
		definitions : List(Definition),
		expandable : List(Str),
		operations : List(Operation),
		skipped : List(Str),
	}

	## What the config says about one resource; see `Sdkgen.Resource`.
	Config : {
		name : Str,
		schema : Str,
		models : List(Str),
		methods : List({ name : Str, operation : Str, nested : [All, Only(List(Str))] }),
	}

	## Reads one resource module from the spec.
	build : JsonValue, Config -> Try(Module, [InvalidSpec(Str)])
	build = |spec, config| {
		schema = schema_named(spec, config.schema)?
		resource = Names.pascal(text_at(schema, "x-resourceId") ?? config.schema)
		kind = resource
		object = object_definition(spec, { models: config.models, kind, owner: "" }, [], resource, schema, True)?
		var $defs = object.defs
		var $operations = []
		var $skipped = []
		stripe_operations = (schema.get("x-stripeOperations") ?? Array([])).as_list() ?? []
		for method in config.methods {
			found = stripe_operations.find_first(|op| text_at(op, "method_name") == Ok(method.operation)) ? |_| InvalidSpec("${config.schema} has no operation ${method.operation}")
			built = operation(spec, kind, method, found, $defs)?
			$defs = built.defs
			$operations = $operations.append(built.operation)
			$skipped = $skipped.concat(built.skipped)
		}
		expandable = ((schema.get("x-expandableFields") ?? Array([])).as_list() ?? []).keep_oks(|value| value.as_str())
		Ok({
			name: config.name,
			doc: text_at(schema, "description") ?? "",
			resource,
			kind,
			definitions: $defs,
			expandable,
			operations: $operations,
			skipped: $skipped,
		})
	}

	## The `info.version` of the spec, such as `2026-12-16.endive`.
	version : JsonValue -> Try(Str, [InvalidSpec(Str)])
	version = |spec| {
		info = spec.get("info") ? |_| InvalidSpec("the spec has no info")
		text_at(info, "version").map_err(|_| InvalidSpec("the spec has no info.version"))
	}
}

Context : { models : List(Str), kind : Str, owner : Str }

Built : { shape : Model.Shape, defs : List(Model.Definition) }

text_at : JsonValue, Str -> Try(Str, [Missing])
text_at = |value, name|
	match value.get(name) {
		Ok(String(text)) => Ok(text)
		_ => Err(Missing)
	}

ref_name : JsonValue -> Try(Str, [Missing])
ref_name = |value| {
	ref = text_at(value, "$ref")?
	if (ref.starts_with("#/components/schemas/")) Ok(ref.drop_prefix("#/components/schemas/")) else Err(Missing)
}

schema_named : JsonValue, Str -> Try(JsonValue, [InvalidSpec(Str)])
schema_named = |spec, name| {
	components = spec.get("components") ? |_| InvalidSpec("the spec has no components")
	schemas = components.get("schemas") ? |_| InvalidSpec("the spec has no components.schemas")
	schemas.get(name).map_err(|_| InvalidSpec("the spec has no schema ${name}"))
}

fields_of : JsonValue -> List((Str, JsonValue))
fields_of = |value|
	match value {
		Object(fields) => fields
		_ => []
	}

items_of : JsonValue, Str -> List(JsonValue)
items_of = |value, name| ((value.get(name) ?? Array([])).as_list() ?? [])

has_definition : List(Model.Definition), Str -> Bool
has_definition = |defs, wanted|
	defs.any(
		|def|
			match def {
				Object({ name, doc: _, fields: _, raw: _ }) => name == wanted
				Enum({ name, values: _, open: _ }) => name == wanted
				Params({ name, default: _, fields: _, style: _, top: _ }) => name == wanted
			},
	)

## The record for an object schema, and every definition its fields need.
object_definition : JsonValue, Context, List(Model.Definition), Str, JsonValue, Bool -> Try({ defs : List(Model.Definition) }, [InvalidSpec(Str)])
object_definition = |spec, context, defs, name, schema, is_resource| {
	required = items_of(schema, "required").keep_oks(|value| value.as_str())
	owner = if (is_resource) "" else name
	var $defs = defs.append(Object({ name, doc: "", fields: [], raw: is_resource }))
	var $fields = []
	for (json, property) in fields_of(schema.get("properties") ?? Null) {
		if json != "object" {
			built = if is_resource and json == "id" {
				{ shape: Ident(context.kind), defs: $defs }
			} else {
				response_shape(spec, { ..context, owner }, $defs, json, property)?
			}
			$defs = built.defs
			nullable = property.get("nullable") == Ok(Bool(True))
			presence = if (required.contains(json) and !nullable) Required else Optional
			$fields = $fields.append({ name: Names.field(json), json, shape: built.shape, presence })
		}
	}
	doc = text_at(schema, "description") ?? ""
	Ok({ defs: $defs.map(|def| replace_object(def, name, doc, $fields)) })
}

replace_object : Model.Definition, Str, Str, List(Model.Field) -> Model.Definition
replace_object = |def, wanted, doc, fields|
	match def {
		Object(object) if object.name == wanted => Object({ ..object, doc, fields })
		_ => def
	}

## The shape of a response field. A schema the config does not list as a
## model, and a choice between several schemas, stay JSON.
response_shape : JsonValue, Context, List(Model.Definition), Str, JsonValue -> Try(Built, [InvalidSpec(Str)])
response_shape = |spec, context, defs, json, schema| {
	if schema.get("x-expansionResources") != Err(Missing) {
		return Ok({ shape: Expandable(expansion_kind(schema, json)), defs })
	}
	match ref_name(schema) {
		Ok(name) =>
			if !context.models.contains(name) {
				Ok({ shape: Json, defs })
			} else if has_definition(defs, Names.pascal(name)) {
				Ok({ shape: Record(Names.pascal(name)), defs })
			} else {
				target = schema_named(spec, name)?
				built = object_definition(spec, context, defs, Names.pascal(name), target, False)?
				Ok({ shape: Record(Names.pascal(name)), defs: built.defs })
			}
		Err(Missing) => plain_response_shape(spec, context, defs, json, schema)
	}
}

plain_response_shape : JsonValue, Context, List(Model.Definition), Str, JsonValue -> Try(Built, [InvalidSpec(Str)])
plain_response_shape = |spec, context, defs, json, schema| {
	any_of = items_of(schema, "anyOf")
	if !any_of.is_empty() {
		return match any_of {
			[only] => response_shape(spec, context, defs, json, only)
			_ => Ok({ shape: Json, defs })
		}
	}
	match text_at(schema, "type") {
		Ok("string") =>
			match items_of(schema, "enum").keep_oks(|value| value.as_str()) {
				[] => Ok({ shape: if (json == "currency") Currency else Text, defs })
				values => {
					name = "${context.owner}${Names.pascal(json)}"
					Ok({ shape: Choice(name), defs: add_enum(defs, name, values, True) })
				}
			}
		Ok("integer") => Ok({ shape: if (text_at(schema, "format") == Ok("unix-time")) Time else Int, defs })
		Ok("number") => Ok({ shape: Float, defs })
		Ok("boolean") => Ok({ shape: Flag, defs })
		Ok("array") => {
			item = response_shape(spec, context, defs, json, schema.get("items") ?? Null)?
			Ok({ shape: Many(item.shape), defs: item.defs })
		}
		Ok("object") if is_text_map(schema) => Ok({ shape: Pairs, defs })
		_ => Ok({ shape: Json, defs })
	}
}

is_text_map : JsonValue -> Bool
is_text_map = |schema|
	match schema.get("additionalProperties") {
		Ok(values) => text_at(values, "type") == Ok("string") and schema.get("properties") == Err(Missing)
		Err(_) => False
	}

## The kind of id an expandable field holds: the first resource it can
## expand to, by its `x-resourceId`.
expansion_kind : JsonValue, Str -> Str
expansion_kind = |schema, json| {
	options = items_of(schema.get("x-expansionResources") ?? Null, "oneOf")
	match options.first() {
		Ok(first) =>
			match ref_name(first) {
				Ok(name) => Names.pascal(name)
				Err(_) => Names.pascal(json)
			}
		Err(_) => Names.pascal(json)
	}
}

add_enum : List(Model.Definition), Str, List(Str), Bool -> List(Model.Definition)
add_enum = |defs, name, values, open| if (has_definition(defs, name)) defs else defs.append(Enum({ name, values, open }))

## One operation, its parameter types and the parameters it leaves out.
operation : JsonValue, Str, { name : Str, operation : Str, nested : [All, Only(List(Str))] }, JsonValue, List(Model.Definition) -> Try({ operation : Model.Operation, defs : List(Model.Definition), skipped : List(Str) }, [InvalidSpec(Str)])
operation = |spec, kind, method, stripe_op, defs| {
	path_text = text_at(stripe_op, "path") ? |_| InvalidSpec("operation ${method.operation} has no path")
	verb_text = text_at(stripe_op, "operation") ? |_| InvalidSpec("operation ${method.operation} has no verb")
	verb = match verb_text {
		"get" => Get
		"post" => Post
		"delete" => Delete
		other => return Err(InvalidSpec("operation ${method.operation} uses ${other}"))
	}
	paths = spec.get("paths") ? |_| InvalidSpec("the spec has no paths")
	path_item = paths.get(path_text) ? |_| InvalidSpec("the spec has no path ${path_text}")
	op = path_item.get(verb_text) ? |_| InvalidSpec("${path_text} has no ${verb_text}")
	path = path_parts(path_text, kind)
	is_list = text_at(stripe_op, "method_type") == Ok("list")
	style = if (verb == Post and path.len() > 2 and text_at(stripe_op, "method_type") == Ok("update")) Update else Create
	params = top_params(spec, op, verb, is_list)
	name = Names.pascal("${method.name}_params")
	built = params_definition(spec, { nested: method.nested, style, prefix: method.name }, defs, name, "", params, True)?
	result = result_of(op, kind)
	Ok({
		operation: {
			name: method.name,
			doc: text_at(op, "description") ?? (text_at(op, "summary") ?? ""),
			verb,
			path,
			params: if (verb == Delete) None else Some(name),
			result: if (is_list) Page else result,
		},
		defs: if (verb == Delete) defs else built.defs,
		skipped: if (verb == Delete) [] else built.skipped.map(|field| "${method.name}: ${field}"),
	})
}

## `/v1/customers/{customer}` as its literal parts and its id. The first
## path parameter is the resource's own id; another one is the kind of its
## name.
path_parts : Str, Str -> List([Literal(Str), Param(Str)])
path_parts = |path, kind| {
	var $parts = []
	var $first = True
	for segment in path.split_on("/") {
		if segment.starts_with("{") and segment.ends_with("}") {
			param_kind = if ($first) kind else Names.pascal(segment.drop_prefix("{").drop_suffix("}"))
			$parts = $parts.append(Param(param_kind))
			$first = False
		} else if !segment.is_empty() {
			$parts = $parts.append(Literal(segment))
		}
	}
	$parts
}

## The parameters as one object schema: the form body of a `POST`, or the
## query parameters of a `GET`. `expand` and a list's cursors are handled
## apart, so they are left out.
top_params : JsonValue, JsonValue, [Get, Post, Delete], Bool -> JsonValue
top_params = |spec, op, verb, is_list| {
	skip = if (is_list) ["expand", "starting_after", "ending_before"] else ["expand"]
	properties = match verb {
		Post => {
			form = (op.get("requestBody") ?? Null).get("content") ?? Null
			schema = (form.get("application/x-www-form-urlencoded") ?? Null).get("schema") ?? Null
			fields_of(schema.get("properties") ?? Null)
		}
		_ =>
			items_of(op, "parameters")
				.keep_if(|param| text_at(param, "in") == Ok("query"))
				.keep_oks(|param| Ok((text_at(param, "name")?, param.get("schema") ?? Null)))
	}
	required = match verb {
		Post => ((((op.get("requestBody") ?? Null).get("content") ?? Null).get("application/x-www-form-urlencoded") ?? Null).get("schema") ?? Null).get("required") ?? Array([])
		_ => Array(items_of(op, "parameters").keep_if(|param| param.get("required") == Ok(Bool(True)) and text_at(param, "in") == Ok("query")).keep_oks(|param| param.get("name")))
	}
	_ = spec
	Object([("type", String("object")), ("properties", Object(properties.keep_if(|(name, _)| !skip.contains(name)))), ("required", required)])
}

ParamContext : { nested : [All, Only(List(Str))], style : [Create, Update], prefix : Str }

## The record for an object of request parameters and every definition
## its fields need. A field whose schema cannot be typed (a choice of
## several types, or a nested object the config leaves out) is skipped and
## named in `skipped`, for the module's doc.
params_definition : JsonValue, ParamContext, List(Model.Definition), Str, Str, JsonValue, Bool -> Try({ defs : List(Model.Definition), skipped : List(Str) }, [InvalidSpec(Str)])
params_definition = |spec, context, defs, name, path, schema, top| {
	required = items_of(schema, "required").keep_oks(|value| value.as_str())
	var $defs = defs
	var $fields = []
	var $skipped = []
	for (json, property) in fields_of(schema.get("properties") ?? Null) {
		field_path = if (path.is_empty()) json else "${path}.${json}"
		built = param_shape(spec, context, $defs, field_path, property)?
		$defs = built.defs
		$skipped = $skipped.concat(built.skipped)
		match built.shape {
			Supported(shape) => {
				presence = if (required.contains(json)) Required else if (built.clearable) Clearable else Optional
				final_shape = if (top and json == "limit") Limit else shape
				$fields = $fields.append({ name: Names.field(json), json, shape: final_shape, presence })
			}
			Unsupported => {
				$skipped = $skipped.append(field_path)
			}
		}
	}
	default = Names.field("${context.prefix}_${path}_params").replace_each("__", "_")
	Ok({ defs: $defs.append(Params({ name, default: if (top) Names.field("${context.prefix}_params") else default, fields: $fields, style: context.style, top })), skipped: $skipped })
}

## The shape of a request parameter, and whether `""` erases it.
param_shape : JsonValue, ParamContext, List(Model.Definition), Str, JsonValue -> Try({ shape : [Supported(Model.Shape), Unsupported], clearable : Bool, defs : List(Model.Definition), skipped : List(Str) }, [InvalidSpec(Str)])
param_shape = |spec, context, defs, path, schema| {
	any_of = items_of(schema, "anyOf")
	if !any_of.is_empty() {
		kept = any_of.keep_if(|option| !is_empty_choice(option))
		clearable = kept.len() < any_of.len()
		return match kept {
			[only] => {
				inner = param_shape(spec, context, defs, path, only)?
				Ok({ ..inner, clearable: inner.clearable or clearable })
			}
			_ => Ok({ shape: Unsupported, clearable, defs, skipped: [] })
		}
	}
	name = Names.pascal("${context.prefix}_${path}")
	match text_at(schema, "type") {
		Ok("string") => {
			all_values = items_of(schema, "enum").keep_oks(|value| value.as_str())
			values = all_values.keep_if(|value| !value.is_empty())
			clearable = values.len() < all_values.len()
			if values.is_empty() {
				Ok({ shape: Supported(if (path == "currency") Currency else Text), clearable, defs, skipped: [] })
			} else {
				Ok({ shape: Supported(Choice(name)), clearable, defs: add_enum(defs, name, values, False), skipped: [] })
			}
		}
		Ok("integer") => Ok({ shape: Supported(Int), clearable: False, defs, skipped: [] })
		Ok("number") => Ok({ shape: Supported(Float), clearable: False, defs, skipped: [] })
		Ok("boolean") => Ok({ shape: Supported(Flag), clearable: False, defs, skipped: [] })
		Ok("array") => {
			item = param_shape(spec, context, defs, path, schema.get("items") ?? Null)?
			match item.shape {
				Supported(shape) => Ok({ ..item, shape: Supported(Many(shape)), clearable: False })
				Unsupported => Ok({ ..item, shape: Unsupported, clearable: False })
			}
		}
		Ok("object") if is_text_map(schema) => Ok({ shape: Supported(Pairs), clearable: False, defs, skipped: [] })
		Ok("object") if schema.get("properties") != Err(Missing) and nesting_allowed(context.nested, path) => {
			built = params_definition(spec, context, defs, name, path, schema, False)?
			Ok({ shape: Supported(Record(name)), clearable: False, defs: built.defs, skipped: built.skipped })
		}
		_ => Ok({ shape: Unsupported, clearable: False, defs, skipped: [] })
	}
}

is_empty_choice : JsonValue -> Bool
is_empty_choice = |schema| items_of(schema, "enum") == [String("")]

nesting_allowed : [All, Only(List(Str))], Str -> Bool
nesting_allowed = |nested, path|
	match nested {
		All => True
		Only(paths) => paths.contains(path)
	}

## What a `200` answer holds.
result_of : JsonValue, Str -> Model.Result
result_of = |op, kind| {
	content = (((op.get("responses") ?? Null).get("200") ?? Null).get("content") ?? Null).get("application/json") ?? Null
	schema = content.get("schema") ?? Null
	options = if (schema.get("anyOf") == Err(Missing)) [schema] else items_of(schema, "anyOf")
	names = options.keep_oks(ref_name)
	is_resource = names.any(|name| Names.pascal(name) == kind)
	is_deleted = names.any(|name| name.starts_with("deleted_"))
	if names.len() == options.len() and is_resource and is_deleted and names.len() == 2 {
		ResourceOrDeleted
	} else if names.len() == 1 and is_resource {
		Resource
	} else if names.len() == 1 and is_deleted {
		Deleted
	} else {
		Json
	}
}
