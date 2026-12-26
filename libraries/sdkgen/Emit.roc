import Model
import Names

## Writes a resource module as Roc source, already in `roc fmt`'s layout.
## The module it writes calls the runtime modules of the package it goes
## into (`Stripe`, `Read` and `Form`). The package does not expose this
## module.
Emit :: [].{

	## The source of one module. `header` is the comment it starts with.
	source : Model.Module, List(Str) -> Try(Str, [InvalidConfig(Str)])
	source = |model, header| {
		check_operations(model)?
		check_tags(model)?
		lines = header
			.concat(import_lines(model))
			.append("")
			.concat(module_doc(model))
			.append("${model.name} :: [].{")
			.concat(block(model))
			.append("}")
			.concat(helpers(model))
		Ok(Str.join_with(lines, "\n").concat("\n"))
	}
}

## A definition and the lines it takes, with one blank line before each.
spaced : List(List(Str)) -> List(Str)
spaced = |groups| groups.fold([], |lines, group| lines.append("").concat(group))

import_lines : Model.Module -> List(Str)
import_lines = |model| {
	shapes = all_shapes(model)
	uses_time = shapes.any(is_time)
	has_calls = !model.operations.is_empty()
	has_params = model.definitions.any(is_params)
	[
		if (has_calls) ["import http.Request", "import http.Response"] else [],
		if (uses_time) ["import rook.Instant"] else [],
		["import rook.JsonValue"],
		if (has_params) ["import Form"] else [],
		["import Read", "import Stripe"],
	]
		.join()
}

all_shapes : Model.Module -> List(Model.Shape)
all_shapes = |model|
	model.definitions
		.map(
			|def|
				match def {
					Object({ fields, name: _, doc: _, raw: _ }) => fields.map(|field| field.shape)
					Params({ fields, name: _, default: _, style: _, top: _ }) => fields.map(|field| field.shape)
					Enum(_) => []
				},
		)
		.join()
		.map(innermost)

is_time : Model.Shape -> Bool
is_time = |shape|
	match shape {
		Time => True
		_ => False
	}

innermost : Model.Shape -> Model.Shape
innermost = |shape|
	match shape {
		Many(item) => innermost(item)
		_ => shape
	}

is_params : Model.Definition -> Bool
is_params = |def|
	match def {
		Params(_) => True
		_ => False
	}

## `["create: a", "create: b", "list: c"]` as `create: a, b. list: c.`
skipped_by_method : List(Str) -> Str
skipped_by_method = |entries| {
	groups = entries.fold(
		[],
		|acc, entry|
			match entry.split_first(": ") {
				Ok({ before, after }) =>
					match acc.last() {
						Ok((method, fields)) if method == before => acc.drop_last(1).append((method, fields.append(after)))
						_ => acc.append((before, [after]))
					}
				Err(_) => acc
			},
	)
	Str.join_with(groups.map(|(method, fields)| "${method}: ${Str.join_with(fields, ", ")}."), " ")
}

module_doc : Model.Module -> List(Str)
module_doc = |model| {
	skipped = if model.skipped.is_empty() {
		[]
	} else {
		note = "Request fields this module does not type yet, by method. Send them in `extra` as form pairs with Stripe's bracket keys, such as `(\"payment_method_options[card][request_three_d_secure]\", \"any\")`. ${skipped_by_method(model.skipped)}"
		["##"].concat(Names.doc(note, 0, 76))
	}
	Names.doc(model.doc, 0, 76).concat(skipped)
}

block : Model.Module -> List(Str)
block = |model| {
	definitions = model.definitions.map(|def| definition(model, def))
	expand = if model.expandable.is_empty() {
		[]
	} else {
		[["\t## A field that `expand` names: Stripe returns it, or the object it points to, in full."].concat(tag_union("Expand", model.expandable.map(Names.pascal)))]
	}
	operations = model.operations.map(|op| operation(model, op))
	read = [
		[
			"\t## Reads a ${model.resource} from JSON, such as an event's `object` or an expanded field.",
			"\tread : JsonValue -> Try(${model.name}.${model.resource}, [InvalidResponse(Str)])",
			"\tread = |doc| ${reader_name(model.resource)}(doc).map_err(|problem| InvalidResponse(problem))",
		],
	]
	spaced(definitions.concat(expand).concat(operations).concat(read))
}

## A tag union type, on one line when it is short.
tag_union : Str, List(Str) -> List(Str)
tag_union = |name, tags| {
	one_line = "\t${name} : [${Str.join_with(tags, ", ")}]"
	if one_line.count_utf8_bytes() <= 100 {
		[one_line]
	} else {
		["\t${name} : ["].concat(tags.map(|tag| "\t\t${tag},")).append("\t]")
	}
}

