# Building the manual

For contributors to the Rook manual. Edit Markdown in the repository, then export the same pages as static HTML.

## Edit a page

Pages live in `docs/pages/`. You get level-two and level-three headings, lists, `> ` notes, tables, inline code, **bold**, links, and fenced Roc, SQL or shell. Link to another page by its file name and it becomes a manual link; link to any other file in the repository and it opens on GitHub.

`docs/Manual.roc` holds the catalog, which sets the order, the sidebar and the routes. Level-two headings show up under the current page in the sidebar and in search.

## Render and export

From the Rook repository root, use `zig build rook/dev` to preview changes. Stop that process before running the next command. `zig build rook/docs` exports to `dist/` and checks the rendered links.

```sh
zig build rook/dev
zig build rook/docs
```

The server compiles pages at startup and reads the compiled table for each request. Export fetches the same URLs over HTTP into that directory, so a static host can serve the result with no Roc anywhere. Search and copy run on a small local script.

## Publish the manual

`docs/Dockerfile` builds the manual, starts it once, and saves every page it lists into `/site`, along with a `_headers` file carrying the server's security headers. On Railway, that image deploys as a static Website with `site` as its output directory, so no server runs at all. Every push that touches the manual or its libraries rebuilds it.

```sh
docker build -f docs/Dockerfile --output type=local,dest=out .
```

That leaves the site in `out/site`. Without Docker, run `docs/export.sh /tmp/manual /tmp/site` from the repository root, substituting the path to your built manual. The exporter writes `index.html`, the guide pages and `_headers` to the output folder.
