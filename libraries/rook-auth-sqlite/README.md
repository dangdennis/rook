# Rook Auth SQLite

Keeps [rook-auth](../rook-auth/README.md)'s logins and failure counts in SQLite, on the Rook native web platform. Import `rook-auth-sqlite/main.roc` as `authdb`. Keep `rook`, `rook-sql` and `rook-auth` alongside it when copying the package.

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

`tests/storage` checks both stores against a real database: `zig build rook/test-storage`. [rook-auth-postgres](../rook-auth-postgres/README.md) is the PostgreSQL twin, and that suite runs the same scenarios against it.
