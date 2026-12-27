# Rook Auth SQLite

Keeps [rook-auth](../rook-auth/README.md)'s logins, failure counts and connected agents in SQLite, on the Rook native web platform. Import `rook-auth-sqlite/main.roc` as `authdb`. Keep `rook`, `rook-sql` and `rook-auth` alongside it when copying the package.

```roc
import authdb.SqliteAuth

Migrate.apply!(db, [
    { version: 1, statements: SqliteAuth.schema },
])?
auth = Auth.local({ storage: SqliteAuth.storage(db), owner: "reader", account, session, rules })?
```

| Value | What it is |
| --- | --- |
| `storage(db)` | The `Auth.Storage` for `Auth.local`: both stores below in one database. |
| `logins(db)` | A `Logins.Storage` on the `rook_sessions` table. |
| `throttle(db)` | A `Throttle.Storage` on the `rook_throttle` table. |
| `schema` | Both tables, as one migration version. |
| `throttle_schema` | The `rook_throttle` table alone, for an app that uses only `throttle`. |
| `oauth(db)` | An `OAuth.Storage` on tables named `rook_oauth_...`. |
| `oauth_schema` | Those tables. Add them as a migration version of their own if people can connect agents. |
| `oauth_index` | An index that keeps registering agents fast. Add it as the version after `oauth_schema`. |

`tests/storage` checks the stores against a real database: `zig build rook/test-storage`. [rook-auth-postgres](../rook-auth-postgres/README.md) is the PostgreSQL twin, and that suite runs the same scenarios against it.
