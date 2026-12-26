import Function
import Parse
import Relation
import Row
import Syntax

## Checks a query against the tables of a schema: that its names exist, that the types
## fit, and that the values that can be NULL are read and written as such.
Check :: [].{

	## Why the query cannot run with these parameters and rows, if it cannot.
	query : List(Relation.Table), Str, Row.Shape, Row.Shape -> Try({}, Str)
	query = |tables, sql, params, row| {
		fields = match params {
			Record(found) => found
			Scalar(_) => return Err("pass the parameters as a record, such as { id: id }")
		}
		parsed = Parse.of(sql)?
		statement = parsed.statement()?
		env = { ..empty, tables, params: fields }
		outputs = run(env, statement)?
		used = parsed.params()
		for field in fields {
			if !used.contains(":${field.name}") {
				return Err("the parameter record has a field `${field.name}`, but the query has no `:${field.name}`")
			}
		}
		fits(outputs, row)
	}

	## The columns that a view's SELECT gives.
	view : List(Relation.Table), Syntax.Select -> Try(List(Relation.Column), Str)
	view = |tables, select| select_(({ ..empty, tables }), select).map_ok(|found| found.columns.map(|c| Relation.column(c.name, c.value)))
}

## A table in FROM. `merged` names the columns that USING and NATURAL took from an earlier
## table, which only a qualified name reaches.
Source : { name : Str, columns : List(Relation.Column), merged : List(Str), qualified : Bool, rowid : [NoRowid, Rowid(Output)] }

Scope : { sources : List(Source), aliases : List(Output) }

Output : { name : Str, value : Relation.Value }

Rows : { columns : List(Output), one_row : Bool }

## What an expression can see. `scopes` starts with the innermost query's.
Env : {
	tables : List(Relation.Table),
	params : List(Row.Field),
	scopes : List(Scope),
	windows : List((Str, Syntax.Window)),
	aggregates : Bool,
	rankings : Bool,
	grouped : Bool,
}

empty : Env
empty = { tables: [], params: [], scopes: [], windows: [], aggregates: False, rankings: False, grouped: False }

integer : Relation.Value
integer = { type: Integer, nullable: False }

## The result columns, or that there are none.
run : Env, Syntax.Statement -> Try([Nothing, Rows(List(Output))], Str)
run = |env, statement| match statement {
	Read(select) => {
		found = select_(env, select)?
		Ok(Rows(found.columns))
	}
	Insert(insert) => {
		inner = with_commons(env, insert.with_)?
		table = writable(env, insert.table)?
		insert_values(inner, table, insert.columns, insert.values)?
		target = source_of(table, if (insert.alias.is_empty()) table.name else insert.alias)
		for upsert in insert.upserts {
			check_upsert(inner, table, target, upsert)?
		}
		returned(inner, target, insert.returning)
	}
	Update(update) => {
		inner = with_commons(env, update.with_)?
		table = writable(env, update.table)?
		target = source_of(table, if (update.alias.is_empty()) table.name else update.alias)
		joined = join_sources(inner, [target], update.from.map(|s| if (s.join == First) Syntax.Source.{ from: s.from, alias: s.alias, join: Inner, on: s.on } else s))?
		within = inside(inner, joined)
		narrowed = check_where(within, update.where_)?
		assign_all(narrowed, table, update.sets)?
		returned(inner, target, update.returning)
	}
	Delete(delete) => {
		inner = with_commons(env, delete.with_)?
		table = writable(env, delete.table)?
		target = source_of(table, if (delete.alias.is_empty()) table.name else delete.alias)
		narrowed = check_where(inside(inner, [target]), delete.where_)?
		kept = narrowed.scopes.first().map_ok(|s| s.sources) ?? []
		returned(inner, kept.first() ?? target, delete.returning)
	}
}

returned : Env, Source, List(Syntax.Output) -> Try([Nothing, Rows(List(Output))], Str)
returned = |env, target, outputs| {
	if outputs.is_empty() {
		return Ok(Nothing)
	}
	columns = outputs_of(inside(env, [target]), outputs)?
	Ok(Rows(columns))
}

## Whether the row type can take the result.
fits : [Nothing, Rows(List(Output))], Row.Shape -> Try({}, Str)
fits = |result, row| match (result, row) {
	(Nothing, Scalar({ kind: NoRows, .. })) => Ok({})
	(Nothing, _) => Err("this statement returns no rows; run it with execute!, or add RETURNING")
	(Rows(_), Scalar({ kind: NoRows, .. })) => Err("this statement returns rows; read them with all!, one!, optional! or first!")
	(Rows(columns), _) => {
		for { item, i } in columns.map_with_index(|item, i| { item, i }) {
			if columns.take_first(i).any(|c| c.name == item.name) {
				return Err("two result columns are named `${item.name}`; name one of them with AS")
			}
		}
		match row {
			Scalar(field) => match columns {
				[one] => fits_field(one, field, "the row")
				_ => Err("the row is a single value, but the query returns ${columns.len().to_str()} columns (${listed(columns.map(|c| c.name))})")
			}
			Record(fields) => {
				names = columns.map(|c| c.name)
				for field in fields {
					column = columns.find_first(|c| c.name == field.name)
						? |_| "the row has a field `${field.name}`, but the query returns no column by that name${Relation.hint(field.name, names)}; it returns ${listed(names)}"
					fits_field(column, field, "its field")?
				}
				Ok({})
			}
		}
	}
}

