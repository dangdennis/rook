# Rook Auth PostgreSQL

Keeps [rook-auth](../rook-auth/README.md)'s logins, failure counts and connected agents in PostgreSQL, on the Rook native web platform. Import `rook-auth-postgres/main.roc` as `authdb`. Keep `rook`, `rook-sql` and `rook-auth` alongside it when copying the package.

```roc
import authdb.PostgresAuth

db = Postgres.open(Duration.seconds(5))?
db.migrate!([{ version: 1, statements: PostgresAuth.schema }])?
auth = Auth.local({ storage: PostgresAuth.storage(db), owner: "reader", account, session, rules })?
```

| Value | What it is |
| --- | --- |
| `storage(db)` | The `Auth.Storage` for `Auth.local`: both stores below in one database. |
| `logins(db)` | A `Logins.Storage` on the `rook_sessions` table. |
| `throttle(db)` | A `Throttle.Storage` on the `rook_throttle` table. |
| `schema` | Both tables and the owner index. Add it to your migrations as one version. |
| `oauth(db)` | An `OAuth.Storage` on tables named `rook_oauth_...`. |
| `oauth_schema` | Those tables. Add them as a migration version of their own if people can connect agents. |
| `oauth_index` | An index that keeps registering agents fast. Add it as the version after `oauth_schema`. |

Each operation is one transaction with the deadline of the `Postgres` handle. Every value is a bound parameter of a `Statement`. `list!` returns at most 1000 logins of an account.

It is the PostgreSQL twin of [rook-auth-sqlite](../rook-auth-sqlite/README.md): the same `Storage` contracts, and `tests/storage` runs the same scenarios against both (`zig build rook/test-storage`, which starts a throwaway PostgreSQL).