definition : Model.Module, Model.Definition -> List(Str)
definition = |model, def|
	match def {
		Object({ name, doc, fields, raw }) => {
			type_doc = if (raw) "A ${model.resource} as Stripe returns it. `raw` holds every field, including any this type does not read." else doc
			field_lines = fields.map(|field| "\t\t${field.name} : ${response_type(model, field)},")
			raw_line = if (raw) ["\t\traw : JsonValue,"] else []
			Names.doc(type_doc, 1, 76).append("\t${name} : {").concat(field_lines).concat(raw_line).append("\t}")
		}
		Enum({ name, values, open }) => {
			tags = values.map(Names.pascal)
			tag_union(name, if (open) tags.append("Other(Str)") else tags)
		}
		Params({ name, default, fields, style, top }) => {
			extras = if (top) params_extras(model) else []
			field_lines = fields.map(|field| "\t\t${field.name} : ${param_type(model, style, field)},").concat(extras.map(|(field, type, _)| "\t\t${field} : ${type},"))
			required = fields.keep_if(|field| field.presence == Required)
			default_values = fields.map(|field| "\t\t\t${field.name}: ${default_value(style, field)},").concat(extras.map(|(field, _, value)| "\t\t\t${field}: ${value},"))
			default_lines = if required.is_empty() {
				["\t${default} : ${model.name}.${name}", "\t${default} = {"].concat(default_values.map(|line| line.drop_prefix("\t"))).append("\t}")
			} else {
				arguments = Str.join_with(required.map(|field| field.name), ", ")
				types = Str.join_with(required.map(|field| type_of(model, field.shape)), ", ")
				["\t${default} : ${types} -> ${model.name}.${name}", "\t${default} = |${arguments}| {"].concat(default_values.map(|line| line.drop_prefix("\t"))).append("\t}")
			}
			params_doc = if (top) ["\t## The fields of a request. Start from `${default}` and change the ones you need."] else []
			params_doc.append("\t${name} : {").concat(field_lines).append("\t}").append("").concat(default_lines)
		}
	}

## `expand` and `extra`, which every top-level params record has, with
## their types and defaults.
params_extras : Model.Module -> List((Str, Str, Str))
params_extras = |model| {
	expand = if (model.expandable.is_empty()) [] else [("expand", "List(${model.name}.Expand)", "[]")]
	expand.append(("extra", "List((Str, Str))", "[]"))
}

type_of : Model.Module, Model.Shape -> Str
type_of = |model, shape|
	match shape {
		Text => "Str"
		Int => "I64"
		Float => "F64"
		Flag => "Bool"
		Time => "Instant"
		Currency => "Stripe.Currency"
		Limit => "Stripe.Limit"
		Ident(kind) => "Stripe.Id([${kind}])"
		Expandable(kind) => "Stripe.Expandable([${kind}])"
		Choice(name) => "${model.name}.${name}"
		Many(item) => "List(${type_of(model, item)})"
		Pairs => "List((Str, Str))"
		Json => "JsonValue"
		Record(name) => "${model.name}.${name}"
	}

response_type : Model.Module, Model.Field -> Str
response_type = |model, field|
	match field.presence {
		Required => type_of(model, field.shape)
		_ => "[None, Some(${type_of(model, field.shape)})]"
	}

param_type : Model.Module, [Create, Update], Model.Field -> Str
param_type = |model, style, field| {
	inner = type_of(model, field.shape)
	match (style, field.presence) {
		(_, Required) => inner
		(Create, _) => "[None, Some(${inner})]"
		(Update, Optional) => "[Keep, Set(${inner})]"
		(Update, Clearable) => "[Keep, Set(${inner}), Clear]"
	}
}

default_value : [Create, Update], Model.Field -> Str
default_value = |style, field|
	match (style, field.presence) {
		(_, Required) => field.name
		(Create, _) => "None"
		(Update, _) => "Keep"
	}

## The lowercase name of a type, for the functions that read or encode it.
snake : Str -> Str
snake = |name| {
	var $out = []
	for byte in name.to_utf8() {
		if byte >= 'A' and byte <= 'Z' {
			$out = (if ($out.is_empty()) $out else $out.append('_')).append(byte + 32)
		} else {
			$out = $out.append(byte)
		}
	}
	Str.from_utf8_lossy($out)
}

reader_name : Str -> Str
reader_name = |name| "read_${snake(name)}"

form_name : Str -> Str
form_name = |name| "form_${snake(name)}"