listed : List(Str) -> Str
listed = |names| Str.join_with(names.map(|n| "`${n}`"), ", ")

fits_field : Output, Row.Field, Str -> Try({}, Str)
fits_field = |column, field, what| {
	wanted = roc_type(field)
	matches = match (column.value.type, field.kind) {
		(Any, _) | (Integer, Integer) | (Real, Real) | (Text, Text) | (Blob, Blob) => True
		(Null, _) => True
		_ => False
	}
	if !matches {
		cast = if (column.value.type == Number) "; use CAST to settle it" else ""
		Err("column `${column.name}` is ${Relation.type_name(column.value.type)}, but ${what} is ${wanted}${cast}")
	} else if column.value.nullable and !field.nullable {
		Err("column `${column.name}` can be NULL, so ${what} must be Try(${wanted}, [Null])")
	} else {
		Ok({})
	}
}

roc_type : Row.Field -> Str
roc_type = |field| match field.kind {
	Integer => "I64"
	Real => "F64"
	Text => "Str"
	Blob => "Blob"
	NoRows => "NoRows"
	Unread => "of an unsupported type"
}

param_type : Row.Kind -> Relation.Type
param_type = |kind| match kind {
	Integer => Integer
	Real => Real
	Text => Text
	Blob => Blob
	NoRows | Unread => Any
}

table_named : Env, Str -> Try(Relation.Table, Str)
table_named = |env, name| Relation.named(env.tables, name)
	.map_err(|_| "table `${name}` does not exist in the migrations${Relation.hint(name, env.tables.map(|t| t.name))}")

writable : Env, Str -> Try(Relation.Table, Str)
writable = |env, name| {
	table = table_named(env, name)?
	if (table.view) Err("`${table.name}` is a view, which cannot be written to") else Ok(table)
}

source_of : Relation.Table, Str -> Source
source_of = |table, name| {
	name,
	columns: table.columns,
	merged: [],
	qualified: False,
	rowid: match table.rowid {
		Rowid(column) => Rowid({ name: column, value: integer })
		NoRowid => NoRowid
	},
}

inside : Env, List(Source) -> Env
inside = |env, sources| { ..env, scopes: env.scopes.prepend({ sources, aliases: [] }), windows: [], aggregates: False, rankings: False, grouped: False }

change_scope : Env, (Scope -> Scope) -> Env
change_scope = |env, change| { ..env, scopes: env.scopes.update(0, change) ?? env.scopes }

plain : Env -> Env
plain = |env| { ..env, aggregates: False, rankings: False }

## Common table expressions, which hide the tables of the same name.
with_commons : Env, List(Syntax.Common) -> Try(Env, Str)
with_commons = |env, commons| commons.fold_try(env, with_common)

with_common : Env, Syntax.Common -> Try(Env, Str)
with_common = |env, common| {
	define = |columns| {
		named = common_columns(common, columns)?
		Ok({ ..env, tables: env.tables.prepend({ name: common.name, columns: named, rowid: NoRowid, view: True, uniques: [] }) })
	}
	if common.select.cores.len() < 2 {
		found = select_(env, common.select)?
		return define(found.columns)
	}
	# A recursive query reads its own rows, whose types its first part gives and the
	# other parts can widen.
	start = select_(env, Syntax.Select.{ with_: common.select.with_, cores: common.select.cores.take_first(1), order: [], limit: [] })?
	var $columns = start.columns
	var $rounds = 0.U64
	while $rounds < 4 {
		round = define($columns)?
		found = select_(round, common.select)?
		if found.columns.map(|c| c.value) == $columns.map(|c| c.value) {
			return Ok(round)
		}
		$columns = found.columns
		$rounds = $rounds + 1
	}
	define($columns.map(|c| { ..c, value: { type: Any, nullable: True } }))
}

common_columns : Syntax.Common, List(Output) -> Try(List(Relation.Column), Str)
common_columns = |common, outputs| {
	if common.columns.is_empty() {
		return Ok(outputs.map(|o| Relation.column(o.name, o.value)))
	}
	if common.columns.len() != outputs.len() {
		return Err("`${common.name}` names ${common.columns.len().to_str()} columns, but its query returns ${outputs.len().to_str()}")
	}
	Ok(common.columns.map2(outputs, |name, o| Relation.column(name, o.value)))
}

