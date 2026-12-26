app [Model, Msg, init, subscriptions, update, view] {
	html: "https://github.com/niclas-ahden/joy-html/releases/download/0.18.0/6XAQypURmG12GNMHHZmjcXVGtctYy52mmPZoaUMWejRK.tar.zst",
	pf: platform "https://github.com/niclas-ahden/joy/releases/download/0.35.0/FtRCTy7CSPSdS2vLzGJPwYfcGurQfoaADXPNT8aJBBCr.tar.zst",
	shared: "../shared/main.roc",
}

import html.Html
import pf.Effect
import pf.Http
import shared.Api
import shared.Board
import shared.Dish

Model : Board.Model

Answer : Try(Http.Response, [HttpErr([Timeout, NetworkError])])

Msg : [Page(Board.Msg), Added(Answer), Gone(I64, Answer)]

## The flags are the dishes the server rendered, so the first view matches its markup.
init : Str -> (Model, List(Effect(Msg)))
init = |flags| {
	dishes : Try(List(Dish.Saved), _)
	dishes = Json.parse(flags)
	(Board.start(dishes ?? []), [])
}

update : Model, Msg -> (Model, List(Effect(Msg)))
update = |model, msg|
	match msg {
		Page(CookTyped(cook)) => ({ ..model, cook }, [])
		Page(NameTyped(name)) => ({ ..model, name }, [])
		Page(ServesTyped(serves)) => ({ ..model, serves }, [])
		Page(Submitted) =>
			match Board.entered(model) {
				Ok(dish) => ({ ..model, errors: [], status: Busy }, [post(dish)])
				Err(errors) => ({ ..model, errors, status: Ready }, [])
			}
		Page(Removed(id)) => ({ ..model, status: Busy }, [send(DELETE, Api.remove.href(id), [], |answer| Gone(id, answer))])
		Added(Ok({ status: 201, body, .. })) => {
			saved : Try(Dish.Saved, _)
			saved = Json.parse(Str.from_utf8_lossy(body))
			match saved {
				Ok(dish) => ({ ..Board.start(model.dishes.append(dish)), cook: model.cook }, [])
				Err(_) => failed(model)
			}
		}
		Added(Ok({ status: 422, body, .. })) => ({ ..model, errors: refused(body), status: Ready }, [])
		Added(_) => failed(model)
		Gone(id, Ok({ status, .. })) if status == 204 or status == 404 => ({ ..model, dishes: model.dishes.drop_if(|dish| dish.id == id), status: Ready }, [])
		Gone(_, _) => failed(model)
	}

failed : Model -> (Model, List(Effect(Msg)))
failed = |model| ({ ..model, status: Failed("That didn't save. Try again.") }, [])

post : Dish.New -> Effect(Msg)
post = |dish| send(POST, Api.add.href({}), Json.to_str(dish).to_utf8(), |answer| Added(answer))

send : [POST, DELETE], Str, List(U8), (Answer -> Msg) -> Effect(Msg)
send = |method, uri, body, to_msg|
	Http.request(
		{
			..Http.default_request,
			method: if (method == POST) POST else DELETE,
			uri,
			body,
			headers: [{ name: "Content-Type", value: "application/json" }, { name: "Accept", value: "application/json" }],
			timeout_ms: TimeoutMilliseconds(10000),
		},
		to_msg,
	)

## The fields of a 422, as Rook writes them.
refused : List(U8) -> Dish.Errors
refused = |body| {
	answer : Try({ errors : List({ field : Str, message : Str }) }, _)
	answer = Json.parse(Str.from_utf8_lossy(body))
	match answer {
		Ok({ errors }) => errors.map(|{ field, message }| (field, message))
		Err(_) => []
	}
}

view : Model -> Html(Msg)
view = |model| Board.view(model).map(|msg| Page(msg))

subscriptions = |_model| []

expect refused("{\"error\":\"name is required\",\"errors\":[{\"field\":\"name\",\"message\":\"is required\"}]}".to_utf8()) == [("name", "is required")]
