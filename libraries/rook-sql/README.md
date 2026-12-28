# Rook SQL

SQLite and PostgreSQL for Rook apps: opening a database, versioned migrations, and statements whose values can never become SQL text.

```roc
db = SQLite.open!("app.sqlite", Wal) ? |_| Fail("cannot open app.sqlite")
Migrate.apply!(db, [
    { version: 1, statements: ["CREATE TABLE notes(id INTEGER PRIMARY KEY, body TEXT NOT NULL)"] },
    { version: 2, statements: Jobs.schema },
]) ? |_| Fail("cannot migrate app.sqlite")

notes : Try(List({ id : I64, body : Str }), _)
notes = SQLite.query("SELECT id,body FROM notes WHERE id > :after").all!(SQLite.pool(db), { after: 0.I64 })
```

## Modules

| Module | What it does |
| --- | --- |
| SQLite | `open!(file, Preserve \| Wal \| Delete)`: a pool whose statements wait up to 5 seconds for another connection's lock. `query(text)` builds a bounded statement (a `SQLite.Query`); run it on `SQLite.pool(db)` or `SQLite.within(tx)`. `transaction!` begins an immediate write and `snapshot!` begins a deferred transaction for consistent reads. |
| Checked | SQLite queries that the compiler checks against your migrations. See [Checked queries](#checked-queries). |
| Migrate | `apply!(db, migrations)`: each `{ version, statements }` runs once, in one transaction, and is recorded in `rook_migrations` with its source. A recorded migration whose statements changed is a `HistoryMismatch`, so the history can only be appended to. |
| Statement | A PostgreSQL statement written as a string literal: each `${value}` becomes a bound parameter (`$1`, `$2`, ...). The compiler refuses a literal with a value in quotes or a comment, a hand-written placeholder, or an open quote. `raw` is for trusted SQL built at run time. |
| Postgres | The native platform's PostgreSQL pool: `open(deadline)`, `query!` for one statement, `transaction!` for a nonempty batch, and `migrate!`, which serializes start-up migrations across servers. |
| Database | Either backend. `open!` chooses it at start-up from `ROOK_BACKEND` (`sqlite`, the default, or `postgres`) and `ROOK_DB`. An app with its own settings calls the pure `config` and then `connect!`, which read no environment. `migrate!` applies one migration plan to whichever is open. |
| Read | One read written for both backends. |
| Cache | Short-lived values in SQLite with an expiry `Instant`. Add `Cache.schema` to your migrations and `sweep!` now and then. |

## Rules

- Application SQL is trusted. Values from a request go in SQLite's named parameters (`:after` above) or in a `Statement`'s `${value}`, never in the SQL text.
- Library schemas (`Jobs.schema`, `Ledger.schema`, `Cache.schema`, `SqliteAuth.schema`) are lists of statements. Give each its own migration version in your app, so the database records when it was added.

## PostgreSQL results

Both calls return a list of records. Match SQL column names to Roc fields with aliases. Use `List({})` to discard fields. A command without a result set returns an empty list. PostgreSQL commits each standalone statement implicitly. An explicit batch returns the last statement's rows and commits only after native validation of all statements.

```roc
inserted : List({ id : I64 })
inserted = db.query!("INSERT INTO notes(body) VALUES (${body}) RETURNING id")?

saved : List({ id : I64 })
saved = db.transaction!([remove_expired, save_returning_id])?
```

The row decoder supports flat records with Str, I64, Bool and F64 fields. Use SQL aliases and cast unsupported types to text. JSON and JSONB columns are text. Extra fields are ignored. Missing or mismatched fields, including SQL NULL for a required field, fail decoding. Select an explicit null flag and a value with COALESCE when distinguishing nulls.

A `Committed(UnexpectedOutput)` or `Committed(OutputLimit)` means the statement committed but the result was unusable. A `CommitUnknown` means the result was interrupted before confirmation. Reconcile writes by idempotency key before retrying. Roc field decoding happens after commit even for an explicit transaction.

## Checked queries

`Checked` runs SQLite queries that `roc check` has read. A query that names a missing table or column, binds or reads a value as the wrong type, or forgets that a value can be NULL is a compile error at the query's string.

```roc
import sql.Checked

tables = Checked.catalog(migrations)

Tables := [].{
    catalog : {} -> Checked.Catalog
    catalog = |_| tables
}

db : Checked(Tables)
db = Checked.on(SQLite.pool(pool))

notes : List({ id : I64, tag : Try(Str, [Null]) })
notes = db.all!("SELECT id, tag FROM notes WHERE id > :after", { after: 0.I64 })?
```

The tables come from the same `migrations` that `Migrate.apply!` runs, so there is no schema file to keep in step. A migration that renames a column stops every query that still uses the old name.

```
It returned this error message:
    column `titel` does not exist in `books` (did you mean `title`?)
```

`all!`, `one!`, `optional!` and `first!` work as they do on `SQLite.Query`. `execute!` runs a statement without result rows. Use `Checked.on(SQLite.within(tx))` in a transaction and `db.with_limits(limits)` to bound the rows, time and bytes that reads use.

| SQLite column | Field of a row or parameter |
| --- | --- |
| INTEGER | `I64` |
| REAL | `F64` |
| TEXT | `Str` |
| BLOB | `Checked.Blob`, with `Checked.Blob.from_bytes` and `to_bytes` |
| Any of them, when it can be NULL | `Try(I64, [Null])`, and so on |

What the check does not cover:

- It reads SELECT, INSERT, UPDATE and DELETE, and the SQLite functions it knows. For other statements, functions such as those an extension adds, and SQL built at run time, use `SQLite.query`.
- It trusts a column's declared type. SQLite can store text in an INTEGER column unless the table is STRICT. A value of another type is an `UnexpectedType` error when the row is read.
- A column declared NUMERIC, DATETIME or with no type, and a value such as `json_extract(...)`, can hold anything. The check accepts any field type and SQLite's answer is checked when the row is read.
- Arithmetic on INTEGER counts as INTEGER. SQLite turns a sum, difference or product too large for 64 bits into a REAL, so reading it as `I64` is an `UnexpectedType` error.
- The check doesn't follow a rename into a view that uses the old name. It asks for a migration that drops the view and creates it again.
- Constraints still fail at run time: a duplicate key, a missing parent row or a CHECK.
- The compiler skips a query in a function that nothing in the app calls. Run `roc check` on the app's `main.roc`. A module checked by itself may pass with a wrong query.
- Parameters are written `:name`. Double quotes are for names; write text in single quotes.

Roc 0.1.0 can crash while checking a call that passes on a record from a function's argument. Build the record in the call: `|db, { author, message }| db.execute!("INSERT ...", { author, message })`. This is item 20 in [Roc bugs](../../docs/roc-bugs.md).

The check runs in the compiler, through a string literal's `from_quote`. The idea of checking SQL there, and of learning a record's fields from its parser, comes from [roc-pg](https://github.com/niclas-ahden/roc-pg), which does it for PostgreSQL.

## Composable SQLite queries

```roc
import sql.SQLite
import "queries/chapter.sql" as chapter_sql : Str

chapter = SQLite.query(chapter_sql).max_rows(50).timeout_ms(1000)

SQLite.snapshot!(db, |tx| {
    conn = SQLite.within(tx)
    rows : List({ number : Str })
    rows = chapter.all!(conn, { id: id })?
    total : I64
    total = SQLite.query("SELECT count(*) FROM chapters WHERE manga_id=:id").one!(conn, { id: id })?
    Ok({ rows, total })
})
```

`all!` materializes bounded rows. `first!` returns the first or `NoRowsReturned`. Use `ORDER BY … LIMIT 1` when you only need one. `one!` rejects zero or multiple rows and supports scalar projections. `optional!` returns `Some(row)` or `None` and rejects duplicates. `execute!` returns `{}` for a statement without results. Use `RETURNING` with `one!` for a value. Query limits apply to reads. Bind a single field as `{ id: id }` because Roc evaluates `{ id }` as a block.

A snapshot keeps related reads on one connection and fixes their view at the first read. SQLite still allows writes inside a deferred transaction. Choose `SQLite.transaction!(db, |tx| ...)` for a write so lock contention surfaces before reading. Both callbacks return `Try(value, Sqlite.QueryError)`, commit on success and roll back on error. Keep external requests outside the callback.

Use `SQLite.transaction_with!` when the callback can reject a write for an application reason. The second argument maps SQLite errors from opening, committing or rolling back the transaction. Map statement errors inside the callback. Returning `Err(SoldOut)` rolls back the whole transaction.

```roc
reserve! : Sqlite.Db, Str => Try({}, [Database(Sqlite.QueryError), SoldOut])
reserve! = |db, sku| SQLite.transaction_with!(db, |e| Database(e), |tx| {
    reserve = SQLite.query("UPDATE stock SET units=units-1 WHERE sku=:sku AND units>0 RETURNING units")
    remaining : [Some(I64), None]
    remaining = reserve.optional!(SQLite.within(tx), { sku: sku }) ? |e| Database(e)
    match remaining {
        Some(_) => Ok({})
        None => Err(SoldOut)
    }
})
```

Use `roc run rook sql check --database dev.sqlite queries/` for read-only preparation against an existing SQLite schema. To use a disposable database, call `Migrate.inspect!(migrations)?` in the app's `config!`, add `"migrate"` to `app.inspect` in `rook.toml` and omit `--database`.