select_ : Env, Syntax.Select -> Try(Rows, Str)
select_ = |outer, select| {
	env = plain(with_commons(outer, select.with_)?)
	alone = select.cores.len() == 1
	var $columns = []
	var $one_row = alone and select.limit.is_empty()
	for { core, i } in select.cores.map_with_index(|core, i| { core, i }) {
		found = core_(env, core, if (alone) select.order else [])?
		if i == 0 {
			$columns = found.columns
		} else if found.columns.len() != $columns.len() {
			return Err("the SELECTs around UNION, INTERSECT or EXCEPT return different numbers of columns")
		} else {
			$columns = $columns.map2(found.columns, |a, b| { name: a.name, value: either(a.value, b.value) })
		}
		$one_row = $one_row and found.one_row
	}
	if !alone {
		names = $columns.map(|c| c.name)
		for term in select.order {
			match term {
				Column({ table: "", name, .. }) if names.any(|n| Relation.same(n, name)) => {}
				Integer(_) => check_position(term, names.len())?
				_ => return Err("ORDER BY after UNION, INTERSECT or EXCEPT takes result columns: ${listed(names)}")
			}
		}
	}
	for limit in select.limit {
		value = infer({ ..env, scopes: [] }, limit)?
		if value.type != Integer and value.type != Any {
			return Err("LIMIT and OFFSET take an INTEGER, but ${described(limit)} is ${Relation.type_name(value.type)}")
		}
	}
	Ok({ columns: $columns, one_row: $one_row })
}

either : Relation.Value, Relation.Value -> Relation.Value
either = |a, b| { type: Relation.both(a.type, b.type), nullable: a.nullable or b.nullable }

check_position : Syntax.Expr, U64 -> Try({}, Str)
check_position = |term, count| match term {
	Integer(text) => {
		position = U64.from_str(text) ?? 0
		if position >= 1 and position <= count {
			Ok({})
		} else {
			Err("ORDER BY and GROUP BY have a term ${text}, but there are ${count.to_str()} result columns")
		}
	}
	_ => Ok({})
}

core_ : Env, Syntax.Core, List(Syntax.Expr) -> Try(Rows, Str)
core_ = |env, core, order| match core {
	Values(rows) => {
		var $columns = []
		for { row, i } in rows.map_with_index(|row, i| { row, i }) {
			values = infer_all(env, row)?
			if i == 0 {
				$columns = values.map_with_index(|value, n| { name: "column${(n + 1).to_str()}", value })
			} else if values.len() != $columns.len() {
				return Err("all VALUES must have the same number of terms")
			} else {
				$columns = $columns.map2(values, |a, b| { name: a.name, value: either(a.value, b) })
			}
		}
		Ok({ columns: $columns, one_row: rows.len() == 1 })
	}
	Pick(pick) => {
		sources = join_sources(env, [], pick.from)?
		filtered = check_where(inside(env, sources), pick.where_)?
		found_aggregate = pick.outputs.any(output_aggregates) or pick.having.any(aggregates_in) or order.any(aggregates_in)
		grouped = !pick.group.is_empty()
		single = found_aggregate and !grouped
		if !pick.having.is_empty() and !grouped and !found_aggregate {
			return Err("HAVING needs GROUP BY or an aggregate")
		}
		# An aggregate without GROUP BY gives a row even when no row matched, and its
		# other columns are then NULL.
		seen = if (single) change_scope(filtered, |s| { ..s, sources: s.sources.map(optional) }) else filtered
		for (_, window) in pick.windows {
			_ = infer_all({ ..seen, aggregates: True, grouped }, window.exprs)?
		}
		output_env = { ..seen, windows: pick.windows, aggregates: True, rankings: True, grouped }
		columns = outputs_of(output_env, pick.outputs)?
		with_aliases = |e| change_scope(e, |s| { ..s, aliases: columns })
		for term in pick.group {
			check_position(term, columns.len())?
			_ = infer(with_aliases(filtered), term)?
		}
		_ = infer_all(with_aliases({ ..output_env, rankings: False }), pick.having)?
		for term in order {
			check_position(term, columns.len())?
			_ = infer(with_aliases(output_env), term)?
		}
		one_row = (single and pick.having.is_empty()) or (pick.from.is_empty() and pick.where_.is_empty() and !grouped)
		Ok({ columns, one_row })
	}
}

optional : Source -> Source
optional = |source| {
	..source,
	columns: source.columns.map(|c| { ..c, value: { ..c.value, nullable: True } }),
	rowid: match source.rowid {
		Rowid(found) => Rowid({ ..found, value: { ..found.value, nullable: True } })
		NoRowid => NoRowid
	},
}

outputs_of : Env, List(Syntax.Output) -> Try(List(Output), Str)
outputs_of = |env, outputs| {
	sources = env.scopes.first().map_ok(|s| s.sources) ?? []
	var $columns = []
	for output in outputs {
		match output {
			Star => {
				if sources.is_empty() {
					return Err("SELECT * needs a FROM")
				}
				$columns = $columns.concat(sources.join_map(|s| shown(s, s.merged)))
			}
			TableStar(name) => {
				source = sources.find_first(|s| Relation.same(s.name, name)) ? |_| no_source(env, name)
				$columns = $columns.concat(shown(source, []))
			}
			Value({ expr, alias, text }) => {
				value = infer(env, expr)?
				name = if (!alias.is_empty()) alias else match expr {
					Column(column) => match find_column(env, column) {
						Ok(found) => found.name
						Err(_) => column.name
					}
					_ => text
				}
				$columns = $columns.append({ name, value })
			}
		}
	}
	Ok($columns)
}