operation : Model.Module, Model.Operation -> List(Str)
operation = |model, op| {
	resource = "${model.name}.${model.resource}"
	id_kind = op.path.keep_oks(
		|part|
			match part {
				Param(kind) => Ok(kind)
				Literal(_) => Err(NotParam)
			},
	)
	path = Str.join_with(
		op.path.map(
			|part|
				match part {
					Literal(text) => text
					Param(_) => "\${id.to_str()}"
				},
		),
		"/",
	)
	id_argument = match id_kind.first() {
		Ok(kind) => [("id", "Stripe.Id([${kind}])")]
		Err(_) => []
	}
	params_argument = match op.params {
		Some(name) => [("params", "${model.name}.${name}")]
		None => []
	}
	start_argument = if (op.result == Page) [("start", "Stripe.Start([${model.kind}])")] else []
	key_argument = if (op.verb == Post) [("key", "Stripe.IdempotencyKey")] else []
	pairs = [("client", "Stripe")]
		.concat(id_argument)
		.concat(params_argument)
		.concat(start_argument)
		.concat(key_argument)
		.append(("send!", "(Request => Try(Response, e))"))
	arguments = pairs.map(|(name, _)| name)
	types = pairs.map(|(_, type)| type)
	returns = match op.result {
		Resource => resource
		ResourceOrDeleted => "[Found(${resource}), Deleted(Stripe.Id([${model.kind}]))]"
		Page => "Stripe.Page(${resource}, [${model.kind}])"
		Deleted => "{}"
		Json => "JsonValue"
	}
	method = match op.verb {
		Get => "Get"
		Post => "Post(key)"
		Delete => "Delete"
	}
	form = match op.params {
		Some(name) => {
			params = "${form_name(name)}(\"\", params)"
			if (op.result == Page) "${params}.concat(Form.start(start))" else params
		}
		None => "[]"
	}
	call = "Stripe.call!(client, { method: ${method}, path: \"/${path}\", form: ${form} }, send!)"
	body = match op.result {
		Resource => ["\t\tdoc = ${call}?", "\t\tmatch ${reader_name(model.resource)}(doc) {", "\t\t\tOk(value) => Ok(value)", "\t\t\tErr(problem) => Err(InvalidResponse(problem))", "\t\t}"]
		ResourceOrDeleted => [
			"\t\tdoc = ${call}?",
			"\t\tif doc.get(\"deleted\") == Ok(Bool(True)) {",
			"\t\t\tmatch Read.required(doc, \"id\", Read.id) {",
			"\t\t\t\tOk(gone) => Ok(Deleted(gone))",
			"\t\t\t\tErr(problem) => Err(InvalidResponse(problem))",
			"\t\t\t}",
			"\t\t} else {",
			"\t\t\tmatch ${reader_name(model.resource)}(doc) {",
			"\t\t\t\tOk(value) => Ok(Found(value))",
			"\t\t\t\tErr(problem) => Err(InvalidResponse(problem))",
			"\t\t\t}",
			"\t\t}",
		]
		Page => ["\t\tdoc = ${call}?", "\t\tmatch Read.page(doc, ${reader_name(model.resource)}, |item| item.id) {", "\t\t\tOk(page) => Ok(page)", "\t\t\tErr(problem) => Err(InvalidResponse(problem))", "\t\t}"]
		Deleted => ["\t\t_ = ${call}?", "\t\tOk({})"]
		Json => ["\t\t${call}"]
	}
	Names.doc(op.doc, 1, 76)
		.concat([
			"\t${op.name}! : ${Str.join_with(types, ", ")} => Try(${returns}, Stripe.Error(e))",
			"\t${op.name}! = |${Str.join_with(arguments, ", ")}| {",
		])
		.concat(body)
		.append("\t}")
}

helpers : Model.Module -> List(Str)
helpers = |model| {
	expand = if model.expandable.is_empty() {
		[]
	} else {
		[
			["${form_name("Expand")} : Str, ${model.name}.Expand -> List((Str, Str))", "${form_name("Expand")} = |key, field|", "\tmatch field {"]
				.concat(model.expandable.map(|json| "\t\t${Names.pascal(json)} => [(key, ${Names.quote(json)})]"))
				.append("\t}"),
			["${form_name("ExpandItems")} : Str, ${model.name}.Expand -> List((Str, Str))", "${form_name("ExpandItems")} = |key, field|", "\tmatch field {"]
				.concat(model.expandable.map(|json| "\t\t${Names.pascal(json)} => [(key, ${Names.quote("data.${json}")})]"))
				.append("\t}"),
		]
	}
	page_params = model.operations.keep_if(|op| op.result == Page).keep_oks(|op| op.params |> optional_result)
	spaced(model.definitions.map(|def| helper(model, def, page_params)).concat(expand))
}

optional_result : [None, Some(a)] -> Try(a, [Absent])
optional_result = |value|
	match value {
		Some(inner) => Ok(inner)
		None => Err(Absent)
	}

