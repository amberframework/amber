# Known issues for web apps

These reports were open on December 30, 2026.
Some describe earlier builds.
Check the linked example against your locked version on a copy of your data.

## SQLite and data

- [Grant #761](https://github.com/crimson-knight/grant/issues/761) — On either SQLite engine, a sort, a range, or a greater or less comparison on a decimal or money column with a precision of 19 to 38 digits, for example `'price:decimal{38,10}'` from the help of `amber generate` in Amber CLI 2.0.19 to 2.0.34, uses the wrong order or finds the wrong rows without an error.
  Declare the column with a precision of up to 18 digits, for example `'price:decimal{12,2}'`.
- [Grant #764](https://github.com/crimson-knight/grant/issues/764) — On SQLite, an update by a decimal primary key can change another record whose key has the same digits at another scale: with a scale of 2, 20.00 can reach 0.20.
  Use an `Int64` primary key, which is unaffected.
- [Grant #768](https://github.com/crimson-knight/grant/issues/768) — `insert`, `insert_all` and `upsert` on a model with a decimal primary key store the row and then raise, on SQLite, PostgreSQL and MySQL. On MySQL `insert_all` returns. A second try can write the row twice.
  Call `insert_all` with `returning: [] of Symbol` and read the rows by their key, or use `create!`.
- [Grant #757](https://github.com/crimson-knight/grant/issues/757) — If a nested form submits a new parent and you call `reset_<parent>` before `save`, the record silently loses the parent it had: its foreign key becomes NULL.
  Call `reload` on the record in place of `reset_<parent>`.
- [Grant #758](https://github.com/crimson-knight/grant/issues/758) — Inside a transaction, a new parent is saved through a nested form and then edited by its id. If the transaction rolls back and you save the record again, the parent is stored without the edit.
  After the rollback submit the parent again, then save.
- [Grant #759](https://github.com/crimson-knight/grant/issues/759) — Inside a transaction, a stored owner takes an `update_only: true` child from a nested form. If the transaction that stored the owner rolls back and you save the owner again, it is stored without the child, and its errors hold "Associated record not found for update_only nested attributes".
  After the rollback build a new owner and submit the child to it before the save.
- [Grant #760](https://github.com/crimson-knight/grant/issues/760) — If you submit children through a nested form, call `dup` and save the copy first, the children are stored under the copy and the original saves without them.
  Save the original before you call `dup`.
- [Grant #485](https://github.com/crimson-knight/grant/issues/485) — On either SQLite engine, a schema dump of a table made with raw SQL leaves out UNIQUE or CHECK written on a column, `WITHOUT ROWID`, a generated column and COLLATE in a key. A database loaded from it takes values the original refuses.
  Use the SQL structure dump, which keeps the original text.
- [Grant #384](https://github.com/crimson-knight/grant/issues/384) — Grant’s SQLite engine can report `ok` for a damaged file.
  Run [Grant’s file checks](https://github.com/crimson-knight/grant/blob/v0.32.6/docs/migration/check-and-repair-sqlite-files.md) on a copy with the `sqlite3` program.
- [Grant #713](https://github.com/crimson-knight/grant/issues/713) — On SQLite, `remove_column` can leave a table without its primary key if the column defines the key inline.
  Keep the key column and check the table definition before migrating.
- [Grant #510](https://github.com/crimson-knight/grant/issues/510) — Removing an index and its column in one SQLite `change_table` can fail after both are gone.
  Use `if_exists: true` on `remove_index`.
  Inspect the schema before retrying.
- [Grant #707](https://github.com/crimson-knight/grant/issues/707) — On either SQLite engine, `avg` can give 4,333 instead of 43.33 for scaled `Decimal128` amounts stored as integers.
  Divide `sum` by the number of non-null amounts.
  Handle an empty set separately.
- [Grant #723](https://github.com/crimson-knight/grant/issues/723) — After a rollback, saving the same parent again can silently omit the children from a nested form.
  Rebuild the parent and children from the submitted values.
  Check the saved rows.
- [Grant #721](https://github.com/crimson-knight/grant/issues/721) — Assigning an unsaved parent and then saving it separately can leave the child’s foreign key empty.
  Save the parent first.
  Then assign it to the child.
- [Grant #628](https://github.com/crimson-knight/grant/issues/628) — If a dependent destroy rolls back after an exception, the object can say it was destroyed while the row remains.
  Fetch the row again by its key before deciding whether to retry.
- [Grant #709](https://github.com/crimson-knight/grant/issues/709) — A direct update of an `Int8` or `Int16` can write the row and then raise `TypeCastError`.
  Read the stored value before retrying, especially after an increment.
- [Grant #769](https://github.com/crimson-knight/grant/issues/769) — MySQL keeps every prepared statement until its connection closes, also the ones Grant has dropped. An app whose SQL text keeps changing can reach the server's limit of 16,382, and then each new statement fails with error 1461.
  Set `max_age: 10.minutes` in `establish_connection` and keep `statement_limit` above 0.
- [Grant #766](https://github.com/crimson-knight/grant/issues/766) — `accepts_nested_attributes_for` on an association with a foreign key of two columns does not compile. The error names an internal method such as `records_for_ids`.
  Leave `accepts_nested_attributes_for` off such an association.
- [Grant #724](https://github.com/crimson-knight/grant/issues/724) — A save with validation turned off can show errors from the previous save.
  Leave validation on when showing form errors.
- [Grant #578](https://github.com/crimson-knight/grant/issues/578) — A Grant database file entry can use 25 connections even with `max_pool_size=4` in the URL.
  Set `pool: 4` on the entry itself for a limit of four.

#757 to #760 were measured on both SQLite engines. PostgreSQL and MySQL were not run.

## Rare cases in Grant's own SQLite engine

Two rows apply to every database, #596 and #730.

| Issue | What you would write | What to do instead |
|---|---|---|
| [#596](https://github.com/crimson-knight/grant/issues/596) | Nested `with_connection` on one adapter inside a method with `ensure` | Pass the outer connection through so cleanup runs once. |
| [#448](https://github.com/crimson-knight/grant/issues/448) | Rename `t1` to `t3` while a view uses `t1` as another table’s alias | Drop the view, rename the table and recreate the view. |
| [#450](https://github.com/crimson-knight/grant/issues/450) | Handwritten `DROP COLUMN email` with `'email'` in a table check or partial index condition | Test `remove_column` on a copy and compare every check and index before using the result. |
| [#473](https://github.com/crimson-knight/grant/issues/473) | Handwritten `DROP COLUMN a` when another column’s `CHECK` uses `a` | Revise the check before using `remove_column`, even on an empty table. |
| [#423](https://github.com/crimson-knight/grant/issues/423) | `k IN ('a' COLLATE NOCASE)` with one value | Use `k = 'a' COLLATE NOCASE` to match the intended rows. |
| [#396](https://github.com/crimson-knight/grant/issues/396) | Two `UNIQUE` rules on one column with different collations | Declare one in the table and add the other with `CREATE UNIQUE INDEX`. |
| [#379](https://github.com/crimson-knight/grant/issues/379) | `UPDATE OR REPLACE` that changes a key and replaces another row in the same update | Update one row at a time. |
| [#380](https://github.com/crimson-knight/grant/issues/380) | `INSERT OR REPLACE … SELECT` reading rows its own delete cascade removes | Copy the source rows to a temporary table and insert from there. |
| [#408](https://github.com/crimson-knight/grant/issues/408) | An update reading its own table through a subquery with indexed row selection, a view, a join or `WITH` | Compute the new values in a temporary table first. |
| [#424](https://github.com/crimson-knight/grant/issues/424) | `INDEXED BY` forcing a partial index whose condition the query cannot guarantee | Let the engine choose the index. |
| [#405](https://github.com/crimson-knight/grant/issues/405) | An `INSERT` naming one column twice | Name each column once. |
| [#465](https://github.com/crimson-knight/grant/issues/465) | `DROP TABLE` on a parent whose delete cascades or clears keys on children with triggers | Delete the parent rows first so the triggers run. Then drop the table. |
| [#387](https://github.com/crimson-knight/grant/issues/387) | A text parent key, an untyped child key holding a number and a second `WITHOUT ROWID` child with an integer key | Give the child key the parent’s type. |
| [#389](https://github.com/crimson-knight/grant/issues/389) | `UPDATE OR REPLACE` with recursive triggers on two tables that write to each other | Use a plain `UPDATE` or leave recursive triggers off. |
| [#582](https://github.com/crimson-knight/grant/issues/582) | Opening one database under two hard-link names | Use one path everywhere so writers share locks. |
| [#586](https://github.com/crimson-knight/grant/issues/586) | Restoring over a connection that read the file before another connection changed its page size | Open a fresh connection for the restore. Run `PRAGMA integrity_check` with C SQLite afterward. |
| [#696](https://github.com/crimson-knight/grant/issues/696) | Continuing after a disk-full error in a statement with an unused expression in `EXISTS (SELECT …)` | Send `ROLLBACK`, free space and retry the whole transaction. |
| [#490](https://github.com/crimson-knight/grant/issues/490) | A `DELETE` in a transaction that fails in a trigger while `ON DELETE CASCADE` runs, then `COMMIT` | Send `ROLLBACK` after the error and run the whole transaction again. |
| [#393](https://github.com/crimson-knight/grant/issues/393) | An `INSERT` or `UPDATE` of several rows in a `STRICT` table that fails on a value of the wrong type, then `COMMIT` | Send `ROLLBACK` after the error and run the whole transaction again. |
| [#386](https://github.com/crimson-knight/grant/issues/386) | An `UPDATE` of a row that refers to itself, with `ON UPDATE SET NULL`, a `TEXT` child column and a parent key without a type | Declare the parent key as `TEXT` too. |
| [#730](https://github.com/crimson-knight/grant/issues/730) | `update_counters`, `increment_counter` or `decrement_counter` on a composite key | Use `increment!` or `decrement!` on the record. |

## Web requests

- [Amber #2333](https://github.com/amberframework/amber/issues/2333) — Amber can read a form POST for `_method` before your API handler runs.
  On JSON endpoints, send JSON with `Content-Type: application/json`.
- [Amber #1496](https://github.com/amberframework/amber/issues/1496) — On Linux, JSON and CBOR requests used 1.08 to 1.24 times the CPU of an earlier Amber 2 build (`36bbceac`) in our server tests, against a limit of 1.05. Compare your app’s current build with rc.1 before sizing the server.
- [Amber #2504](https://github.com/amberframework/amber/issues/2504) — HTTPS and mail have no OpenSSL build option in 2.0.0-rc.1, so mail to a server that offers only TLS 1.2 is refused. The option is planned to return in 2.0.0-rc.2.
  Use a mail server that offers TLS 1.3. For HTTPS clients that need TLS 1.2, let a proxy such as Caddy or nginx terminate TLS.
- Text from a form sent in another charset, such as `windows-1251` or `shift_jis`, can be saved garbled.
  Send forms as UTF-8, which browsers do for generated pages.
- A required field in a generated form must be sent, but it may be empty: a form with an empty `name` saves a record with an empty name.
  Add a rule to the model, such as `validates_presence_of :name`.

## Command line

- [Amber #1352](https://github.com/amberframework/amber/issues/1352) — On Linux, specs can fail because the development migration left the test database empty.
  Clear `DATABASE_URL`, `AMBER_DATABASE_URL` and `AMBER_ENV`. Prepare a separate test database and run `AMBER_ENV=test amber database migrate`.
- [CLI #167](https://github.com/amberframework/amber_cli/issues/167) — A new SQLite app can use Grant’s engine even when you have the C library installed.
  For a fresh app using C SQLite, replace `grant/adapter/sqlite/grant_engine` with `grant/adapter/sqlite` in `config/database.cr`.
  This changes the app only. `amber database migrate` still uses the CLI’s own Grant SQLite engine.
  Grant migrations use Micrate SQL and preserve Micrate history.
- [CLI #235](https://github.com/amberframework/amber_cli/issues/235) — Several first builds started at the same time can stop with `Permission denied` or `File exists` while the compiler prepares a helper they share.
  This happens on Linux and, rarely, on a Mac, also with separate compiler caches ([compiler #764](https://github.com/crimson-knight/crystal/issues/764)).
  Run the build that stopped again; it works once the first build has finished.
- `amber-lsp check` stops with `InvalidByteSequenceError` and exit code 1 when a source file contains bytes that are not valid UTF-8.
  Save that file as UTF-8 and run the check again.
- When only `amber watch` is stopped, for example by an editor’s stop button or by `kill`, your app keeps running on port 3000 and answers with the old build.
  Stop `amber watch` with Ctrl-C in its terminal. If the app is still running, find it with `lsof -i :3000` and end that process.
- `amber-lsp check` reads `.cr` files only. A mistake in an `.ecr` view appears when the app is built, for example by `amber watch`.

## Work that leaves your app as it is

- [CLI #237](https://github.com/amberframework/amber_cli/issues/237) — The CLI and the apps it generates are to pin one release set that agrees on Beryl 0.2.14.
  For an existing app, use the versions in the [upgrade guide](upgrade.md).
- [Grant #756](https://github.com/crimson-knight/grant/issues/756) — Grant's own test jobs on GitHub take uneven times. The library is unaffected.

## Compiler

- With compiler 1.22.3-incremental-12, a program that parses Crystal source code on several workers at once can crash.
  Use one worker for parsing. Web apps are unaffected unless they parse Crystal code themselves.

Open issues · [Amber](https://github.com/amberframework/amber/issues?q=is%3Aissue%20is%3Aopen) · [Amber CLI](https://github.com/amberframework/amber_cli/issues?q=is%3Aissue%20is%3Aopen) · [Grant](https://github.com/crimson-knight/grant/issues?q=is%3Aissue%20is%3Aopen) · [Asset Pipeline](https://github.com/amberframework/asset_pipeline/issues?q=is%3Aissue%20is%3Aopen) · [Beryl](https://github.com/amberframework/beryl/issues?q=is%3Aissue%20is%3Aopen) · [Mica](https://github.com/amberframework/mica/issues?q=is%3Aissue%20is%3Aopen)