shown : Source, List(Str) -> List(Output)
shown = |source, without| source.columns
	.drop_if(|c| c.hidden or without.any(|m| Relation.same(m, c.name)))
	.map(|c| { name: c.name, value: c.value })

## The sources of a FROM after `before`, with the columns that an outer join can leave
## NULL marked so.
join_sources : Env, List(Source), List(Syntax.Source) -> Try(List(Source), Str)
join_sources = |env, before, sources| {
	var $joined = before
	for source in sources {
		added = source_columns(inside(env, $joined), env, source)?
		common = match source.on {
			Natural => added.join_map(|s| s.columns.map(|c| c.name)).keep_if(|name| $joined.any(|s| has_column(s, name)))
			Using(names) => {
				for name in names {
					for side in [$joined, added] {
						if !side.any(|s| has_column(s, name)) {
							return Err("cannot join using column `${name}`: it is not in both tables")
						}
					}
				}
				names
			}
			_ => []
		}
		merged = added.map(|s| { ..s, merged: s.merged.concat(common.keep_if(|name| has_column(s, name))) })
		both = inside(env, $joined.concat(merged))
		after = match source.on {
			On(condition) => {
				_ = infer(both, condition)?
				if (source.join == Inner) narrow(both, proven(condition)) else both
			}
			_ => both
		}
		all = after.scopes.first().map_ok(|s| s.sources) ?? []
		left = all.take_first($joined.len())
		right = all.drop_first($joined.len())
		$joined = match source.join {
			First | Inner => all
			Left => left.concat(right.map(optional))
			Right => left.map(optional).concat(right)
			Full => left.map(optional).concat(right.map(optional))
		}
	}
	Ok($joined)
}

has_column : Source, Str -> Bool
has_column = |source, name| source.columns.any(|c| !c.hidden and Relation.same(c.name, name))

## One item of a FROM. A subquery cannot see the tables beside it, and a table-valued
## function can.
source_columns : Env, Env, Syntax.Source -> Try(List(Source), Str)
source_columns = |beside, env, source| match source.from {
	Table(name) => {
		table = table_named(env, name)?
		Ok([source_of(table, if (source.alias.is_empty()) table.name else source.alias)])
	}
	Derived(select) => {
		found = select_(env, select)?
		Ok([derived(source.alias, found.columns.map(|c| Relation.column(c.name, c.value)))])
	}
	Nested(sources) => join_sources(env, [], sources)
	Function(name, args) => {
		_ = infer_all(beside, args)?
		if name.with_ascii_lowercased() == "json_each" or name.with_ascii_lowercased() == "json_tree" {
			if args.is_empty() or args.len() > 2 {
				return Err("wrong number of arguments to function ${name}()")
			}
			Ok([derived(if (source.alias.is_empty()) name else source.alias, json_columns)])
		} else if Relation.named(env.tables, name).map_ok(|t| t.columns.any(|c| c.hidden)) ?? False {
			# `docs('words')` is another way to write `docs MATCH 'words'` in FTS5.
			source_columns(beside, env, Syntax.Source.{ from: Table(name), alias: source.alias, join: source.join, on: source.on })
		} else {
			Err("the checker doesn't know the table function `${name}`; run this query with SQLite.query if SQLite has it")
		}
	}
}

derived : Str, List(Relation.Column) -> Source
derived = |name, columns| { name, columns, merged: [], qualified: False, rowid: NoRowid }

json_columns : List(Relation.Column)
json_columns = [
	Relation.column("key", { type: Any, nullable: True }),
	Relation.column("value", { type: Any, nullable: True }),
	Relation.column("type", { type: Text, nullable: False }),
	Relation.column("atom", { type: Any, nullable: True }),
	Relation.column("id", integer),
	Relation.column("parent", { type: Integer, nullable: True }),
	Relation.column("fullkey", { type: Text, nullable: False }),
	Relation.column("path", { type: Text, nullable: False }),
]

check_where : Env, List(Syntax.Expr) -> Try(Env, Str)
check_where = |env, conditions| {
	var $env = env
	for condition in conditions {
		_ = infer($env, condition)?
		$env = narrow($env, proven(condition))
	}
	Ok($env)
}

## A column as the query writes it.
Reference : { table : Str, name : Str, quoted : Bool }

## Mark columns of the innermost query as not NULL.
narrow : Env, List(Reference) -> Env
narrow = |env, columns| columns.fold(
	env,
	|e, column| match find_column(e, column) {
		Ok({ at: Innermost(place), .. }) => change_scope(
			e,
			|s| {
				..s,
				sources: s.sources.update(
					place.source,
					|source| {
						..source,
						columns: source.columns.update(place.column, |c| { ..c, value: { ..c.value, nullable: False } }) ?? source.columns,
					},
				) ?? s.sources,
			},
		)
		_ => e
	},
)

