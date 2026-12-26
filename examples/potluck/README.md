# Potluck: Joy in the browser, Rook on the server

A sign-up board written in Roc from the database to the button. The page is a [Joy](https://github.com/niclas-ahden/joy) app and the server is a Rook app, and both import the [shared](shared) package.

```sh
zig build examples/potluck         # http://localhost:8000, with hot reloading
zig build examples/potluck-test    # the shared rules and views, then the server over HTTP
```

Save a change to `shared/Board.roc` while it runs: both sides rebuild, and the open page changes and keeps what you typed.

It listens only on this machine, and anyone who can open it can add and remove dishes. A public app needs a login and its own rules for who may do what.

## What the two sides share

| Module | The server | The browser |
| --- | --- | --- |
| [`Dish`](shared/Dish.roc) | Checks a dish before it saves it, and answers 422 with the bad fields | Checks the same dish before it sends it |
| [`Api`](shared/Api.roc) | Binds a handler to each route | Builds the address of each request with `href` |
| [`Board`](shared/Board.roc) | Renders the page, so the dishes are in the HTML | Takes that HTML over and updates it |

Rename a field of `Dish.New` and both programs stop compiling until they agree.

## How a page starts

1. `server/main.roc` reads the dishes and renders `Board.view` with joy-html. The same dishes go into the page as JSON, in the flags.
2. Joy's loader fetches the bundle, and `client/app.roc` builds its first model from the flags. It is the model the server rendered, so Joy keeps the elements already on the page.
3. From then on the browser sends JSON to `/api/dishes` and updates its own model from the answers.

## Fitting the two together

- **Two HTML types.** The shared view uses joy-html, because Joy's platform needs that type. `Res.html` sends what `Html.document` renders. Rook's own `Html` can't go to the browser.
- **Keep schemas on the server.** Rook's `rook` package needs no platform, so its routes and `Validate` compile to WebAssembly too. A body schema does as well, but when this bundle was measured it added about 30 KB compressed. `Api` therefore leaves bodies out and `server/main.roc` adds them.
- **Ask for JSON.** Rook answers a refused body in plain text unless the request has `Accept: application/json`.
- **Content Security Policy.** Joy needs `'wasm-unsafe-eval'` in `script-src`. Hot reloading also needs a `connect-src` for Joy's own port, which the server allows only under `joy dev`.

## Files

`joy.sh` runs Joy's own command line, built on first use from the release it pins. `./joy.sh build` writes what you would deploy to `dist/`, and it writes `generated/`, which gives the server the names of the built files.
