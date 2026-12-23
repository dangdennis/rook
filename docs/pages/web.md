# Render pages and test forms

The shop's order form renders on the server. Check the response for an order that saves and one that doesn't, then see how the view renders the submitted text.

## Check a form submission

Keep the shop running and open [the order form](http://127.0.0.1:8000/orders). Try two submissions:

- Give it an unused ID and leave the title blank. The page shows an error beside the form.
- Reuse the ID you saved, this time with a different title. The original order is unchanged.

Open your browser's Network panel before submitting to see the response codes: `422` for a blank title, `409` for a duplicate ID and `303` for a successful redirect.

## Render on the server

Find `form`, `listing` and `detail` in `Orders.roc`. The form gives `Html.text` each field error. The list uses the typed order route to make the detail links. Change the `Orders` heading in the form to `Shop orders`, restart with `zig build rook/shop`, and reload `/orders` to see the new heading.

For a full document rather than the generated fragment, return `Html.document_response` from a view like this:

```roc
view = Html.page({
    title: "Orders",
    head: [],
    body: [
        Html.h1([], [Html.text("Orders")]),
        Html.p([], [Html.text(customer_name)]),
    ],
})
response = Html.document_response(view)
```

Use `Html.response` for a fragment, such as a partial update requested by htmx. `Html.text` escapes text in either kind of view.

## Sessions and testing

The local shop checks origins without setting up a login. If you add signed sessions and CSRF checks, add the token to forms with `Csrf.hidden_input(token)`. In an in-process test, `Testing.form_session!(client, path)` loads the page and captures its cookies and token; submit them with `client.send!(form.post_form(path, fields))`. See the [form test in the todo app](../../examples/todo/Web.roc) for a working example.

## Libraries and dependencies

See the [HTML and response helpers](resources.md#html-and-http-response-helpers) for what each helper accepts, or the [package reference](packages.md) for request testing and authentication libraries. Next, [check that the order survives a restart](sql.md).