## The columns that are not NULL when an expression is true.
proven : Syntax.Expr -> List(Reference)
proven = |expr| match expr {
	Binary("and", a, b) => proven(a).concat(proven(b))
	IsNull(inner, False) => strict(inner)
	Between({ value, low, high, negated }) => if (negated) strict(value) else strict(value).concat(strict(low)).concat(strict(high))
	InList({ value, negated: False, .. }) => strict(value)
	InSelect({ value, negated: False, .. }) => strict(value)
	Unary("not", inner) => strict(inner).concat(refuted(inner))
	_ => strict(expr)
}

## The columns that are not NULL when an expression is false or NULL.
refuted : Syntax.Expr -> List(Reference)
refuted = |expr| match expr {
	IsNull(inner, True) => strict(inner)
	Binary("or", a, b) => refuted(a).concat(refuted(b))
	_ => []
}

## The columns that are not NULL when an expression is not NULL.
strict : Syntax.Expr -> List(Reference)
strict = |expr| match expr {
	Column(column) => [column]
	Binary("and", _, _) | Binary("or", _, _) | Binary("is", _, _) => []
	Binary(_, a, b) => strict(a).concat(strict(b))
	Unary(_, inner) => strict(inner)
	Cast(inner, _) => strict(inner)
	Tuple(_) => []
	_ => []
}

Found : { name : Str, value : Relation.Value, at : [Innermost({ source : U64, column : U64 }), Elsewhere] }

rowid_names : List(Str)
rowid_names = ["rowid", "oid", "_rowid_"]

find_column : Env, Reference -> Try(Found, Str)
find_column = |env, { table, name, quoted }| {
	for { scope, depth } in env.scopes.map_with_index(|scope, depth| { scope, depth }) {
		var $found = []
		for { source, s } in scope.sources.map_with_index(|source, s| { source, s }) {
			if table.is_empty() or Relation.same(source.name, table) {
				skip = table.is_empty() and (source.qualified or source.merged.any(|m| Relation.same(m, name)))
				for { column, c } in source.columns.map_with_index(|column, c| { column, c }) {
					if !skip and Relation.same(column.name, name) {
						at = if (depth == 0) Innermost({ source: s, column: c }) else Elsewhere
						$found = $found.append({ source: source.name, name: column.name, value: column.value, at })
					}
				}
			}
		}
		match $found {
			[one] => return Ok({ name: one.name, value: one.value, at: one.at })
			[_, _, ..] => return Err("column `${name}` is ambiguous: it is in ${listed($found.map(|f| f.source))}")
			[] => {}
		}
		if rowid_names.any(|r| Relation.same(r, name)) {
			for source in scope.sources {
				match source.rowid {
					Rowid(found) if (table.is_empty() and !source.qualified) or Relation.same(source.name, table) =>
						return Ok({ name: found.name, value: found.value, at: Elsewhere })
					_ => {}
				}
			}
		}
		if table.is_empty() {
			match scope.aliases.find_first(|a| Relation.same(a.name, name)) {
				Ok(alias) => return Ok({ name: alias.name, value: alias.value, at: Elsewhere })
				Err(_) => {}
			}
		}
	}
	if table.is_empty() and !quoted and (Relation.same(name, "true") or Relation.same(name, "false")) {
		return Ok({ name, value: integer, at: Elsewhere })
	}
	sources = env.scopes.join_map(|s| s.sources)
	reachable = if (table.is_empty()) sources else sources.keep_if(|s| Relation.same(s.name, table))
	if reachable.is_empty() {
		return Err(if (table.is_empty()) "column `${name}` has no table to come from" else no_source(env, table))
	}
	hint = Relation.hint(name, reachable.join_map(|s| s.columns.map(|c| c.name)))
	Err("column `${name}` does not exist in ${listed(reachable.map(|s| s.name))}${hint}")
}

no_source : Env, Str -> Str
no_source = |env, name| {
	names = env.scopes.join_map(|s| s.sources.map(|source| source.name))
	"no table or alias in this query is named `${name}`${Relation.hint(name, names)}"
}

infer_all : Env, List(Syntax.Expr) -> Try(List(Relation.Value), Str)
infer_all = |env, exprs| {
	var $values = []
	for expr in exprs {
		value = infer(env, expr)?
		$values = $values.append(value)
	}
	Ok($values)
}

