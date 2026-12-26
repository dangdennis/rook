# SQLite and PostgreSQL

The shop stores your orders in a SQLite file. Restart the app and read the same order back, then look at the query that reads it.

## Read an order after a restart

Stop the shop with Ctrl+C, then run the same command again:

```sh
vendor/rook/bin/rook -C shop dev
```

Reopen [http://127.0.0.1:3000/api/orders/first](http://127.0.0.1:3000/api/orders/first), substituting your ID if you used a different one. The order is still there. The app creates `shop/shop.sqlite` on its first run and reuses it when it restarts.

Read `find!` in `shop/Orders.roc`. It selects from `resource_orders`, binds the requested ID, and returns the row to either the HTML or JSON view. The migration under `migrations/` defines that table. Rook applies the same migration list each time the app starts but only runs entries it hasn't recorded yet.

## SQLite

The shop uses a bounded SQLite pool. Here is the same pattern in the counter app: bind a value by name and decode each row into a Roc record. In this example the column is `value`:

```roc
rows : List({ value : I64 })
rows = SQLite.query("SELECT value FROM counters WHERE name = :name")
    .all!(SQLite.pool(db), { name: name })?
```

### Let the compiler check a query

`SQLite.query` finds a misspelled column when the query runs. `Checked` finds it when you run `roc check`. The [guestbook](https://github.com/dangdennis/rook/blob/main/examples/apps/guestbook/Messages.roc) uses it. Give it the migrations your app applies, then name the type that carries them:

```roc
import sql.Checked

tables = Checked.catalog(migrations)

Tables := [].{
    catalog : {} -> Checked.Catalog
    catalog = |_| tables
}

db : Checked(Tables)
db = Checked.on(SQLite.pool(pool))

entries : List({ author : Str, message : Str })
entries = db.all!("SELECT author, message FROM messages ORDER BY id DESC LIMIT 25", {})?
```

Change `message` to `mesage` in the query and check the app. The compiler names the line of the query and says:

```
column `mesage` does not exist in `messages` (did you mean `message`?)
```

It also refuses a parameter of the wrong type, a missing parameter, an INSERT that leaves out a required column, and a field that ignores NULL. A column that can be NULL needs a field such as `Try(Str, [Null])`. That includes the right side of a LEFT JOIN.

The check covers SELECT, INSERT, UPDATE and DELETE on SQLite. Constraints such as UNIQUE still fail when the statement runs, and the compiler skips queries in functions your app never calls. Keep `SQLite.query` for SQL that you build at run time or that the check can't read. [The library's README](https://github.com/dangdennis/rook/blob/main/libraries/rook-sql/README.md#checked-queries) lists the types and the limits.

### Transactions and snapshots

A write transaction holds its connection until it commits or rolls back, so nothing sneaks in between your statements.

Pass a journal policy when you open a database. `Preserve` keeps whatever journal the file already uses, and uses SQLite's default for a new one. `Wal` and `Delete` ask for a mode outright.

```roc
import sql.SQLite
import sql.Migrate

db = SQLite.open!("catalog.sqlite", Preserve)?
Migrate.apply!(db, migrations)?
```

When several reads need to agree, `SQLite.snapshot!(db, |tx| ...)` starts a transaction whose first read fixes the view, so pass `SQLite.within(tx)` to each query and a concurrent commit can't split your results. (A single SELECT already gets this for free.) For writes, `SQLite.transaction!` takes the writer lock up front. Both commit on success and roll back on error.

## PostgreSQL

You don't need PostgreSQL for the shop walkthrough. If your app already uses PostgreSQL, no other platform or driver is needed: the pool is in the web platform every Rook app uses.

Give each app its own database and point it there with the usual `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` and `PGPASSWORD`. For a remote server, set `PGSSLMODE=verify-full` and `PGSSLROOTCERT` to your CA bundle, and the pool checks the certificate and host name. On loopback, `PGSSLMODE=disable` is fine for development. Each server process opens up to 16 connections; set `ROOK_PG_CONNECTIONS` to change that.

The counter example runs on either database. From a [checkout](setup.md):

```sh
ROOK_BACKEND=postgres zig build rook/counter
```

Want a throwaway database to play with? `zig build rook/demo-postgres` creates one, using the PostgreSQL 16 tools that `mise.toml` pins.

```roc
import rook.Duration
import sql.Postgres

db = Postgres.open(Duration.seconds(5))?
rows : List({ value : I64 })
rows = db.query!("SELECT value FROM counters WHERE name = ${name}")?
```

`Postgres.open(Duration.seconds(5))` gives each one five seconds; pick anything from a millisecond to a minute. The pool connects on first use. Use `query!` for one statement, including writes. PostgreSQL commits it implicitly. Use `db.transaction!([first, second])` to commit a group together. Both calls return typed rows from the last statement. Use `List({})` to ignore fields. Each statement can return up to 1,000 rows and the batch has a 1 MiB result budget.

Each `${value}` in a statement becomes a positional parameter (`$1`, `$2`, ...) and travels apart from the SQL, so values can never change the statement. The compiler also refuses a placeholder inside quotes (`'${value}'`) or a comment, a hand-written `$1`, or a quote left open. Join statements with `first.concat(second)` and each value stays with its placeholder. When the program must build SQL as it runs, `Statement.raw(text, values)` is the escape hatch; feed it only trusted text.

`Database(code)` carries PostgreSQL's five-character SQLSTATE, so `Database("23505")` means a unique constraint fired. `PoolSaturated` says the pool is full. `Committed(UnexpectedOutput)` and `Committed(OutputLimit)` mean the write committed but its result was unusable. `CommitUnknown` means the commit may or may not have landed, because the deadline hit mid-commit or the acknowledgement got lost. Look the operation up by its idempotency key before you retry.

## Schema changes

When both databases speak the same SQL, apply the plan to whichever connection you configured:

```roc
db = Database.open!("blog.sqlite")?
Database.migrate!(db, migrations)?
```

A failure keeps the driver's own error as `SQLite(error)` or `PostgreSQL(error)`. If your SQL differs between backends, call `Migrate.apply!` for SQLite and `Postgres.migrate!` for PostgreSQL.

If two app processes start at the same time, only one applies the pending migrations. Rook checks the history in a read transaction, then takes the write lock, checks again and applies what's pending, recording each version as it goes. On PostgreSQL a database lock lines up competing migrators, and even very large histories apply together under one lock, so a failure rolls them all back. If someone edits or deletes a migration that already ran, start-up stops and tells you.

If a client might retry a write after it commits, see [Handle retries and background work](durability.md).
