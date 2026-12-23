import pf.Sqlite
import rook.Identity
import sql.Database
import sql.Postgres
import sql.Read
import sql.Statement
import Catalog

Loans :: [].{
	change! : Database.Connection, Identity.Principal, Catalog.ToolId, [Borrow, Return] => Try(Bool, [Storage])
	change! = |db, member, tool, operation| {
		slug = Catalog.ToolId.text(tool)
		owner = Identity.Principal.owner(member)
		match db {
			SQLite(pool) => {
				query = match operation {
					Borrow => "INSERT INTO loans(tool,borrower) SELECT slug,:owner FROM tools WHERE slug=:slug ON CONFLICT(tool) DO NOTHING RETURNING tool"
					Return => "DELETE FROM loans WHERE tool=:slug AND borrower=:owner RETURNING tool"
				}
				rows : List({ tool : Str })
				rows = Sqlite.query_many!({ db: pool, query, params: { slug, owner }, limits: Sqlite.default_query_limits }) ? |_| Storage
				Ok(!rows.is_empty())
			}
			PostgreSQL(cfg) => {
				statement : Statement
				statement = match operation {
					Borrow => "INSERT INTO loans(tool,borrower) SELECT slug,${owner} FROM tools WHERE slug=${slug} ON CONFLICT(tool) DO NOTHING RETURNING tool"
					Return => "DELETE FROM loans WHERE tool=${slug} AND borrower=${owner} RETURNING tool"
				}
				result : List({ tool : Str })
				result = Postgres.query!(cfg, statement) ? |_| Storage
				Ok(!result.is_empty())
			}
		}
	}

	mine! : Database.Connection, Identity.Principal => Try(List({ tool : Str }), Read.Error)
	mine! = |db, member| {
		owner = Identity.Principal.owner(member)
		Read.query!(
			db,
			{
				sqlite: { query: "SELECT tool FROM loans WHERE borrower=:owner ORDER BY tool LIMIT 100", params: { owner: owner } },
				pg: "SELECT tool FROM loans WHERE borrower=${owner} ORDER BY tool LIMIT 100",
			},
		)
	}
}