## The type of an expression, and whether it can be NULL.
infer : Env, Syntax.Expr -> Try(Relation.Value, Str)
infer = |env, expr| match expr {
	Null => Ok({ type: Null, nullable: True })
	Integer(_) => Ok(integer)
	Real(_) => Ok({ type: Real, nullable: False })
	Text(_) => Ok({ type: Text, nullable: False })
	Bytes => Ok({ type: Blob, nullable: False })
	Param(name) => param(env, name)
	Column(column) => find_column(env, column).map_ok(|found| found.value)
	Unary(operator, inner) => {
		value = infer(env, inner)?
		type = match operator {
			"not" | "~" => Integer
			"+" => value.type
			_ => arithmetic(value.type)
		}
		Ok({ ..value, type })
	}
	Binary(operator, left, right) => binary(env, operator, left, right)
	IsNull(inner, _) => {
		_ = infer(env, inner)?
		Ok(integer)
	}
	Between({ value, low, high, .. }) => {
		a = compared(env, value, low)?
		b = compared(env, value, high)?
		Ok({ type: Integer, nullable: a or b })
	}
	InList({ value, items, .. }) => {
		var $nullable = False
		if items.is_empty() {
			_ = sides(env, value)?
		}
		for item in items {
			nullable = compared(env, value, item)?
			$nullable = $nullable or nullable
		}
		Ok({ type: Integer, nullable: $nullable })
	}
	InSelect({ value, select, .. }) => {
		nullable = compared(env, value, Syntax.Expr.Subquery(select))?
		Ok({ type: Integer, nullable })
	}
	Exists(select) => {
		_ = select_(env, select)?
		Ok(integer)
	}
	Subquery(select) => {
		found = select_(env, select)?
		match found.columns {
			[one] => Ok({ ..one.value, nullable: one.value.nullable or !found.one_row })
			_ => Err("a subquery used as a value must return 1 column, but it returns ${found.columns.len().to_str()}")
		}
	}
	Case({ base, arms, otherwise }) => {
		_ = infer_all(env, base)?
		var $env = env
		var $value = { type: Null, nullable: otherwise.is_empty() }
		for (condition, result) in arms {
			for value in base {
				_ = compared($env, value, condition)?
			}
			_ = infer($env, condition)?
			searched = base.is_empty()
			found = infer(if (searched) narrow($env, proven(condition)) else $env, result)?
			$value = either($value, found)
			if searched {
				$env = narrow($env, refuted(condition))
			}
		}
		for result in otherwise {
			found = infer($env, result)?
			$value = either($value, found)
		}
		Ok($value)
	}
	Cast(inner, words) => {
		value = infer(env, inner)?
		type = match Relation.declared(words) {
			Any => if (words.is_empty()) Blob else Number
			other => other
		}
		Ok({ ..value, type })
	}
	Tuple(_) => Err("a list of values in parentheses can only be compared or assigned")
	Call(call) => infer_call(env, call)
}

param : Env, Str -> Try(Relation.Value, Str)
param = |env, written| {
	if !written.starts_with(":") {
		return Err("write a parameter as `:name`, after a field of the parameter record, not `${written}`")
	}
	name = written.drop_prefix(":")
	field = env.params.find_first(|f| f.name == name)
		? |_| "`${written}` is not a field of the parameter record${Relation.hint(name, env.params.map(|f| f.name))}"
	Ok({ type: param_type(field.kind), nullable: field.nullable })
}

arithmetic : Relation.Type -> Relation.Type
arithmetic = |t| match t {
	Integer | Real | Null => t
	_ => Number
}

binary : Env, Str, Syntax.Expr, Syntax.Expr -> Try(Relation.Value, Str)
binary = |env, operator, left, right| {
	if ["=", "==", "<>", "!=", "<", "<=", ">", ">="].contains(operator) {
		nullable = compared(env, left, right)?
		return Ok({ type: Integer, nullable })
	}
	if operator == "is" {
		_ = compared(env, left, right)?
		return Ok(integer)
	}
	a = infer(env, left)?
	# What AND proves on its left holds on its right, and so for OR and what it refutes.
	b = infer(
		match operator {
			"and" => narrow(env, proven(left))
			"or" => narrow(env, refuted(left))
			_ => env
		},
		right,
	)?
	nullable = a.nullable or b.nullable
	match operator {
		"||" => Ok({ type: Text, nullable })
		"->" => Ok({ type: Text, nullable: True })
		"->>" => Ok({ type: Any, nullable: True })
		"+" | "-" | "*" | "/" => {
			type = match (arithmetic(a.type), arithmetic(b.type)) {
				(Integer, Integer) => Integer
				(Null, _) | (_, Null) => Null
				(Real, Integer) | (Integer, Real) | (Real, Real) => Real
				_ => Number
			}
			Ok({ type, nullable: nullable or (operator == "/" and !is_nonzero(right)) })
		}
		"%" => Ok({ type: if (a.type == Integer and b.type == Integer) Integer else Number, nullable: nullable or !is_nonzero(right) })
		_ => Ok({ type: Integer, nullable })
	}
}

## Division by zero gives NULL.
is_nonzero : Syntax.Expr -> Bool
is_nonzero = |expr| match expr {
	Integer(text) => !text.starts_with("0")
	Real(text) => !text.starts_with("0") and !text.starts_with(".")
	_ => False
}

## The values an operand has: several for `(a, b)` and for a subquery.
sides : Env, Syntax.Expr -> Try(List(Relation.Value), Str)
sides = |env, expr| match expr {
	Tuple(items) => infer_all(env, items)
	Subquery(select) => {
		found = select_(env, select)?
		Ok(found.columns.map(|c| { ..c.value, nullable: c.value.nullable or !found.one_row }))
	}
	_ => {
		one = infer(env, expr)?
		Ok([one])
	}
}

