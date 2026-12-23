import Req
import Res
import Route

## Wrap a downstream handler and provide its context for this request.
Layer(outer, inner) :: {
	wrap : (Req, inner => Res) -> (Req, outer => Res),
	responses : List(Route.Response),
	guarded : Bool,
}.{

	## Create a layer from a function that wraps the next handler.
	new : ((Req, inner => Res) -> (Req, outer => Res)) -> Layer(outer, inner)
	new = |wrapper| Layer.{ wrap: wrapper, guarded: False, responses: [] }

	## Include actions that need no layer. Append protected groups with
	## `Layer.public(open).concat(guard.routes(private))`.
	public : List(Route.Action(ctx, Res, err)) -> List(Entry(ctx, err))
	public = |actions| new(|next!| next!).routes(actions)

	## One way a guard refuses a request: the response it sends, which also documents
	## the route.
	##
	## ```roc
	## login_required = Layer.denial(Res.redirect("/login"))
	## unavailable = Layer.denial(Res.unavailable())
	## ```
	Denial :: { refusal : Res, doc : Route.Response }

	denial : Res -> Denial
	denial = |refusal| {
		code = refusal.status()
		doc =
			if refusal.header("Location").is_ok() {
				Route.located(code, [])
			} else {
				Route.response(code, [])
			}
		Denial.{ refusal, doc }
	}

	## Authorize a request and provide the downstream context. List each denial that
	## `authorize!` can give, for the route documentation. All resulting responses are
	## private.
	##
	## ```roc
	## authenticate = Layer.guard([login_required, unavailable], |req, state|
	##     match state.auth.verify!(req) {
	##         Ok(_) => Ok({ db: state.db })
	##         Err(NotLoggedIn) => Err(login_required)
	##         Err(Unavailable) => Err(unavailable)
	##     })
	## ```
	guard : List(Denial), (Req, outer => Try(inner, Denial)) -> Layer(outer, inner)
	guard = |denials, authorize!| Layer.{
		wrap: |next!| |req, ctx| {
			response = match authorize!(req, ctx) {
				Err(refused) => refused.refusal
				Ok(authorized) => next!(req, authorized)
			}
			response.set_header("Cache-Control", "private, no-store")
		},
		guarded: True,
		responses: denials.map(|refused| refused.doc),
	}

	## Run this layer only when the predicate passes. Its early responses are
	## documented, but the route is not marked as guarded.
	when : Layer(ctx, ctx), (Req -> Bool) -> Layer(ctx, ctx)
	when = |layer, test| Layer.{
		guarded: False,
		responses: layer.responses,
		wrap: |next!| {
			run! = layer.wrap(next!)
			|req, ctx| if test(req) {
				run!(req, ctx)
			} else {
				next!(req, ctx)
			}
		},
	}

	## The first layer enters first and sees the response last.
	then : Layer(a, b), Layer(b, c) -> Layer(a, c)
	then = |first, second| Layer.{
		wrap: |next!| first.wrap(second.wrap(next!)),
		guarded: first.guarded or second.guarded,
		responses: first.responses.concat(second.responses),
	}

	## Document an early response on every action with this layer.
	responds : Layer(a, b), Route.Response -> Layer(a, b)
	responds = |layer, response| { ..layer, responses: layer.responses.append(response) }

	wrap : Layer(a, b), (Req, b => Res) -> (Req, a => Res)
	wrap = |layer, next!| (layer.wrap)(next!)

	## Attach the layer to matched actions.
	routes : Layer(outer, inner), List(Route.Action(inner, Res, err)) -> List(Entry(outer, err))
	routes = |layer, actions| actions.map(
		|action| {
			responses = layer.responses.fold_rev(action.info.responses, |response, items|
				items.drop_if(|r| r.status == response.status).append(response))
			{
				info: { ..action.info, guarded: layer.guarded, responses },
				prepare: |error!| layer.wrap(
					|req, ctx| match (action.handle!)(req, ctx) {
						Ok(res) => res
						Err(err) => error!(req, err)
					},
				),
			}
		},
	)

	Entry(ctx, err) : { info : Route.Info, prepare : (Req, err => Res) -> (Req, ctx => Res) }
}

test_login : Layer.Denial
test_login = Layer.denial(Res.new(303).add_header("Location", "/login"))

test_down : Layer.Denial
test_down = Layer.denial(Res.unavailable())

test_guard : Layer({ user : Str }, Str)
test_guard = Layer.guard(
	[test_login, test_down],
	|_, ctx|
		match ctx.user {
			"" => Err(test_login)
			"down" => Err(test_down)
			user => Ok(user)
		},
)

expect test_guard.responses == [Route.located(303, []), Route.response(503, [])]
expect [test_login, test_down].all(|refused| refused.refusal.status() == refused.doc.status)
expect Layer.denial(Res.forbidden()).doc == Route.response(403, [])

expect {
	public = Route.get("/health").handle(|_| Ok(Res.text("ok")))
	hidden = Route.get("/account").handle(|i| Ok(Res.text(i.context)))
	entries = Layer.public([public]).concat(test_guard.routes([hidden]))
	docs = Route.registry(entries).entries()
	docs.map(|item| item.path) == ["/health", "/account"] and docs.map(|item| item.responses) == [[], [Route.response(503, []), Route.located(303, [])]]
}
