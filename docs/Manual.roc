import rook.Attr
import rook.Csp
import rook.Html
import Markup
import "pages/overview.md" as p_overview : Str
import "pages/quickstart.md" as p_quickstart : Str
import "pages/setup.md" as p_setup : Str
import "pages/routing.md" as p_routing : Str
import "pages/features.md" as p_features : Str
import "pages/web.md" as p_web : Str
import "pages/sql.md" as p_sql : Str
import "pages/durability.md" as p_durability : Str
import "pages/temporal.md" as p_temporal : Str
import "pages/agents.md" as p_agents : Str
import "pages/dbos.md" as p_dbos : Str
import "pages/packages.md" as p_packages : Str
import "pages/resources.md" as p_resources : Str
import "pages/benchmarks.md" as p_benchmarks : Str
import "pages/manual.md" as p_manual : Str
import "pages/operations.md" as p_operations : Str

Manual :: [].{
	Entry : { path : Str, label : Str, group : Str, source : Str }

	Page : { path : Str, body : List(U8) }

	entries : List(Entry)
	entries = [
		{ path: "/", label: "What's Rook?", group: "Start here", source: p_overview },
		{ path: "/guide/quickstart.html", label: "Run your first app", group: "Start here", source: p_quickstart },
		{ path: "/guide/features.html", label: "Create your first order", group: "Build an app", source: p_features },
		{ path: "/guide/web.html", label: "Render pages and test forms", group: "Build an app", source: p_web },
		{ path: "/guide/sql.html", label: "Store data with SQL", group: "Build an app", source: p_sql },
		{ path: "/guide/durability.html", label: "Handle retries and background work", group: "Build an app", source: p_durability },
		{ path: "/guide/agents.html", label: "Let agents use your app", group: "Build an app", source: p_agents },
		{ path: "/guide/dbos.html", label: "DBOS", group: "Choose a workflow", source: p_dbos },
		{ path: "/guide/temporal.html", label: "Temporal", group: "Choose a workflow", source: p_temporal },
		{ path: "/guide/routing.html", label: "HTTP and routing", group: "Look it up", source: p_routing },
		{ path: "/guide/packages.html", label: "Packages", group: "Look it up", source: p_packages },
		{ path: "/guide/resources.html", label: "Generated resources", group: "Look it up", source: p_resources },
		{ path: "/guide/operations.html", label: "Deploy a Rook app", group: "Look it up", source: p_operations },
		{ path: "/guide/benchmarks.html", label: "Measure a Rook app", group: "Look it up", source: p_benchmarks },
		{ path: "/guide/setup.html", label: "Set up your checkout", group: "Look it up", source: p_setup },
		{ path: "/guide/manual.html", label: "Building the manual", group: "Contribute", source: p_manual },
	]

	Article : { entry : Entry, title : Str, lead : Str, content : Markup.Parts, headings : Str }

	pages : () -> List(Page)
	pages = || {
		articles = entries.map(compile)
		walkthrough = entries.keep_if(|item| item.group == "Start here" or item.group == "Build an app")
		groups = ["Start here", "Build an app", "Choose a workflow", "Look it up", "Contribute"].map(
			|group| (group, articles.keep_if(|article| article.entry.group == group)),
		)
		articles.map(|article| render(article, walkthrough, groups))
	}

	policy : Csp
	policy =
		Csp.empty
			.default_src(["'none'"])
			.style_src(["'self'"])
			.script_src(["'self'"])
			.img_src(["'self'", "data:"])
			.connect_src(["'self'"])
			.base_uri(["'none'"])
			.form_action(["'none'"])

	compile : Entry -> Article
	compile = |entry| {
		lines = entry.source.split_on("\n")
		(title, lead, rest) = match lines {
			[first, "", description, "", .. as content] => (first.drop_prefix("# "), description, content)
			_ => (entry.label, "", lines)
		}
		content = Markup.compile(rest)
		headings = Str.join_with(content.sections.map(|section| section.title), "\n")
		{ entry, title, lead, content, headings }
	}

	render : Article, List(Entry), List((Str, List(Article))) -> Page
	render = |{ entry, title, lead, content, .. }, walkthrough, navigation| {
		overview = entry.path == "/"
		position = walkthrough.find_first_index(|item| item.path == entry.path)
		groups = navigation.map(
			|(group, articles)| {
				items = articles.map(
					|article| {
						item = article.entry
						current = item.path == entry.path
						link = Html.a(
							[Attr.href(item.path), Attr.data("sections", article.headings), Attr.when(current, Attr.aria("current", "page"))],
							[Html.text(item.label)],
						)
						if current and !content.sections.is_empty() {
							links = content.sections.map(|section| Html.li([], [Html.a([Attr.href("#${section.id}")], [Html.text(section.title)])]))
							Html.li([], [link, Html.ul([Attr.class("toc")], links)])
						} else {
							Html.li([], [link])
						}
					},
				)
				Html.div([Attr.class("nav-group")], [Html.h2([], [Html.text(group)]), Html.ul([], items)])
			},
		)
		heading = if overview {
			Html.h1([], [Html.text(title)])
		} else {
			Html.h1([], [Html.span([Attr.class("crumb")], [Html.text(entry.group)]), Html.text(title)])
		}
		pager = match position {
			Err(_) => Html.when(False, Html.span([], []))
			Ok(index) => Html.nav(
				[Attr.class("pager"), Attr.aria("label", "Walkthrough pages")],
				[
					match walkthrough.take_first(index).last() {
						Ok(previous) => Html.a([Attr.class("previous"), Attr.href(previous.path), Attr.rel("prev")], [Html.span([], [Html.text("Previous")]), Html.text(previous.label)])
						Err(_) => Html.span([], [])
					},
					match walkthrough.get(index + 1) {
						Ok(next) => Html.a([Attr.class("next"), Attr.href(next.path), Attr.rel("next")], [Html.span([], [Html.text("Next")]), Html.text(next.label)])
						Err(_) => Html.span([], [])
					},
				],
			)
		}
		document = Html.document({
			title: if (overview) "Rook · Web apps in Roc" else "${title} · Rook",
			html_attrs: [Attr.lang("en")],
			body_attrs: [],
			head: [
				Html.meta([Attr.attr("http-equiv", "Content-Security-Policy"), Attr.content(policy.to_str())]),
				Html.meta([Attr.name("description"), Attr.content(lead)]),
				Html.meta([Attr.name("theme-color"), Attr.content("#f6f4ef"), Attr.attr("media", "(prefers-color-scheme: light)")]),
				Html.meta([Attr.name("theme-color"), Attr.content("#111017"), Attr.attr("media", "(prefers-color-scheme: dark)")]),
				Html.link([Attr.rel("icon"), Attr.type_("image/svg+xml"), Attr.href("/assets/icon.svg")]),
				Html.link([Attr.rel("stylesheet"), Attr.href("/assets/manual.css")]),
				Html.script([Attr.defer, Attr.src("/assets/manual.js")], []),
			],
			body: [
				Html.a([Attr.class("skip-link"), Attr.href("#main")], [Html.text("Skip to content")]),
				Html.header([Attr.class("topbar")], [brand]),
				Html.div(
					[Attr.class("shell")],
					[
						Html.aside(
							[Attr.class("sidebar"), Attr.id("manual-navigation")],
							[
								brand,
								Html.button([Attr.class("search-trigger"), Attr.flag("data-open-search"), Attr.type_("button")], [Html.span([], [Html.text("Search")]), Html.element("kbd", [], [Html.text("Ctrl K")])]),
								Html.nav([Attr.aria("label", "Documentation")], groups),
								Html.p([Attr.class("sidebar-foot")], [Html.text("Rook 0.3.0 · Roc nightly")]),
							],
						),
						Html.main(
							[Attr.class("article"), Attr.id("main")],
							[
								heading,
								Html.p([Attr.class("lede")], Markup.inline(lead)),
								Html.when(
									overview,
									Html.div(
										[Attr.class("cards")],
										[
											card("/guide/quickstart.html", "Run your first app", "Install Rook with Roc, create an app and send it a request."),
											card("/guide/features.html", "Create your first order", "Follow a form from the browser to the database."),
										],
									),
								),
								content.body,
								pager,
							],
						),
					],
				),
			],
		})
		{ path: entry.path, body: Html.render_document(document).to_utf8() }
	}
}

card = |url, title, description| Html.a([Attr.class("card"), Attr.href(url)], [Html.strong([], [Html.text(title)]), Html.p([], [Html.text(description)])])

brand = Html.a(
	[Attr.class("brand"), Attr.href("/")],
	[Html.i([Attr.class("rook-icon"), Attr.aria("hidden", "true")], []), Html.span([], [Html.text("Rook")])],
)