## Check that two operands can be compared. Gives whether the result can be NULL.
compared : Env, Syntax.Expr, Syntax.Expr -> Try(Bool, Str)
compared = |env, left, right| {
	a = sides(env, left)?
	b = sides(env, right)?
	if a.len() != b.len() {
		return Err("cannot compare ${a.len().to_str()} values with ${b.len().to_str()}")
	}
	for (x, y) in a.map2(b, |x, y| (x, y)) {
		if !comparable(x.type, y.type) {
			return Err("cannot compare ${described(left)}, which is ${Relation.type_name(x.type)}, with ${described(right)}, which is ${Relation.type_name(y.type)}")
		}
	}
	Ok(a.concat(b).any(|v| v.nullable))
}

comparable : Relation.Type, Relation.Type -> Bool
comparable = |a, b| match (a, b) {
	(Any, _) | (_, Any) | (Null, _) | (_, Null) => True
	_ => a == b or (Relation.is_number(a) and Relation.is_number(b))
}

described : Syntax.Expr -> Str
described = |expr| match expr {
	Column({ table: "", name, .. }) => "`${name}`"
	Column({ table, name, .. }) => "`${table}.${name}`"
	Param(name) => "`${name}`"
	Integer(text) | Real(text) | Text(text) if !text.is_empty() => text
	Call({ name, .. }) => "${name}()"
	Subquery(_) => "the subquery"
	_ => "the expression"
}

output_aggregates : Syntax.Output -> Bool
output_aggregates = |output| match output {
	Value({ expr, .. }) => aggregates_in(expr)
	_ => False
}

## The expressions directly inside one, except for a subquery's.
parts : Syntax.Expr -> List(Syntax.Expr)
parts = |expr| match expr {
	Unary(_, inner) | IsNull(inner, _) | Cast(inner, _) => [inner]
	Binary(_, a, b) => [a, b]
	Between({ value, low, high, .. }) => [value, low, high]
	InList({ value, items, .. }) => items.append(value)
	InSelect({ value, .. }) => [value]
	Tuple(items) => items
	Case({ base, arms, otherwise }) => base.concat(otherwise).concat(arms.join_map(|(condition, result)| [condition, result]))
	Call({ args, over: Window(window), .. }) => args.concat(window.exprs)
	Call({ args, .. }) => args
	_ => []
}

## Whether an expression has an aggregate of the query that it is in.
aggregates_in : Syntax.Expr -> Bool
aggregates_in = |expr| match expr {
	Call({ name, args, over: NoWindow, .. }) if Function.kind(name, args.len()) == Aggregate => True
	_ => parts(expr).any(aggregates_in)
}

columns_in : Syntax.Expr -> List(Reference)
columns_in = |expr| match expr {
	Column(column) => [column]
	_ => parts(expr).join_map(columns_in)
}

## An aggregate over nothing but an outer query's columns belongs to that query, which
## the checker does not follow.
is_outer : Env, List(Syntax.Expr) -> Bool
is_outer = |env, args| {
	columns = args.join_map(columns_in)
	inner = { ..env, scopes: env.scopes.take_first(1) }
	!columns.is_empty() and columns.all(|column| find_column(inner, column).is_err())
}

infer_call : Env, { name : Str, args : List(Syntax.Expr), star : Bool, inner : List(Syntax.Expr), over : [NoWindow, Window(Syntax.Window), Named(Str)] } -> Try(Relation.Value, Str)
infer_call = |env, { name, args, star, inner, over }| {
	kind = Function.kind(name, args.len())
	if star and name != "count" {
		return Err("only count() takes *")
	}
	arguments = |e| {
		values = infer_all(e, args)?
		Ok(
			values.map2(
				args,
				|value, arg| {
					literal = match arg {
						Text(text) | Integer(text) | Real(text) => text
						_ => ""
					}
					{ value, literal }
				},
			),
		)
	}
	match over {
		NoWindow => match kind {
			Scalar => {
				if !inner.is_empty() {
					return Err("${name}() is not an aggregate, so it takes no FILTER or ORDER BY")
				}
				found = arguments(env)?
				Function.scalar(name, found)
			}
			Ranking => Err("${name}() needs an OVER clause")
			Aggregate => {
				if !env.aggregates {
					return Err("the aggregate ${name}() cannot be used here")
				}
				if is_outer(env, args.concat(inner)) {
					return Err("${name}() takes only columns of the outer query; compute it there")
				}
				within = plain(env)
				_ = infer_all(within, inner)?
				found = arguments(within)?
				Function.aggregate(name, found, { star, full: env.grouped and inner.is_empty() })
			}
		}
		_ => {
			if !env.rankings {
				return Err("the window function ${name}() cannot be used here")
			}
			window = match over {
				Window(found) => found
				Named(wanted) => env.windows.find_first(|(n, _)| Relation.same(n, wanted)).map_ok(|(_, w)| w) ? |_| "no such window: `${wanted}`"
				NoWindow => { exprs: [], framed: False }
			}
			within = { ..env, rankings: False }
			_ = infer_all(within, window.exprs)?
			_ = infer_all(within, inner)?
			found = arguments(within)?
			match kind {
				Scalar => Err("${name}() cannot be used as a window function")
				Ranking => Function.ranking(name, found, { framed: window.framed })
				Aggregate => Function.aggregate(name, found, { star, full: !window.framed and inner.is_empty() })
			}
		}
	}
}

