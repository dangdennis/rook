app [main!] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	rook: "../../libraries/rook/main.roc",
}

import http.Request
import rook.App
import rook.Req
import rook.Res
import rook.Route

create! = |input| {
	order : { title : Str }
	order = input.request.json()?
	Ok(Res.json(order).with_status(201))
}

web = App.new([Route.post("/orders").handle(create!)])

main! = |_| {
	request = Request.from_method(POST)
		.with_uri("https://shop.example/orders")
		.add_header("Content-Type", "application/json")
		.with_body(Json.to_str({ title: "Desk" }).to_utf8())

	response = web.handle!(Req.from_request(request), {}).to_response()
	echo!(response.status().to_str())
	echo!(Str.from_utf8_lossy(response.body()))
	Ok({})
}
