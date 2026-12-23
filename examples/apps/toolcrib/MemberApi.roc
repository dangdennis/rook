import rook.Layer
import rook.Route
import rook.Identity
import rook.Res
import Catalog
import Loans

MemberApi :: [].{

	unauthorized = Layer.denial(Identity.unauthorized("Tool Crib"))

	authorize! = |req, ctx| {
		users = match ctx.users {
			Members(registry) => registry
			ReadOnly => return Err(unauthorized)
		}
		member = Identity.authenticate(users, req) ? |_| unauthorized
		Ok({ db: ctx.db, member })
	}

	path = |base| base.capture_with("tool", Catalog.ToolId.codec)

	list! = |input| {
		rows = Loans.mine!(input.context.db, input.context.member) ?? (return Ok(Res.server_error()))
		Ok(Res.json(rows))
	}

	borrow! = |input| {
		changed = Loans.change!(input.context.db, input.context.member, input.params, Borrow) ?? (return Ok(Res.server_error()))
		if changed {
			return Ok(Res.no_content())
		}
		items = Catalog.find!(input.context.db, input.params) ?? (return Ok(Res.server_error()))
		Ok(
			if items.is_empty() {
				Res.not_found()
			} else {
				Res.conflict("This tool is already on loan.")
			},
		)
	}

	return_tool! = |input| {
		changed = Loans.change!(input.context.db, input.context.member, input.params, Return) ?? (return Ok(Res.server_error()))
		Ok(
			if changed {
				Res.no_content()
			} else {
				Res.not_found()
			},
		)
	}

	actions = Layer.guard([unauthorized], authorize!).routes([
		Route.get("/me/loans").handle(list!),
		path(Route.post("/me/loans")).handle(borrow!),
		path(Route.delete("/me/loans")).handle(return_tool!),
	])
}