column_named : Relation.Table, Str -> Try(Relation.Column, Str)
column_named = |table, name| {
	column = table.columns.find_first(|c| Relation.same(c.name, name))
		? |_| "column `${name}` does not exist in `${table.name}`${Relation.hint(name, table.columns.map(|c| c.name))}"
	if column.generated {
		Err("column `${column.name}` is generated, so it takes no value")
	} else {
		Ok(column)
	}
}

insert_values : Env, Relation.Table, List(Str), [Defaults, From(Syntax.Select)] -> Try({}, Str)
insert_values = |env, table, names, values| {
	var $columns = []
	for name in names {
		column = column_named(table, name)?
		$columns = $columns.append(column)
	}
	given = if (names.is_empty() and values_given(values)) table.columns.drop_if(|c| c.hidden or c.generated) else $columns
	match values {
		Defaults => {}
		From(select) => {
			rows = match (select.with_, select.cores, select.order, select.limit) {
				([], [Values(found)], [], []) => found
				_ => []
			}
			for row in rows {
				counted(table, given, row.len())?
				for (column, value) in given.map2(row, |column, value| (column, value)) {
					assign(env, column, value)?
				}
			}
			if rows.is_empty() {
				found = select_(env, select)?
				counted(table, given, found.columns.len())?
				for (column, output) in given.map2(found.columns, |column, output| (column, output)) {
					takes_type(column, output.value.type)?
				}
			}
		}
	}
	for column in table.columns {
		if column.required and !given.any(|t| t.name == column.name) {
			return Err("column `${column.name}` of `${table.name}` is NOT NULL and has no default, but the INSERT leaves it out")
		}
	}
	Ok({})
}

values_given : [Defaults, From(Syntax.Select)] -> Bool
values_given = |values| match values {
	Defaults => False
	From(_) => True
}

counted : Relation.Table, List(Relation.Column), U64 -> Try({}, Str)
counted = |table, given, count| if given.len() == count {
	Ok({})
} else {
	Err("the INSERT gives ${count.to_str()} values for ${given.len().to_str()} columns of `${table.name}` (${listed(given.map(|c| c.name))})")
}

## A NULL that SQLite only finds when the statement runs, such as a subquery without a
## row, is left to the column's NOT NULL.
assign : Env, Relation.Column, Syntax.Expr -> Try({}, Str)
assign = |env, column, value| {
	found = infer(env, value)?
	takes_type(column, found.type)?
	match value {
		Null if column.not_null => Err("column `${column.name}` is NOT NULL")
		Param(name) if column.not_null and found.nullable => Err("column `${column.name}` is NOT NULL, but `${name}` can be Err(Null)")
		_ => Ok({})
	}
}

takes_type : Relation.Column, Relation.Type -> Try({}, Str)
takes_type = |column, type| {
	taken = match (column.value.type, type) {
		(Any, _) | (_, Any) | (_, Null) => True
		(Real, Integer) | (Real, Number) => True
		(a, b) => a == b
	}
	if taken {
		Ok({})
	} else {
		Err("column `${column.name}` is ${Relation.type_name(column.value.type)}, but the value for it is ${Relation.type_name(type)}")
	}
}

assign_all : Env, Relation.Table, List(Syntax.Assign) -> Try({}, Str)
assign_all = |env, table, sets| {
	for { columns, value } in sets {
		match columns {
			[name] => {
				column = column_named(table, name)?
				assign(env, column, value)?
			}
			_ => {
				values = sides(env, value)?
				if values.len() != columns.len() {
					return Err("${columns.len().to_str()} columns are assigned ${values.len().to_str()} values")
				}
				for (name, found) in columns.map2(values, |name, found| (name, found)) {
					column = column_named(table, name)?
					takes_type(column, found.type)?
				}
			}
		}
	}
	Ok({})
}

check_upsert : Env, Relation.Table, Source, Syntax.Upsert -> Try({}, Str)
check_upsert = |env, table, target, upsert| {
	within = inside(env, [target])
	_ = infer_all(within, upsert.target)?
	_ = infer_all(within, upsert.target_where)?
	names = upsert.target.join_map(
		|e| match e {
			Column({ name, .. }) => [name.with_ascii_lowercased()]
			_ => []
		},
	)
	plain_target = names.len() == upsert.target.len() and upsert.target_where.is_empty()
	if plain_target and !names.is_empty() and !table.uniques.any(|u| same_columns(u.columns, names)) {
		return Err("ON CONFLICT (${Str.join_with(names, ", ")}) matches no PRIMARY KEY or UNIQUE of `${table.name}`")
	}
	excluded = { ..target, name: "excluded", qualified: True, rowid: NoRowid }
	both = inside(env, [target, excluded])
	narrowed = check_where(both, upsert.where_)?
	assign_all(narrowed, table, upsert.sets)
}

same_columns : List(Str), List(Str) -> Bool
same_columns = |a, b| a.len() == b.len() and a.all(|x| b.any(|y| Relation.same(x, y)))
