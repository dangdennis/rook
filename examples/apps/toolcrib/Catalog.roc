import rook.Route
import rook.Slug
import sql.Database
import sql.Read
import sql.Statement

Catalog :: [].{
	ToolId :: { value : Slug }.{
		parse : Str -> Try(ToolId, [BadRequest(Str)])
		parse = |s| Slug.parse(s).map_ok(|value| ToolId.{ value }).map_err(|InvalidSlug| BadRequest("Use a tool slug from the catalog."))

		codec : Route.PathCodec(ToolId)
		codec = Route.slug.map({ wrap: |value| ToolId.{ value }, unwrap: |id| id.value })

		parser_for = codec.parser()

		encoder_for = codec.encoder()

		text : ToolId -> Str
		text = |id| id.value.to_str()
	}

	Item : { slug : Str, label : Str, status : Str }

	projection : Statement
	projection = "SELECT t.slug,t.label,CASE WHEN l.tool IS NULL THEN 'available' ELSE 'on loan' END AS status FROM tools t LEFT JOIN loans l ON l.tool=t.slug"

	all! : Database.Connection => Try(List(Item), Read.Error)
	all! = |db| {
		pg = projection.concat(" ORDER BY t.label LIMIT 100")
		Read.query!(db, { sqlite: { query: pg.sql(), params: {} }, pg })
	}

	find! : Database.Connection, ToolId => Try(List(Item), Read.Error)
	find! = |db, id| {
		slug = ToolId.text(id)
		Read.query!(
			db,
			{
				sqlite: { query: projection.sql().concat(" WHERE t.slug=:slug"), params: { slug: slug } },
				pg: projection.concat(" WHERE t.slug=${slug}"),
			},
		)
	}
}

expect Catalog.ToolId.parse("cordless-drill").map_ok(Catalog.ToolId.text) == Ok("cordless-drill")

expect ["", "Hammer", "socket set", "a/b"].all(|s| Catalog.ToolId.parse(s).map_ok(Catalog.ToolId.text) == Err(BadRequest("Use a tool slug from the catalog.")))
