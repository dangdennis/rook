# Create your first order

The browser form saves an order and redirects to its detail page. Keep the shop running from [Run your first app](quickstart.md).

## Submit the form

1. Open [http://127.0.0.1:8000/orders](http://127.0.0.1:8000/orders).
2. Enter `first` for **ID** and `First order` for **Title**, then click **Create**. If you already used `first`, choose a fresh ID and use it on the following pages.
3. The browser lands on the order's detail URL (for example, `/orders/first`) and shows the title. Go back to `/orders` to see it in the list.

## Find the code

Open `examples/shop/Orders.roc`. It validates the form, saves the order and builds the URL for the redirect. Open [the JSON view of the same order](http://127.0.0.1:8000/api/orders/first) to see the other response. If you chose a different ID, use it in both the detail URL and the JSON URL.

The shop already has the order routes and its first migration. The [from-scratch guide](setup.md#build-it-from-scratch) shows how to generate them. The [resource reference](resources.md) covers validation, OpenAPI and owner-scoped resources.

Next, [see how the form handles a failed submission](web.md).
