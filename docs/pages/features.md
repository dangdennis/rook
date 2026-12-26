# Create your first order

Add a form that saves an order and redirects to its detail page. Keep the shop running from [Run your first app](quickstart.md).

## Generate the feature

In a second terminal, from the directory that holds `vendor` and `shop`:

```sh
vendor/rook/bin/rook -C shop generate Order --json --write-access public
```

It writes `shop/Orders.roc` and a numbered migration in `shop/migrations/`, and adds both to `shop/main.roc`. The running `rook dev` notices the change and rebuilds. When it says `Listening on` again, the shop has an order form and a SQLite database.

`--write-access public` lets anyone who can reach the app create orders. That's fine while it listens only on your machine. Give a real app its own write policy, and don't expose this one to the internet.

## Submit the form

1. Open [http://127.0.0.1:3000/orders](http://127.0.0.1:3000/orders).
2. Enter `first` for **ID** and `First order` for **Title**, then click **Create**. If you already used `first`, choose a fresh ID and use it on the following pages.
3. The browser lands on the order's detail URL (for example, `/orders/first`) and shows the title. Go back to `/orders` to see it in the list.

## Find the code

Open `shop/Orders.roc`. It validates the form, saves the order and builds the URL for the redirect. Open [the JSON view of the same order](http://127.0.0.1:3000/api/orders/first) to see the other response. If you chose a different ID, use it in both the detail URL and the JSON URL.

The [resource reference](resources.md) covers validation, OpenAPI and owner-scoped resources. To compare with a finished copy, see [the same shop in the repository](../../examples/shop/README.md).

Next, [see how the form handles a failed submission](web.md).
