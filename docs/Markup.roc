import rook.Attr
import rook.Html
import Highlight

Markup :: [].{

	Section : { id : Str, title : Str }

	Parts : { body : Html, sections : List(Section) }

	compile : List(Str) -> Parts
	compile = |lines| {
		result = blocks(lines, [], [])
		{ body: Html.fragment(result.body), sections: result.sections }
	}

	blocks = |lines, body, sections|
		match lines {
			[] => { body, sections }
			["", .. as rest] => blocks(rest, body, sections)
			[line, .. as rest] => {
				if line.starts_with("## ") {
					title = line.drop_prefix("## ")
					id = slug(title)
					blocks(rest, body.append(Html.h2([Attr.id(id)], [Html.a([Attr.class("anchor"), Attr.href("#${id}")], [Html.text(title)])])), sections.append({ id, title }))
				} else if line.starts_with("### ") {
					title = line.drop_prefix("### ")
					blocks(rest, body.append(Html.h3([Attr.id(slug(title))], inline(title))), sections)
				} else if line.starts_with("- ") {
					list = items(lines, [])
					blocks(list.rest, body.append(Html.ul([], list.items)), sections)
				} else if line.starts_with("> ") {
					blocks(rest, body.append(Html.blockquote([], [Html.p([], inline(line.drop_prefix("> ")))])), sections)
				} else if line.starts_with("|") {
					match rest {
						[separator, .. as lines_after] if separator.starts_with("| ---") => {
							labels = cells(line)
							table = table_rows(lines_after, labels, [])
							head = Html.tr([], labels.map(|label| Html.th([], inline(label))))
							blocks(table.rest, body.append(Html.div([Attr.class("table")], [Html.table([], [Html.thead([], [head]), Html.tbody([], table.rows)])])), sections)
						}
						_ => blocks(rest, body.append(Html.p([], inline(line))), sections)
					}
				} else if line.starts_with("```") {
					lang = line.drop_prefix("```")
					block = fence(rest, [])
					listing = Highlight.render(lang, Str.join_with(block.code, "\n"))
					label = match lang.split_first(" ") {
						Ok({ before, after: _ }) => before
						Err(_) => lang
					}
					blocks(
						block.rest,
						body.append(
							Html.figure(
								[Attr.class("code-frame"), Attr.data("lang", label)],
								[Html.pre([], [Html.code([], [listing])])],
							),
						),
						sections,
					)
				} else {
					blocks(rest, body.append(Html.p([], inline(line))), sections)
				}
			}
		}

	items = |lines, done| match lines {
		[line, .. as rest] if line.starts_with("- ") => items(rest, done.append(Html.li([], inline(line.drop_prefix("- ")))))
		_ => { items: done, rest: lines }
	}

	cells = |line| line.split_on("|").drop_first(1).drop_last(1).map(|value| value.trim())

	## A body row. Each cell carries its column's heading, which narrow screens
	## show above the cell when the table stacks.
	row = |line, labels| {
		values = cells(line)
		Html.tr([], values.map_with_index(|value, index| Html.td([Attr.data("label", labels.get(index) ?? "")], inline(value))))
	}

	table_rows = |lines, labels, rows| match lines {
		[line, .. as more] if line.starts_with("|") => table_rows(more, labels, rows.append(row(line, labels)))
		_ => { rows, rest: lines }
	}

	## Inline Markdown: `code`, **strong** and [label](target). Anything else is text.
	inline : Str -> List(Html)
	inline = |text| spans(text.to_utf8(), [], [])

	spans : List(U8), List(U8), List(Html) -> List(Html)
	spans = |bytes, plain, out| match bytes {
		[] => flush(plain, out)
		[tick, .. as rest] if tick == '`' =>
			match split_at(rest, ['`']) {
				Ok((code, after)) => spans(after, [], flush(plain, out).append(Html.code([], [Html.text(Str.from_utf8_lossy(code))])))
				Err(NotFound) => spans(rest, plain.append(tick), out)
			}
		[a, b, .. as rest] if a == '*' and b == '*' =>
			match split_at(rest, ['*', '*']) {
				Ok((inner, after)) if !inner.is_empty() => spans(after, [], flush(plain, out).append(Html.strong([], spans(inner, [], []))))
				_ => spans(rest, plain.concat([a, b]), out)
			}
		[open, .. as rest] if open == '[' =>
			match split_at(rest, [']', '(']) {
				Ok((label, tail)) =>
					match split_at(tail, [')']) {
						Ok((target, after)) => {
							href = link(Str.from_utf8_lossy(target))
							external = href.starts_with("https://")
							attrs = if (external) [Attr.href(href), Attr.rel("noopener")] else [Attr.href(href)]
							spans(after, [], flush(plain, out).append(Html.a(attrs, spans(label, [], []))))
						}
						Err(NotFound) => spans(rest, plain.append(open), out)
					}
				Err(NotFound) => spans(rest, plain.append(open), out)
			}
		[c, .. as rest] => spans(rest, plain.append(c), out)
	}

	flush = |plain, out| if (plain.is_empty()) out else out.append(Html.text(Str.from_utf8_lossy(plain)))

	split_at : List(U8), List(U8) -> Try((List(U8), List(U8)), [NotFound])
	split_at = |bytes, needle| match find(bytes, needle, 0) {
		Ok(at) => Ok((bytes.sublist({ start: 0, len: at }), bytes.drop_first(at + needle.len())))
		Err(NotFound) => Err(NotFound)
	}

	find : List(U8), List(U8), U64 -> Try(U64, [NotFound])
	find = |bytes, needle, at|
		if at + needle.len() > bytes.len() {
			Err(NotFound)
		} else if bytes.drop_first(at).starts_with(needle) {
			Ok(at)
		} else {
			find(bytes, needle, at + 1)
		}

	## Where a link in a page goes. Pages live in docs/pages, so a
	## relative link to another page becomes its manual URL, and a relative link
	## to any other file in the repository opens the file on GitHub.
	link : Str -> Str
	link = |target| {
		(path, anchor) = match target.split_first("#") {
			Ok({ before, after }) => (before, "#${after}")
			Err(_) => (target, "")
		}
		if path.is_empty() or path.starts_with("/") or path.contains("://") or path.starts_with("mailto:") {
			target
		} else {
			file = normalize(["docs", "pages"], path.split_on("/"))
			match file {
				["docs", "pages", name] if name.ends_with(".md") => {
					stem = name.drop_suffix(".md")
					if (stem == "overview") "/${anchor}" else "/guide/${stem}.html${anchor}"
				}
				_ => "${repository}/${Str.join_with(file, "/")}${anchor}"
			}
		}
	}

	repository = "https://github.com/dangdennis/rook/blob/main"

	normalize : List(Str), List(Str) -> List(Str)
	normalize = |base, parts| match parts {
		[] => base
		["..", .. as rest] => normalize(base.drop_last(1), rest)
		[".", .. as rest] => normalize(base, rest)
		["", .. as rest] => normalize(base, rest)
		[part, .. as rest] => normalize(base.append(part), rest)
	}

	slug = |title| Str.from_utf8_lossy(
		title.to_utf8().fold(
			[],
			|out, c| {
				if c >= 'A' and c <= 'Z' {
					out.append(c + 32)
				}
				else if (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') {
					out.append(c)
				}
				else if c == ' ' {
					out.append('-')
				}
				else {
					out
				}
			},
		),
	)

	fence = |lines, code| match lines {
		[] => { code, rest: [] }
		["```", .. as rest] => { code, rest }
		[line, .. as more] => fence(more, code.append(line))
	}
}

expect Markup.link("../../site/main.roc") == "https://github.com/dangdennis/rook/blob/main/site/main.roc"
expect Markup.link("../../libraries/rook-jobs/README.md") == "https://github.com/dangdennis/rook/blob/main/libraries/rook-jobs/README.md"
expect Markup.link("routing.md#errors") == "/guide/routing.html#errors"
expect Markup.link("overview.md") == "/"
expect Markup.link("https://roc-lang.org") == "https://roc-lang.org"
expect Markup.link("#top") == "#top"

expect {
	article = Markup.compile(["## A section", "```sh", "## A comment", "```"])
	article.sections.map(|section| section.title) == ["A section"]
}
