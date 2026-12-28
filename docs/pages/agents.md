# Let agents use your app

A route that already works for your pages or your API can also be a tool for an agent such as Claude. The agent's owner signs in to your app, sees what the agent asks for, and approves it. You choose the routes; nothing is a tool until you say so.

The example is a small reading list. Start it from a [checkout of Rook](setup.md):

```sh
zig build examples/agents
```

It prints a password for the accounts `ann` and `ben`. Give an agent on the same computer the address `http://127.0.0.1:8000/mcp`. It opens your browser, you sign in and choose what it may do, and it can then list and add books. An agent in the cloud can't reach your computer: deploy the app on HTTPS first.

## Turn a route into a tool

`examples/agents/Web.roc` binds its routes as usual, then names three of them:

```roc
Mcp.expose(list_books, { name: "list_books", description: "List the user's books and whether each is finished.", scopes: ["books:read"] })
```

The route's path, query and body fields become the tool's arguments, with the schemas the route already has. The tool runs the route's handler, so validation and ownership are the ones you've already written. The fourth route removes a book. It isn't in the list, so no agent can see it or call it.

A tool doesn't run the layers in front of the route. It doesn't need to: the handler takes the context that only a layer can make, and the agent's layer has to make the same one from the agent's token.

```roc
OAuth.require(
    |ctx| ctx.agents,
    |ctx, access| Ok({ scopes: access.scopes(), reader: { db: ctx.db, owner: access.owner() } }),
).routes([agent_endpoint])
```

If one of the route's layers does something else that matters, such as a rate limit, put that on the agent's endpoint too. The handler gets a new request without the agent's headers, so it never sees the token.

Some routes can't be tools: one that answers HTML, takes a file, or has the same name in its path and its body. The app stops at startup and names the route.

## Ask the person

`OAuth.routes` answers the requests that agents make on their own: finding your app's sign-in, registering, and trading codes for tokens. Anyone can register an agent. Rook limits each address to 60 registrations per hour. Behind a proxy, that needs the `proxy` setting in [Deploy a Rook app](operations.md#behind-a-proxy). The page that asks the person is yours, at `/oauth/authorize`, behind your own login.

1. `OAuth.consent!` checks the agent's request. If it gives `Refused`, show the message. Never send the person on: a bad request may name an address nobody checked.
2. Show `client_name` with `host`, and the scopes. Anyone can call their agent anything, so the host is what tells the person where access goes. When `is_local` is true, it goes to a program on their computer.
3. `OAuth.approve!` takes the scopes the person left on. It needs their `Login`, and the form needs its CSRF token like any other.

Send a signed-out visitor to your login page and back to the same URL afterwards. The example's `with_login!` does that.

Add `OAuth.csrf_exempt` and `/mcp` to the paths that `Csrf.middleware` skips. Agents send a token there and never a cookie. Leave `/oauth/authorize` protected.

## Know what a connection can do

| Limit | What it means |
| --- | --- |
| Scope | An agent sees and calls only the tools whose scopes the person approved. A call to another gets 403 and names the scopes it needs. |
| Account | The token belongs to the account that approved it. Your handler gets that owner and nothing the agent sent. |
| Address | Tokens work only at your endpoint. |
| Time | An access token lasts an hour. The agent renews it without the person for 30 days, and then has to ask again. |
| Copies | Each renewal token works once. If one is used twice, someone has a copy, and the connection ends. |
| Database | It holds digests of codes and tokens, which can't be used as tokens. |

`OAuth.connections!` lists an account's agents for its settings page, and `OAuth.disconnect!` ends one at once. After a password reset or when an account closes, call `OAuth.disconnect_all!`. Signing out doesn't disconnect agents.

What an agent reads can carry instructions from other people. If a tool returns text that others wrote, think twice before you offer that agent a tool that deletes, pays or sends.

## Check it

`examples/agents/tests.roc` runs the whole exchange in process: a connection, a missing scope, another person's book, a wrong verifier, a reused token and a forged approval.

```sh
zig build examples/test
```

[rook-auth](../../libraries/rook-auth/README.md#agents) and [rook-mcp](../../libraries/rook-mcp/README.md) have the full interface.
