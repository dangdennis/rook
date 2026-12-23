# Shop

This is the shop from the [Rook walkthrough](../../docs/pages/quickstart.md): a greeting, a browser order form and a JSON view backed by SQLite.

From the root of the Rook checkout:

```sh
zig build rook/shop
```

Open [http://127.0.0.1:8000/orders](http://127.0.0.1:8000/orders). Save an order with ID `first` and title `First order`. If `first` already exists, choose a fresh ID. Press Ctrl+C, restart with the same command, and open [the JSON view](http://127.0.0.1:8000/api/orders/first), substituting your ID if needed. With the default settings, the order stays in `shop.sqlite`, beside this README.

See [Set up your checkout](../../docs/pages/setup.md) for Zig and platform requirements. The sample listens on loopback and allows writes without a login. Don't expose it as a real shop.

## Read the code

- `main.roc` wires up the routes and applies pending migrations.
- `Orders.roc` validates submissions and serves the list, detail and JSON views.
- `migrations/0001_resource_orders.sql` creates the first table. Add a new numbered migration when the schema changes.

Stop the server and run `zig build rook/test-shop` to check the same flow over HTTP with a temporary database.

## Grow the same shop

Add staff actions and order states, then accept an order and queue a receipt in one transaction. Start with a local receipt log. Stripe test checkout and a real mail sender can come later without becoming prerequisites for earlier chapters. Keep each chapter working with the database created by the previous one.