helper : Model.Module, Model.Definition, List(Str) -> List(Str)
helper = |model, def, page_params|
	match def {
		Object({ name, fields, raw, doc: _ }) => {
			values = fields.map(|field| "\t\t${field.name}: ${field_reader(field)}?,")
			raw_value = if (raw) ["\t\traw: doc,"] else []
			[
				"${reader_name(name)} : JsonValue -> Try(${model.name}.${name}, Str)",
				"${reader_name(name)} = |doc|",
				"\tOk({",
			]
				.concat(values)
				.concat(raw_value)
				.append("\t})")
		}
		Enum({ name, values, open }) =>
			if open {
				["${reader_name(name)} : JsonValue -> Try(${model.name}.${name}, Str)", "${reader_name(name)} = |value|", "\tmatch value {"]
					.concat(values.map(|value| "\t\tString(${Names.quote(value)}) => Ok(${Names.pascal(value)})"))
					.concat(["\t\tString(other) => Ok(Other(other))", "\t\t_ => Err(\"not a string\")", "\t}"])
			} else {
				["${form_name(name)} : Str, ${model.name}.${name} -> List((Str, Str))", "${form_name(name)} = |key, value|", "\tmatch value {"]
					.concat(values.map(|value| "\t\t${Names.pascal(value)} => [(key, ${Names.quote(value)})]"))
					.append("\t}")
			}
		Params({ name, fields, style, top, default: _ }) => {
			entries = fields.map(|field| "\t\t${field_encoder(style, field)},")
			expand = if top and !model.expandable.is_empty() {
				expander = if (page_params.contains(name)) form_name("ExpandItems") else form_name("Expand")
				["\t\tForm.list(${expander})(Form.field(key, \"expand\"), params.expand),"]
			} else {
				[]
			}
			extra = if (top) ["\t\tparams.extra,"] else []
			[
				"${form_name(name)} : Str, ${model.name}.${name} -> List((Str, Str))",
				"${form_name(name)} = |key, params|",
				"\t[",
			]
				.concat(entries)
				.concat(expand)
				.concat(extra)
				.concat(["\t]", "\t\t.join()"])
		}
	}

field_reader : Model.Field -> Str
field_reader = |field| {
	how = if (field.presence == Required) "required" else "optional"
	"Read.${how}(doc, ${Names.quote(field.json)}, ${shape_reader(field.shape)})"
}

shape_reader : Model.Shape -> Str
shape_reader = |shape|
	match shape {
		Text => "Read.str"
		Int => "Read.i64"
		Float => "Read.f64"
		Flag => "Read.bool"
		Time => "Read.instant"
		Currency => "Read.currency"
		Limit => "Read.i64"
		Ident(_) => "Read.id"
		Expandable(_) => "Read.expandable"
		Choice(name) => reader_name(name)
		Many(item) => "Read.list(${shape_reader(item)})"
		Pairs => "Read.pairs"
		Json => "Read.json"
		Record(name) => reader_name(name)
	}

field_encoder : [Create, Update], Model.Field -> Str
field_encoder = |style, field| {
	key = "Form.field(key, ${Names.quote(field.json)})"
	encoder = shape_encoder(field.shape)
	value = "params.${field.name}"
	match (style, field.presence) {
		(_, Required) => "${encoder}(${key}, ${value})"
		(Create, _) => "Form.optional(${key}, ${value}, ${encoder})"
		(Update, Optional) => "Form.set(${key}, ${value}, ${encoder})"
		(Update, Clearable) => "Form.change(${key}, ${value}, ${encoder})"
	}
}

shape_encoder : Model.Shape -> Str
shape_encoder = |shape|
	match shape {
		Text => "Form.text"
		Int => "Form.i64"
		Float => "Form.f64"
		Flag => "Form.bool"
		Time => "Form.instant"
		Currency => "Form.currency"
		Limit => "Form.limit"
		Ident(_) => "Form.id"
		Expandable(_) => "Form.id"
		Choice(name) => form_name(name)
		Many(item) => "Form.list(${shape_encoder(item)})"
		Pairs => "Form.pairs"
		Json => "Form.text"
		Record(name) => form_name(name)
	}

## Only one id in a path is supported.
check_operations : Model.Module -> Try({}, [InvalidConfig(Str)])
check_operations = |model| {
	for op in model.operations {
		ids = op.path.keep_if(
			|part|
				match part {
					Param(_) => True
					Literal(_) => False
				},
		)
		if ids.len() > 1 {
			return Err(InvalidConfig("${model.name}.${op.name} has more than one id in its path"))
		}
	}
	Ok({})
}

## Two values of one enum must not become the same tag.
check_tags : Model.Module -> Try({}, [InvalidConfig(Str)])
check_tags = |model| {
	for def in model.definitions {
		match def {
			Enum({ name, values, open: _ }) => {
				tags = values.map(Names.pascal)
				for tag in tags {
					if tags.keep_if(|other| other == tag).len() > 1 or tag == "Other" {
						return Err(InvalidConfig("${model.name}.${name} has two values that become the tag ${tag}"))
					}
				}
			}
			_ => {}
		}
	}
	Ok({})
}
