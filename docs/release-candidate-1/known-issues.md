# Known issues for web apps

These reports were open on December 31, 2026, except those in the part about repaired faults.
Some describe earlier builds.
Check the linked example against your locked version on a copy of your data.

## SQLite and data

- [Grant #800](https://github.com/crimson-knight/grant/issues/800) — An "or" next to another condition can read, change or delete another owner's rows (SQLite, PostgreSQL, MySQL).
  Put the whole "or" into one `and(...)`.
- [Grant #823](https://github.com/crimson-knight/grant/issues/823) — An association with `through:` ignores the scope of the association it goes through. Calls that remove rows, also after `.scope`, can delete rows that the scope leaves out, and no error is raised (SQLite, PostgreSQL, MySQL). `update_all` can change such rows, and calls that read return them, also after `.scope`.
  Look in your models for every `through:`, for example `through: :open_links`. Then find the line that declares `open_links` and check whether it has a scope, `-> { ... }`. That line can also stand in a parent class or in another file. The issue says what to write until the repair.
- [Grant #814](https://github.com/crimson-knight/grant/issues/814) — SQL text in place of the column name inside an `or { }` or `not { }` block, such as `where("state = 'late' OR total", :gt, 5)`, sets the conditions beside it aside. Rows of other owners can come back, and `delete_all` can delete them, without an error (SQLite, PostgreSQL, MySQL).
  Write the whole condition as text in its own parentheses: `where("(state = 'late' OR total > ?)", 5)`. On an association with an `or { }` block in its scope, also replace `all` with a text by a `where` that says the same with a text and a value, such as `where("id > ?", 0)` in the issue. #804 describes that fault of `all`.
- [Grant #817](https://github.com/crimson-knight/grant/issues/817) — On Grant's own SQLite engine: `ALTER TABLE ... DROP COLUMN b` while something else still names `b`: the `CHECK` of another column, a generated column with `"b"` in double quotes, a TEMP trigger, or a trigger on another table that reads `b` through a view with `SELECT *`. The drop succeeds, where SQLite refuses it. After that, one of three things: `INSERT` fails and SQLite cannot open the file; `INSERT` fails and SQLite still opens the file; or a rule or a value changes with no error.
  Take away what names the column first, as described in the issue. Drop the column after that.
- [Grant #818](https://github.com/crimson-knight/grant/issues/818) — On Grant's own SQLite engine: a table, column, index, view or trigger name with a letter outside A to Z, such as `é`, in a file that holds the same name with the other case, `É`: Grant takes both names for one. `DROP TABLE IF EXISTS "é"` removes the table `É` with all its rows, and no error is raised. Reads and writes go to the wrong table.
  Copy the file. Before Grant opens it again, give each such name a new name in the letters A to Z, in the `sqlite3` program, as described in the issue: tables and columns are renamed, and indexes, views and triggers are dropped and made again. Write the new names in your models and migrations.
- [Grant #496](https://github.com/crimson-knight/grant/issues/496) — A table, column, index, view or trigger name with a letter outside A to Z, such as `é`, in a file that holds the same name with the other case, `É`: Grant's own engine takes both for one name. `DROP TABLE IF EXISTS "é"` deletes `É` with all its rows and raises no error. Reads and writes go to the wrong table. `CREATE INDEX` can write a file that C SQLite cannot open.
  Copy the file. Before Grant opens it again, give **each** such name a new name in the letters A to Z, in the `sqlite3` program: first `PRAGMA legacy_alter_table = OFF;`, then `ALTER TABLE ... RENAME` for tables and columns. Drop an index, a view or a trigger with such a name and make it again under a new name. Run `PRAGMA integrity_check;`, and write the new names in your models and migrations. #818 shows the steps. Always writing the same letters helps only when the file holds one of the two names.
- [Grant #825](https://github.com/crimson-knight/grant/issues/825) — A view that spells a table or column name in the other case, with a letter outside A to Z, such as `ÉTÉ` for `été`, works on Grant's own SQLite engine. The C library engine also accepts the `CREATE VIEW`, but cannot read the view.
  Write the letters in the view as in the `CREATE TABLE`. Drop a view that is already there and make it again in the same letters as the table: after the repair, reading such a view will raise an error on Grant's own engine too.
- [Grant #824](https://github.com/crimson-knight/grant/issues/824) — On Grant's own SQLite engine, `'01'` in a column whose declared type is `TEXTıNT`, with the Turkish dotless `ı`, is stored as the number `1`. If the C library engine also uses the file, `WHERE v = '01'` can miss the row, with or without an index on the column. With an index, `PRAGMA integrity_check` can also report a fault after the next insert.
  Declare the column as `TEXT`. The issue leaves open what happens to rows already stored as numbers.
- [Grant #801](https://github.com/crimson-knight/grant/issues/801) — An association with `as:` ignores its scope, so destroying a record can delete rows the scope leaves out (SQLite, PostgreSQL, MySQL).
  Leave the scope and `dependent:` off the association and write both as methods, as the issue shows.
- [Grant #802](https://github.com/crimson-knight/grant/issues/802) — A comment or clause at the end of SQL text in `where` can cancel the condition after it, also in deletions (SQLite, PostgreSQL, MySQL).
  Keep the text of a `where` to the condition itself; every clause has a method of its own.
- [Grant #803](https://github.com/crimson-knight/grant/issues/803) — A note such as `-- why` at the end of a join's `on:` text can remove the conditions after it: reads can then return, and `destroy_all` can delete, the rows of every owner.
  Write the note as a Crystal comment beside the call.
- [Grant #804](https://github.com/crimson-knight/grant/issues/804) — `all` with SQL text on an association can return rows that its scope excludes (SQLite, PostgreSQL, MySQL).
  Start from `.scope` and write the text as query methods. If the scope has an "or", put the whole "or" into one `and(...)`, and put parentheses around SQL text that has its own `OR`. Without the `and(...)`, rows of another owner can come back. An association with `as:` ignores its scope in `.scope` too: leave the scope off and write the condition at the call. With a `through:` association, `.scope` also ignores the scope of the association that `through:` names (#823).
- [Grant #805](https://github.com/crimson-knight/grant/issues/805) — SQL text inside a subquery can change the query around it (SQLite, PostgreSQL, MySQL).
  Give every value as an argument, and let SQL text come only from your program.
- [Grant #806](https://github.com/crimson-knight/grant/issues/806) — On SQLite, a `where` text with `#id`, `@a`, `:x`, `$q$` or a numbered `?2` in front of the owner condition can read, change or delete another owner's rows, when a later condition takes a value and can be true without it, such as `(n = ? OR active)`.
  Write `?` and pass its value.
- [Grant #807](https://github.com/crimson-knight/grant/issues/807) — On SQLite, `insert_all` and the other bulk writes in a tenant block can store rows under another tenant, who then reads them, when the tenant column is a `Grant::Decimal128` with decimal places and up to 18 digits.
  Save the records one by one with `create!` or `save` in the tenant block. The issue shows how to look for rows already stored.
- [Grant #808](https://github.com/crimson-knight/grant/issues/808) — On MySQL, a `BigDecimal` column without `precision:` and `scale:` stores whole numbers: 19.99 becomes 20, without an error.
  Declare both options, for example `precision: 12, scale: 2`, and change an existing column with the `ALTER TABLE` in the issue. Take a backup first, and repeat the column's `NULL` or `NOT NULL`, default and comment, because `MODIFY` drops what you leave out. Decimals already lost do not come back.
- [Grant #809](https://github.com/crimson-knight/grant/issues/809) — On every database, a model with a column named `initialize` stores the text `after_initialize` in that column on `create`, `new` with `save` and `find_or_create_by`. On a loaded record, `save` and `update` return `true` and store nothing, for every column of the record.
  Rename the column in the database and in the model, set the rows that hold `after_initialize` again from a source you trust, and repeat the updates that were lost.
- [Grant #827](https://github.com/crimson-knight/grant/issues/827) — The build stops when an association's scope names a constant of its own model without the model's name, and the app calls `includes`, `preload` or `eager_load` with that association. The compiler refuses it, so no wrong row is read.
  Write the model's name in front of the constant, such as `where(state: Owner::WANTED)`. A class method in a scope needs the model's name too.
- [Grant #815](https://github.com/crimson-knight/grant/issues/815) — `joins`, `left_joins`, `eager_load`, `where.associated` and `where.missing` on an association that has a scope raise "Cannot apply the scope of … it is not registered" in every request of a server started in the main file; specs pass. The call raises and returns no rows. `joins` was tested on SQLite, PostgreSQL and MySQL, the other calls and the request on SQLite.
  Until it is repaired, start the server at the end of `src/<app>.cr` like this: `macro finished`, `Amber::Server.start`, `end`. Run in an Amber app on SQLite, with one process and with workers.
- [Grant #816](https://github.com/crimson-knight/grant/issues/816) — A list or `nil` as a value inside an `or { }` or `not { }` block raises (`or { }` on SQLite, PostgreSQL and MySQL; `not { }` was tested on SQLite). The call raises and returns no rows.
  In place of `or { }`, give `or` a whole query. In place of `not { }`, use `where.not_in` or `where.is_not_null`. If the query has any other condition, put the whole "or" into one `and(...)`, as #800 shows.
- [Grant #810](https://github.com/crimson-knight/grant/issues/810) — On MySQL and PostgreSQL, `find`, `where`, `order`, `pluck`, `update_all` and the `save` of a loaded record end in a syntax error when a column is named with a word the database reserves, such as `decimal` or `groups` on MySQL and `array` or `only` on PostgreSQL. `create` and `insert_all` work.
  Rename the column in the database and in the model.
- [Grant #811](https://github.com/crimson-knight/grant/issues/811) — On SQLite, raw SQL and `Item.all(text, values)` with fewer values than parameters can use the values of an earlier call, also of another request.
  Pass one value for each parameter, `nil` where you mean NULL.
- [Grant #812](https://github.com/crimson-knight/grant/issues/812) — On Grant's SQLite engine, an index key or a generated column that holds "rowid", "oid" or "_rowid_" in double quotes, with no column of that name, gets the row number where SQLite reads a text. A UNIQUE index with it lets duplicates in, SQLite reports rows missing from such an index, and a generated column gives a wrong value.
  Seen with 0.32.6; until the repair, make a backup, write the word in single quotes and make the index or the table again, as the issue shows. For a UNIQUE index, look first at the rows that now share a key and at the tables that refer to them.
- [Grant #826](https://github.com/crimson-knight/grant/issues/826) — On Grant's own SQLite engine, a view or trigger stored in the file reads the `TEMP` table when the same connection has one with the name of the table it reads. The view then gives the wrong rows. The trigger changes the file with the wrong value, leaves a row it should delete, or does not run. No error is raised as long as the `TEMP` table has the columns that are read.
  Give the `TEMP` table a name that no table in the file has. For `Model.migrator.create(temporary: true)`, use a second model with the same columns and its own table name. A value that a trigger has already stored stays in the file after the `TEMP` table is dropped.
- [Grant #813](https://github.com/crimson-knight/grant/issues/813) — On SQLite, a decimal primary key of 19 to 38 digits with decimal places can be stored as its neighbor above 9,007,199,254,740,992, in a table that Grant 0.32.6 or older created, because its key column is an `INTEGER`. `find`, `save` and `delete` can then reach the wrong row.
  Look at the column type and the keys with the two statements in the issue. Stop every program that uses the database and copy the file, together with its `-wal` file if there is one. Then rebuild the table with a TEXT key and run the checks before `COMMIT`, as the issue shows. A key that was already rounded stays rounded: correct it from trusted records.
- [Grant #761](https://github.com/crimson-knight/grant/issues/761) — On either SQLite engine, a sort, a range, or a greater or less comparison on a decimal or money column with a precision of 19 to 38 digits, for example `'price:decimal{38,10}'` from the help of `amber generate` in Amber CLI 2.0.19 to 2.0.34, uses the wrong order or finds the wrong rows without an error.
  Declare a new column with a precision of up to 18 digits, for example `'price:decimal{12,2}'`. In 0.32.6 such a column has faults of its own: filter and write it only in the ways that [the comment on #762](https://github.com/crimson-knight/grant/issues/762#issuecomment-8261635570) lists as safe.
- [Grant #764](https://github.com/crimson-knight/grant/issues/764) — On SQLite, an update or a delete by a decimal primary key can hit another record whose key has the same digits at another scale: with a scale of 2, 20.00 can reach 0.20.
  For a new table use an `Int64` primary key, which is unaffected. In an existing table whose key has decimal places and up to 18 digits, no write is safe in 0.32.6: keep the app from creating, changing or deleting its records, list the wrong keys as [step 6 of the comment on #762](https://github.com/crimson-knight/grant/issues/762#issuecomment-8261635570) shows, and correct them after the repair.
- [Grant #768](https://github.com/crimson-knight/grant/issues/768) — `insert`, `insert_all` and `upsert` on a model with a decimal primary key store the row and then raise, on SQLite, PostgreSQL and MySQL. On MySQL `insert_all` returns. A second try can write the row twice.
  Call `insert_all` with `returning: [] of Symbol` and read the rows by their key, or use `create!`, once you know that the table stores such keys rightly. On SQLite, a key with decimal places and up to 18 digits [has no safe write in 0.32.6](https://github.com/crimson-knight/grant/issues/762#issuecomment-8261635570), and one of 19 to 38 digits can be rounded: check the table as #813 shows. On MySQL, check the column type as step 7 of that comment shows.
- [Grant #757](https://github.com/crimson-knight/grant/issues/757) — If a nested form submits a new parent and you call `reset_<parent>` before `save`, the record silently loses the parent it had: its foreign key becomes NULL.
  Call `reload` on the record in place of `reset_<parent>`.
- [Grant #758](https://github.com/crimson-knight/grant/issues/758) — Inside a transaction, a new parent is saved through a nested form and then edited by its id. If the transaction rolls back and you save the record again, the parent is stored without the edit.
  After the rollback submit the parent again, then save.
- [Grant #759](https://github.com/crimson-knight/grant/issues/759) — Inside a transaction, a stored owner takes an `update_only: true` child from a nested form. If the transaction that stored the owner rolls back and you save the owner again, it is stored without the child, and its errors hold "Associated record not found for update_only nested attributes".
  After the rollback build a new owner and submit the child to it before the save.
- [Grant #760](https://github.com/crimson-knight/grant/issues/760) — If you submit children through a nested form, call `dup` and save the copy first, the children are stored under the copy and the original saves without them.
  Save the original before you call `dup`.
- [Grant #784](https://github.com/crimson-knight/grant/issues/784) — `has_many` and `has_one` with `as:` do not save their children with the owner. `owner.save` returns true, but a changed child keeps its old values, a child marked for destruction stays, and a new owner is stored without the children built or appended to it, with or without `autosave: true`.
  Save the owner first, append the children to the stored owner, and save each changed child itself.
- [Grant #785](https://github.com/crimson-knight/grant/issues/785) — With `belongs_to ..., autosave: true`, a change made through the reader, such as `book.author.name = "new"`, is not stored by `book.save`, which returns true.
  Keep the parent in a variable, change it there and call `save!` on it.
- [Grant #786](https://github.com/crimson-knight/grant/issues/786) — With single table inheritance, a subclass record loaded through its base class loses a change to `nil` or to the column's default. `save` and `update` return true and the database keeps the old value. If such a record moves to another owner, the old owner's counter cache stays too high.
  Call `reload` on the record before you change it, or load it through its own class. `reset_counters` repairs the counts.
- [Grant #787](https://github.com/crimson-knight/grant/issues/787) — For associations with `primary_key:`, nested attributes store the owner's id in the child's foreign key in place of the column you named, so the child belongs to nobody or to another owner. `where(owner: owner)` and `counter_cache:` look for the owner by its id too.
  Append the children to the saved owner in place of nested attributes, and filter by the foreign key column. The issue shows how to repair counts and links already stored.
- [Grant #790](https://github.com/crimson-knight/grant/issues/790) — On `has_many` and `has_one` with `as:`, `dependent: :restrict_with_error` and `dependent: :destroy_async` do nothing. `destroy` returns true, the owner is gone and its children stay, without an error or a job.
  Use `dependent: :restrict` in place of `:restrict_with_error`. In place of `:destroy_async`, destroy the children in a `before_destroy` method, as the issue shows.
- [Grant #788](https://github.com/crimson-knight/grant/issues/788) — With the C library SQLite 3.51.0 or 3.51.1, `where.exists` can return the same row several times when the inner condition has an `OR`. The fault is in SQLite. Grant’s own SQLite engine, PostgreSQL and MySQL return each row once.
  Use SQLite 3.51.2 or newer. `SELECT sqlite_version()` shows which library your app uses. The 3.51.0 that comes with macOS returned the right rows for the statement in the issue.
- [Grant #485](https://github.com/crimson-knight/grant/issues/485) — On either SQLite engine, a schema dump of a table made with raw SQL leaves out UNIQUE or CHECK written on a column, `WITHOUT ROWID`, a generated column and COLLATE in a key. A database loaded from it takes values the original refuses.
  Use the SQL structure dump, which keeps the original text.
- [Grant #384](https://github.com/crimson-knight/grant/issues/384) — Grant’s SQLite engine can report `ok` for a damaged file.
  Run [Grant’s file checks](https://github.com/crimson-knight/grant/blob/v0.32.6/docs/migration/check-and-repair-sqlite-files.md) on a copy with the `sqlite3` program.
- [Grant #713](https://github.com/crimson-knight/grant/issues/713) — On SQLite, `remove_column` can leave a table without its primary key if the column defines the key inline.
  Keep the key column and check the table definition before migrating.
- [Grant #510](https://github.com/crimson-knight/grant/issues/510) — Removing an index and its column in one SQLite `change_table` can fail after both are gone.
  Use `if_exists: true` on `remove_index`.
  Inspect the schema before retrying.
- [Grant #723](https://github.com/crimson-knight/grant/issues/723) — After a rollback, saving the same parent again can silently omit the children from a nested form.
  Rebuild the parent and children from the submitted values.
  Check the saved rows.
- [Grant #721](https://github.com/crimson-knight/grant/issues/721) — Assigning an unsaved parent and then saving it separately can leave the child’s foreign key empty.
  Save the parent first.
  Then assign it to the child.
- [Grant #628](https://github.com/crimson-knight/grant/issues/628) — If a dependent destroy rolls back after an exception, the object can say it was destroyed while the row remains.
  Fetch the row again by its key before deciding whether to retry.
- [Grant #712](https://github.com/crimson-knight/grant/issues/712) — A rolled back transaction can still be stored when a log backend raises at Grant’s `ROLLBACK` line, or when two fibers share one connection from `with_connection`.
  Rescue errors inside your log backend, and let each fiber take its own connection.
- [Grant #769](https://github.com/crimson-knight/grant/issues/769) — MySQL keeps every prepared statement until its connection closes, also the ones Grant has dropped. An app whose SQL text keeps changing can reach the server's limit of 16,382, and then each new statement fails with error 1461.
  Set `max_age: 10.minutes` in `establish_connection` and keep `statement_limit` above 0.
- [Grant #766](https://github.com/crimson-knight/grant/issues/766) — `accepts_nested_attributes_for` on an association with a foreign key of two columns does not compile. The error names an internal method such as `records_for_ids`.
  Leave `accepts_nested_attributes_for` off such an association.
- [Grant #789](https://github.com/crimson-knight/grant/issues/789) — A scope on `has_many` that chains three calls, such as `-> { order(id: :asc).limit(1).offset(1) }`, does not compile. The error points into Grant’s generated code and does not name the scope.
  Give the scope an argument: `->(q : Grant::Query::Builder(Bill)) { q.order(id: :asc).limit(1).offset(1) }`, with the associated model in place of `Bill`.
- [Grant #796](https://github.com/crimson-knight/grant/issues/796) — On `has_many`, also with `through:`, a text condition without a value raises `ArgumentError`, for example `owner.items.where("label IS NOT NULL")`. No row is read or changed.
  Use a condition by column, or a text with a `?` and its value.
- [Grant #792](https://github.com/crimson-knight/grant/issues/792) — On Grant's own SQLite engine, a list of values on an indexed text, number or date column reads the whole table. The rows are right; the time grows with the table.
  A list of ids is not affected.
- [Grant #795](https://github.com/crimson-knight/grant/issues/795) — On Grant's own SQLite engine, four more ways to name several values of an indexed column read the whole table: `=` conditions joined by `OR`, `IN` with a subquery, a list of row values, and a list on the key of a `WITHOUT ROWID` table. The rows are right; the time grows with the table.
  The issue has an example of each.
- Grant's own SQLite engine leaves out some SQL, such as window functions ([Grant #822](https://github.com/crimson-knight/grant/issues/822)), RIGHT and FULL joins, and virtual tables. Such a statement raises an error that names the construct.
  For a running total or a row number on a table with an `INTEGER PRIMARY KEY`, #822 shows a subquery for each. Their speed was not measured.
- [Grant #797](https://github.com/crimson-knight/grant/issues/797) — A scope or class method whose name starts with two underscores can replace a helper of Grant without a clear message.
  Names that start with two underscores belong to Grant; choose another name.
- [Grant #724](https://github.com/crimson-knight/grant/issues/724) — A save with validation turned off can show errors from the previous save.
  Leave validation on when showing form errors.
- [Grant #578](https://github.com/crimson-knight/grant/issues/578) — A Grant database file entry can use 25 connections even with `max_pool_size=4` in the URL.
  Set `pool: 4` on the entry itself for a limit of four.

#757 to #760 were measured on both SQLite engines. PostgreSQL and MySQL were not run.

<!-- repaired:start -->
## Repaired after Grant 0.32.6

These faults are repaired in Grant's repository, and Grant 0.32.6, which rc.1 pins, still has them.
Use the way around until your app has a Grant release with the repair.

- [Grant #707](https://github.com/crimson-knight/grant/issues/707) — On either SQLite engine, `avg` can give 4,333 instead of 43.33 for scaled `Decimal128` amounts stored as integers.
  Divide `sum` by the number of non-null amounts.
  Handle an empty set separately.
- [Grant #709](https://github.com/crimson-knight/grant/issues/709) — A direct update of an `Int8` or `Int16` can write the row and then raise `TypeCastError`.
  Read the stored value before retrying, especially after an increment.
- [Grant #685](https://github.com/crimson-knight/grant/issues/685) — On SQLite, `update_counters`, or `update_all` with a sum in SQL, on a decimal column can store 10.299999999999999 for 10.30, which `where(price: 10.30)` misses. `increment!` and `decrement!` raise `TypeCastError`.
  Add in Crystal and save the record: `item.price += BigDecimal.new("0.2")`, then `item.save!`.
- [Grant #762](https://github.com/crimson-knight/grant/issues/762) — `insert`, `insert_all` and their `!` forms store a `Grant::Money` value without its currency. `update_all`, `upsert`, `upsert_all`, `update_column`, `update_columns` and `import` with `update_on_duplicate` write the amount and keep the old currency. `update_counters` adds an amount in another currency. On SQLite, calls that name a price can also store the wrong amount, or find, change or delete another row, when the `Grant::Decimal128` or `Grant::Money` column has decimal places and up to 18 digits. With two decimals, `Product.where(price: 10).delete_all` deletes the product that costs 0.10.
  Filter a price on its own table, by its plain column name, with a value of the column's own type and with two conditions in place of a range. For a joined table, find the ids that way first, then join by id: a filter on a joined table's price, or on a name such as `"products.price"`, can find the wrong rows with every type. Store a price by giving `create!` or `update!` such a value, on a record whose primary key is not a price.
  [Find and correct wrong prices](https://github.com/crimson-knight/grant/issues/762#issuecomment-8261635570).
- [Grant #681](https://github.com/crimson-knight/grant/issues/681) — On PostgreSQL, `min`, `max`, `pluck`, `pick` and `group` on a decimal column raise `DB::ColumnTypeMismatchError`.
  Read the records, for example `Product.all.map(&.price)`, or use `sum`, `avg` and `order`, which work.
- [Grant #702](https://github.com/crimson-knight/grant/issues/702) — `increment` or `decrement` on an empty `Int64` or `Float64` column raises, although the documentation says it counts from 0.
  Give the column the value 0 first.
- [Grant #700](https://github.com/crimson-knight/grant/issues/700) — A record takes nested attributes for two associations, and one of them reports an error. Each later save stores the new records of the other association again.
  Load the record again from the database before the next save.
- [Grant #649](https://github.com/crimson-knight/grant/issues/649) — A model that takes nested attributes for a `belongs_to` parent and calls `enable_nested_saves` stores a new parent twice.
  Leave `enable_nested_saves` out of that model. The parent is then stored once.
- [Grant #698](https://github.com/crimson-knight/grant/issues/698) — A new parent and a new child that hold each other end the program with a stack overflow on save, when the child’s `belongs_to` has `autosave: true` or takes nested attributes.
  Save the parent before you add the child, or set `validate: false` on the parent’s `has_many`.
- [Grant #591](https://github.com/crimson-knight/grant/issues/591) — On PostgreSQL and MySQL, a save inside the raw connection’s own `transaction` stays stored although the block fails.
  Open transactions with the model, as in `User.transaction do`, and leave `raw.transaction` out of `with_connection` blocks.
- [Grant #431](https://github.com/crimson-knight/grant/issues/431) — On PostgreSQL, a bound `Array(Time)` is stored without the fractions of its seconds.
  Bind each time as a parameter of its own, which keeps them.
- [Grant #432](https://github.com/crimson-knight/grant/issues/432) — On PostgreSQL, a `NUMERIC` with more than 32,767 groups of four digits reads as empty, and `to_f64` of one with many digits can give `NaN`.
  Select such a number as text, for example `amount::text`.
- [Grant #501](https://github.com/crimson-knight/grant/issues/501) — In a SQLite migration without a transaction, `drop_table` deletes the rows of other tables that refer to the table with `ON DELETE CASCADE`, and clears references with `ON DELETE SET NULL`.
  Run `PRAGMA foreign_keys = OFF` before the change and `PRAGMA foreign_keys = ON` after it, or leave `disable_ddl_transaction!` out.
- [Grant #475](https://github.com/crimson-knight/grant/issues/475) — On SQLite, `remove_column :t, :email` also removes each check and index that holds the word `email` only as a text, such as `CHECK(channel IN ('email', 'sms'))`.
  Compare the table’s checks and indexes before and after the migration, and add the missing ones again.
- [Grant #457](https://github.com/crimson-knight/grant/issues/457) — On SQLite, `rename_index` and the schema dump leave `COLLATE NOCASE` out of an index. A unique index then takes values that differ only in case.
  Drop and create the index with its full SQL text inside a transaction, and use the SQL structure dump.
- [Grant #477](https://github.com/crimson-knight/grant/issues/477) — On SQLite, the schema dump leaves out a column’s `COLLATE NOCASE`, so a unique index on it in a loaded database takes values that differ only in case.
  Use the SQL structure dump, which keeps the original text.
- [Grant #476](https://github.com/crimson-knight/grant/issues/476) — On SQLite, `rename_index`, `rename_table` and `rename_column` make an index again without its `DESC`. When a column’s name needs quotes, the index can be gone after an error.
  Drop and create such an index with its full SQL text inside a transaction.
- [Grant #519](https://github.com/crimson-knight/grant/issues/519) — On SQLite, `rename_column` reads a text in double quotes in an index’s condition as the column when it equals the new name. The index then covers other rows.
  Write texts in single quotes: `WHERE kind <> 'mail'`.
- [Grant #526](https://github.com/crimson-knight/grant/issues/526) — On SQLite, a change that rebuilds a table loses the data of one of two columns whose names differ only in the case of a letter outside A to Z, such as `é` and `É`.
  Rename one of the two columns with `ALTER TABLE … RENAME COLUMN` first.
- [Grant #405](https://github.com/crimson-knight/grant/issues/405) — On Grant’s SQLite engine, an `INSERT` that names one column twice stores the last value.
  Name each column once.
- [Grant #387](https://github.com/crimson-knight/grant/issues/387) — On Grant’s SQLite engine, `ON DELETE SET NULL` and `CASCADE` skip a child row whose untyped key holds a number under a text parent key, when a second child table `WITHOUT ROWID` has an integer key.
  Give the child key the parent’s type.
- [Grant #389](https://github.com/crimson-knight/grant/issues/389) — On Grant’s SQLite engine, `UPDATE OR REPLACE` with recursive triggers on two tables that write to each other can store rows that a `UNIQUE` rule forbids.
  Use a plain `UPDATE` or leave recursive triggers off.
- [Grant #586](https://github.com/crimson-knight/grant/issues/586) — On Grant’s SQLite engine, a restore can write a damaged file over a connection that read the database before another connection changed its page size. The backup stays whole.
  Open a fresh connection for the restore. Run `PRAGMA integrity_check` with C SQLite afterward.
- [Grant #730](https://github.com/crimson-knight/grant/issues/730) — `update_counters`, `increment_counter` and `decrement_counter` refuse a model with a composite key.
  Use `increment!` or `decrement!` on the record.
- [Grant #779](https://github.com/crimson-knight/grant/issues/779) — On Grant’s SQLite engine, `remove_timestamps`, or a handwritten `DROP COLUMN` of the last column, can cut off the end of the column before it without an error. It happens when the table’s `CREATE TABLE` text holds a character that is not ASCII, such as `DEFAULT 'José'`. A `TEXT` column can then turn `'01234'` into 1234.
  Use `remove_columns :people, :created_at, :updated_at` or `remove_column`. If you ran one of the two statements, follow the steps in the issue to find and mend the damage.

<!-- repaired:end -->

## Rare cases in Grant's own SQLite engine

One row applies to every database, #596.

| Issue | What you would write | What to do instead |
|---|---|---|
| [#596](https://github.com/crimson-knight/grant/issues/596) | Nested `with_connection` on one adapter inside a method with `ensure` | Pass the outer connection through so cleanup runs once. |
| [#448](https://github.com/crimson-knight/grant/issues/448) | Rename `t1` to `t3` while a view uses `t1` as another table’s alias | First list the views: `SELECT name, sql FROM sqlite_master WHERE type = 'view'`. **If two names differ only in the case of a letter such as é (`é` and `É`), run the change in the `sqlite3` shell:** there, drop the view, rename the table and recreate the view under a name that differs from every other view in more than the case of a letter. Grant's own engine drops both views. If no two names are that close, drop the view, rename the table and recreate the view as before. |
| [#450](https://github.com/crimson-knight/grant/issues/450) | Handwritten `DROP COLUMN email` with `'email'` in a table check or partial index condition | **Take the check or the index away, drop the column, and make it again.** Index: `DROP INDEX`, `DROP COLUMN`, `CREATE INDEX`. Check: `remove_check_constraint`, `DROP COLUMN`, `add_check_constraint`. Or run the `DROP COLUMN` in the `sqlite3` program, which keeps both. `remove_column` removes the check and the index without an error, on both SQLite engines. |
| [#473](https://github.com/crimson-knight/grant/issues/473) | Handwritten `DROP COLUMN a` when another column’s `CHECK` uses `a` | Revise the check before using `remove_column`. On an empty table `remove_column` raises no error, and then every `INSERT` fails. |
| [#423](https://github.com/crimson-knight/grant/issues/423) | `k IN ('a' COLLATE NOCASE)` with one value | Use `k = 'a' COLLATE NOCASE` to match the intended rows. |
| [#396](https://github.com/crimson-knight/grant/issues/396) | Two `UNIQUE` rules on one column with different collations | Declare one in the table and add the other with `CREATE UNIQUE INDEX`. |
| [#379](https://github.com/crimson-knight/grant/issues/379) | `UPDATE OR REPLACE` that changes a key and replaces another row in the same update | Update one row at a time. |
| [#380](https://github.com/crimson-knight/grant/issues/380) | `INSERT OR REPLACE … SELECT` reading rows its own delete cascade removes | Copy the source rows to a temporary table and insert from there. |
| [#408](https://github.com/crimson-knight/grant/issues/408) | An update reading its own table through a subquery with indexed row selection, a view, a join or `WITH` | Compute the new values in a temporary table first. |
| [#424](https://github.com/crimson-knight/grant/issues/424) | `INDEXED BY` forcing a partial index whose condition the query cannot guarantee | Let the engine choose the index. |
| [#465](https://github.com/crimson-knight/grant/issues/465) | `DROP TABLE` on a parent whose delete cascades or clears keys on children with triggers | Delete the parent rows first so the triggers run. Then drop the table. |
| [#582](https://github.com/crimson-knight/grant/issues/582) | Opening one database under two hard-link names | Use one path everywhere so writers share locks. |
| [#696](https://github.com/crimson-knight/grant/issues/696) | Continuing after a disk-full error in a statement with an unused expression in `EXISTS (SELECT …)` | Send `ROLLBACK`, free space and retry the whole transaction. |
| [#490](https://github.com/crimson-knight/grant/issues/490) | A `DELETE` in a transaction that fails in a trigger while `ON DELETE CASCADE` runs, then `COMMIT` | Send `ROLLBACK` after the error and run the whole transaction again. |
| [#393](https://github.com/crimson-knight/grant/issues/393) | An `INSERT` or `UPDATE` of several rows in a `STRICT` table that fails on a value of the wrong type, then `COMMIT` | Send `ROLLBACK` after the error and run the whole transaction again. |
| [#386](https://github.com/crimson-knight/grant/issues/386) | An `UPDATE` of a row that refers to itself, with `ON UPDATE SET NULL`, a `TEXT` child column and a parent key without a type | Declare the parent key as `TEXT` too. |

## File uploads with Gemma

- [Gemma #23](https://github.com/crimson-knight/gemma/issues/23) — On MySQL, a schema change inside a save's callback, followed by a deadlock in the same transaction, can delete a file whose record is stored. We found this by reading the code and have not run it.
  Run schema changes in a migration of their own.
- [Gemma #24](https://github.com/crimson-knight/gemma/issues/24) — In an app with two databases, a replaced file can stay in storage as an extra one when a save on one database runs inside a transaction on the other and that transaction rolls back. Nothing is lost.
  No way around is known.
- [Gemma #18](https://github.com/crimson-knight/gemma/issues/18) — Gemma's S3 storage does not accept temporary AWS session tokens yet, and has no setting for the lowest TLS version.
  Use an access key without a session token.
- [Gemma #15](https://github.com/crimson-knight/gemma/issues/15) — What remains when an app stops partway through an upload is not tested yet. Saves that fail or roll back inside a running app are tested.

## Web requests

- [Amber #2523](https://github.com/amberframework/amber/issues/2523) — A schema field can read a header, a cookie or the query under another name, such as `source_name: "X-Role"`. When the request body has a key `X-Role`, `params["X-Role"]` and the validated data return the body's value, with or without the header. If your app trusts that name for an access check, a person can send any value.
  In an action whose request schema passed validation, read the field by its own name: `params["role"]?` or `validated_as(YourSchema).role`. The issue says what to do in a pipe, after validation fails and before 2.0.0-beta.19.
- [Amber #2522](https://github.com/amberframework/amber/issues/2522) — A field in a schema read with `nested :profile, ProfileSchema` takes its value from the body's `profile` object, even when it declares a header or another source. Its `source_name` is not read either.
  Declare a field that reads a header, a cookie, the query or the route directly in the request schema, and read it by its own name in the validated data.
- [Amber #2519](https://github.com/amberframework/amber/issues/2519) — On Windows, an app on Amber 2.0.0-beta.7 to 2.0.0-rc.1 cannot take a file from a form: reading a `multipart/form-data` form that carries a file raises an error. By the code, such a form without a chosen file fails too. Forms sent as `application/x-www-form-urlencoded` work.
  Run an app that accepts files on Linux or macOS until the repair.
- [Amber #2515](https://github.com/amberframework/amber/issues/2515) — An app with the nested `server:` settings, as `amber new` writes them, is not affected. An app with the older flat settings file, or without a settings file in development, ignores `AMBER_SERVER_SSL_KEY_FILE` and `AMBER_SERVER_SSL_CERT_FILE`. It serves plain HTTP without a warning, and its startup line shows `http://`.
  Move the file to the nested `server:` format, or set `ssl_key_file` and `ssl_cert_file` in the flat file. Then check that the startup line shows `https://`.
- [Beryl #305](https://github.com/amberframework/beryl/issues/305) — An app that serves HTTPS itself starts with a private key that does not belong to its certificate, and then every HTTPS connection fails. The log says nothing about it.
  Check the pair before you start. This prints nothing when they belong together: `diff <(openssl x509 -in cert.pem -noout -pubkey) <(openssl pkey -in key.pem -pubout)`.
- [Amber #2333](https://github.com/amberframework/amber/issues/2333) — Amber can read a form POST for `_method` before your API handler runs.
  On JSON endpoints, send JSON with `Content-Type: application/json`.
- [Amber #1496](https://github.com/amberframework/amber/issues/1496) — On Linux, JSON and CBOR requests used 1.08 to 1.24 times the CPU of an earlier Amber 2 build (`36bbceac`) in our server tests, against a limit of 1.05. rc.1 also has four later changes that reduce this work, not yet measured on a server. Compare your app’s current build with rc.1 before sizing the server.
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
- [CLI #262](https://github.com/amberframework/amber_cli/issues/262) — `amber encrypt ENVIRONMENT` writes the older encrypted copy over a settings file you edited. Your edits are lost, and the command reports success.
  If `config/environments/ENVIRONMENT.yml` exists beside `.ENVIRONMENT.enc`, copy it to another place before you run `amber encrypt`.
  Run the command without `--noedit`, and put your edits back in when the editor opens.
- `amber-lsp check` stops with `InvalidByteSequenceError` and exit code 1 when a source file contains bytes that are not valid UTF-8.
  Save that file as UTF-8 and run the check again.
- When only `amber watch` is stopped, for example by an editor’s stop button or by `kill`, your app keeps running on port 3000 and answers with the old build.
  Stop `amber watch` with Ctrl-C in its terminal. If the app is still running, find it with `lsof -i :3000` and end that process.
- `amber-lsp check` reads `.cr` files only. A mistake in an `.ecr` view appears when the app is built, for example by `amber watch`.

## Work that leaves your app as it is

- [CLI #237](https://github.com/amberframework/amber_cli/issues/237) — The CLI and the apps it generates are to pin one release set that agrees on Beryl 0.2.14.
  For an existing app, use the versions in the [upgrade guide](upgrade.md).
- [Amber #2520](https://github.com/amberframework/amber/issues/2520) — Run in a terminal, 178 examples of Amber's own specs fail, because the log lines they compare are colored. An app's specs that compare the text of Amber's log lines can fail the same way.
  For Amber's specs, run `NO_COLOR=1 crystal spec`.
- [Amber #2514](https://github.com/amberframework/amber/issues/2514) — One of Amber's own HTTP/2 specs sometimes never ends. Its test helper mixes up two connections; the client and the server are not at fault.
- [Amber #2516](https://github.com/amberframework/amber/issues/2516) — One of Amber's own TLS examples has a name that promises a check when the settings load. That check runs when the server starts.
- [Amber #2521](https://github.com/amberframework/amber/issues/2521) — Two checks of Amber's release documents cover less than their words say.
- [Grant #756](https://github.com/crimson-knight/grant/issues/756) — Grant's own test jobs on GitHub take uneven times. The library is unaffected.

## Compiler

- With compiler 1.22.3-incremental-12, a program that parses Crystal source code on several workers at once can crash.
  Use one worker for parsing. Web apps are unaffected unless they parse Crystal code themselves.

## Every other open issue

These are the other open issues of milestone 2.0.0: faults, tasks and plans. Their titles are copied from GitHub.
The database comes from the title or a label, and `all` means that neither names one.

<!-- open-issues:start -->
| Issue | Title | Database |
| --- | --- | --- |
| [amberframework/amber#1530](https://github.com/amberframework/amber/issues/1530) | AC12 follow-ups: safety-fix CPU cost, slots and collector pacing, call lock refinements | all |
| [amberframework/amber#1541](https://github.com/amberframework/amber/issues/1541) | Profile the HTTP/1.1 deadline layer's cost | all |
| [amberframework/amber#1940](https://github.com/amberframework/amber/issues/1940) | Contributor process: define which lines count as commands | all |
| [amberframework/amber#1941](https://github.com/amberframework/amber/issues/1941) | Contributor process: recheck linked PRs after ownership changes | all |
| [amberframework/amber#2263](https://github.com/amberframework/amber/issues/2263) | CI: compile each guide's client code against its pinned client shard | all |
| [amberframework/amber#2272](https://github.com/amberframework/amber/issues/2272) | CI: decide whether a declaration outside a type's region counts as reaching the type in the floor reach check | all |
| [amberframework/amber#2298](https://github.com/amberframework/amber/issues/2298) | HTTP/1: Retire parser workarounds for Crystal 1.20 and 1.21 | all |
| [amberframework/amber#2338](https://github.com/amberframework/amber/issues/2338) | Contributing: triage the v2-dev amber-lsp lint baseline | all |
| [amberframework/amber#2339](https://github.com/amberframework/amber/issues/2339) | Tooling: build the pinned Ameba CLI with crystal-alpha | all |
| [amberframework/amber#2352](https://github.com/amberframework/amber/issues/2352) | HTTP/2: group the shutdown specs by the drain deadline | all |
| [amberframework/amber#2511](https://github.com/amberframework/amber/issues/2511) | OpenAPI lists a field without a source only under the request body | all |
| [amberframework/amber_cli#106](https://github.com/amberframework/amber_cli/issues/106) | amber-lsp: lint rules for logic traps (unbounded collections, whole-list searches, boundary-test expectations) | all |
| [amberframework/amber_cli#144](https://github.com/amberframework/amber_cli/issues/144) | Let pinned&#95;releases.yml own crystal-db, crystal-pg and crystal-sqlite3 | SQLite |
| [amberframework/amber_cli#153](https://github.com/amberframework/amber_cli/issues/153) | amber-lsp lookup: index a Crystal checkout in one docs run, against its own standard library | all |
| [amberframework/amber_cli#159](https://github.com/amberframework/amber_cli/issues/159) | Spec: assert exact content preservation in existing-channel generate boundary spec | all |
| [amberframework/amber_cli#180](https://github.com/amberframework/amber_cli/issues/180) | amber-lsp: hook specs on stderr, one docs sentence, and the rule-pack warning's stream | all |
| [amberframework/amber_cli#258](https://github.com/amberframework/amber_cli/issues/258) | &#96;amber database&#96; outside an app ends in a stack overflow after 27 seconds | all |
| [amberframework/amber_cli#259](https://github.com/amberframework/amber_cli/issues/259) | Generators accept an unknown column type, and write files outside an app | all |
| [amberframework/amber_cli#260](https://github.com/amberframework/amber_cli/issues/260) | &#96;amber routes --check&#96; prints double slashes and warns about a new scaffold's own routes | all |
| [amberframework/amber_cli#263](https://github.com/amberframework/amber_cli/issues/263) | &#96;amber generate&#96; run twice adds a second &#96;create&#95;&#96; migration and reports success | all |
| [amberframework/amber_cli#265](https://github.com/amberframework/amber_cli/issues/265) | Three stops of amber new have no example that notices their loss | all |
| [amberframework/amber_cli#266](https://github.com/amberframework/amber_cli/issues/266) | &#96;amber mcp serve&#96; holds all of Amber's guides and works without a connection | all |
| [crimson-knight/grant#37](https://github.com/crimson-knight/grant/issues/37) | Column macro should default to non-nil types with required defaults | all |
| [crimson-knight/grant#184](https://github.com/crimson-knight/grant/issues/184) | HealthMonitor#start: the timer fiber can land on the main thread under -Dpreview&#95;mt, and CI has no -Dpreview&#95;mt job | all |
| [crimson-knight/grant#229](https://github.com/crimson-knight/grant/issues/229) | SQLite engine: freelist leaf bytes under cache spills, and statements C journals because another statement reads (#160 leftovers) | SQLite |
| [crimson-knight/grant#239](https://github.com/crimson-knight/grant/issues/239) | Enforce measured compile and runtime performance budgets in Grant CI | all |
| [crimson-knight/grant#245](https://github.com/crimson-knight/grant/issues/245) | SQLite engine: VACUUM after PRAGMA page&#95;size keeps the old page size; C rebuilds the file at the new size | SQLite |
| [crimson-knight/grant#258](https://github.com/crimson-knight/grant/issues/258) | Migration parity spec fails when CURRENT&#95;TIMESTAMP defaults cross a second boundary | all |
| [crimson-knight/grant#261](https://github.com/crimson-knight/grant/issues/261) | SQLite engine: VACUUM INTO writes a file whose bytes differ from C's | SQLite |
| [crimson-knight/grant#262](https://github.com/crimson-knight/grant/issues/262) | SQLite engine: a session that only works in an attached database writes a 4 KB main.db; C leaves it empty | SQLite |
| [crimson-knight/grant#263](https://github.com/crimson-knight/grant/issues/263) | SQLite engine: table-valued pragma&#95;&#42;() functions accept arguments C refuses (pragma&#95;max&#95;page&#95;count(20) and others) | SQLite |
| [crimson-knight/grant#269](https://github.com/crimson-knight/grant/issues/269) | SQLite engine: a PRAGMA value in brackets or backticks keeps its quotes, so the setting is not applied; C dequotes it | SQLite |
| [crimson-knight/grant#271](https://github.com/crimson-knight/grant/issues/271) | SQLite engine: prepare-time schema errors, TEMP views, wal&#95;checkpoint and schema&#95;version = N differ from C (query&#95;only review follow-ups) | SQLite |
| [crimson-knight/grant#276](https://github.com/crimson-knight/grant/issues/276) | SQLite engine: schema read after case&#95;sensitive&#95;like, LIKE/GLOB index row order, MATCH, temp index message and pragma&#95;list differ from C (#247 review follow-ups) | SQLite |
| [crimson-knight/grant#277](https://github.com/crimson-knight/grant/issues/277) | SQLite engine: choose C's index plan for LIKE prefix patterns under case&#95;sensitive&#95;like | SQLite |
| [crimson-knight/grant#284](https://github.com/crimson-knight/grant/issues/284) | Specs and scripts: check Grant's files with the pinned 3.51.0 sqlite3 shell, not /usr/bin/sqlite3 (follow-up to #280) | SQLite |
| [crimson-knight/grant#285](https://github.com/crimson-knight/grant/issues/285) | SQLite engine: integrity&#95;check message order, row numbers, attached databases and collation, and REINDEX order with REPLACE indexes differ from C (#247 review follow-ups) | SQLite |
| [crimson-knight/grant#287](https://github.com/crimson-knight/grant/issues/287) | SQLite engine: PRAGMA cache&#95;size without a schema sets every attached database; C 3.51.0 sets only main | SQLite |
| [crimson-knight/grant#288](https://github.com/crimson-knight/grant/issues/288) | Specs: every SQLite engine spec build warns "ignoring duplicate libraries: '-lsqlite3'" | SQLite |
| [crimson-knight/grant#289](https://github.com/crimson-knight/grant/issues/289) | SQLite engine: keep cache&#95;size and cache&#95;spill in Int32, as C 3.51.0 does (follow-up to #286) | SQLite |
| [crimson-knight/grant#292](https://github.com/crimson-knight/grant/issues/292) | SQLite engine: wal-index lock calls take slots outside 0..7 | SQLite |
| [crimson-knight/grant#293](https://github.com/crimson-knight/grant/issues/293) | SQLite engine: PageTable finds an entry for page 0, so Pager#read&#95;page(0) returns an empty page | SQLite |
| [crimson-knight/grant#294](https://github.com/crimson-knight/grant/issues/294) | SQLite engine refuses a hex literal whose leading zeros pass 16 digits | SQLite |
| [crimson-knight/grant#295](https://github.com/crimson-knight/grant/issues/295) | SQLite engine's randomblob() clamps a size past the length limit instead of refusing it | SQLite |
| [crimson-knight/grant#296](https://github.com/crimson-knight/grant/issues/296) | SQLite engine reads PRAGMA synchronous values outside 0-3 and some words unlike C | SQLite |
| [crimson-knight/grant#297](https://github.com/crimson-knight/grant/issues/297) | SQLite engine's PRAGMA wal&#95;autocheckpoint returns negative, oversized and word values unlike C | SQLite |
| [crimson-knight/grant#298](https://github.com/crimson-knight/grant/issues/298) | Inventory every public input limit in docs/limits.md and prove each with boundary specs | all |
| [crimson-knight/grant#312](https://github.com/crimson-knight/grant/issues/312) | Pager.cache&#95;page&#95;count overflows Int64 for sizes below -(Int64::MAX // 1024) | all |
| [crimson-knight/grant#314](https://github.com/crimson-knight/grant/issues/314) | RollbackJournal.play&#95;back raises OverflowError for a header page size of 0x80000000 or more | all |
| [crimson-knight/grant#336](https://github.com/crimson-knight/grant/issues/336) | migration&#95;parity&#95;spec.cr:206 fails when C SQLite and the engine stamp times across a second boundary | SQLite |
| [crimson-knight/grant#339](https://github.com/crimson-knight/grant/issues/339) | Symbol conversion reports a required integer target as nilable | all |
| [crimson-knight/grant#346](https://github.com/crimson-knight/grant/issues/346) | Choose the release base and reconcile the SQLite and chunking upgrade notes before tagging | SQLite |
| [crimson-knight/grant#348](https://github.com/crimson-knight/grant/issues/348) | The migration corpus probe fails when CURRENT&#95;TIMESTAMP crosses a second between C and the engine | all |
| [crimson-knight/grant#355](https://github.com/crimson-knight/grant/issues/355) | SQLite engine: six foreign key results, errors and counts that differ from C 3.51.0 | SQLite |
| [crimson-knight/grant#356](https://github.com/crimson-knight/grant/issues/356) | SQLite engine: CREATE VIEW aux.v creates the view in main, not in the attached database | SQLite |
| [crimson-knight/grant#357](https://github.com/crimson-knight/grant/issues/357) | SQLite engine: user&#95;version, application&#95;id, schema&#95;version, freelist&#95;count and journal&#95;mode choose the wrong database | SQLite |
| [crimson-knight/grant#358](https://github.com/crimson-knight/grant/issues/358) | SQLite engine: cache&#95;spill=-N is capped at a billion pages, temp ignores main's page size, and page&#95;size applies inside a transaction | SQLite |
| [crimson-knight/grant#359](https://github.com/crimson-knight/grant/issues/359) | SQLite engine: ALTER TABLE with a temp database open, and VACUUM on an empty database, differ from C | SQLite |
| [crimson-knight/grant#360](https://github.com/crimson-knight/grant/issues/360) | SQLite engine: the hidden arg and schema columns of pragma&#95;&#42;() functions cannot be named in SQL | SQLite |
| [crimson-knight/grant#366](https://github.com/crimson-knight/grant/issues/366) | SQLite engine: DELETE through an index, and REPLACE conflicts, delete index entries in another order than C (#341 review follow-up) | SQLite |
| [crimson-knight/grant#367](https://github.com/crimson-knight/grant/issues/367) | SQLite engine: DELETE without WHERE in a trigger body deletes row by row; C clears the tree (#341 review follow-up) | SQLite |
| [crimson-knight/grant#368](https://github.com/crimson-knight/grant/issues/368) | SQLite engine: DROP after ANALYZE leaves other bytes in sqlite&#95;stat1 than C (#341 review follow-up) | SQLite |
| [crimson-knight/grant#369](https://github.com/crimson-knight/grant/issues/369) | SQLite engine: writes to WITHOUT ROWID tables scan in primary key order where C scans a narrower index | SQLite |
| [crimson-knight/grant#370](https://github.com/crimson-knight/grant/issues/370) | CI: the line coverage check takes about two hours per pull request | all |
| [crimson-knight/grant#371](https://github.com/crimson-knight/grant/issues/371) | Run SQLite's own public tests against the engine, with a comparison that sees every row | SQLite |
| [crimson-knight/grant#372](https://github.com/crimson-knight/grant/issues/372) | SQLite engine: UPDATE OR IGNORE and UPDATE OR FAIL keep other rows than C on a table with a UNIQUE ON CONFLICT REPLACE column | SQLite |
| [crimson-knight/grant#374](https://github.com/crimson-knight/grant/issues/374) | SQLite engine: a paused SELECT that sorts, groups, compounds or ends on a rowid list differs from C after a write (#341 follow-up) | SQLite |
| [crimson-knight/grant#376](https://github.com/crimson-knight/grant/issues/376) | SQLite engine: total&#95;changes() counts the rows of a cascade whose statement then failed | SQLite |
| [crimson-knight/grant#382](https://github.com/crimson-knight/grant/issues/382) | Named difference from C SQLite 3.51.0: the uniqueness recheck after REPLACE compares the real row and refuses duplicates C stores | SQLite |
| [crimson-knight/grant#388](https://github.com/crimson-knight/grant/issues/388) | SQLite engine: PRAGMA ignore&#95;check&#95;constraints does nothing; CHECKs still run and still count in the statement journal rule | SQLite |
| [crimson-knight/grant#394](https://github.com/crimson-knight/grant/issues/394) | SQLite engine: a SELECT outside a transaction leaves PRAGMA defer&#95;foreign&#95;keys on; C turns it off | SQLite |
| [crimson-knight/grant#395](https://github.com/crimson-knight/grant/issues/395) | SQLite engine: ON CONFLICT(rowid) is refused as an upsert target | SQLite |
| [crimson-knight/grant#397](https://github.com/crimson-knight/grant/issues/397) | SQLite engine: PRAGMA index&#95;list reports origin pk for a UNIQUE constraint on an INTEGER PRIMARY KEY; C reports u | SQLite |
| [crimson-knight/grant#399](https://github.com/crimson-knight/grant/issues/399) | UPDATE OR REPLACE of a WITHOUT ROWID row with a missing parent: C keeps the orphan, Grant refuses the row | all |
| [crimson-knight/grant#401](https://github.com/crimson-knight/grant/issues/401) | SQLite engine: a cascade or foreign key check reads another database's table of the same name (TEMP or attached) and stores orphans with no error | SQLite |
| [crimson-knight/grant#403](https://github.com/crimson-knight/grant/issues/403) | SQLite engine: a table CHECK with an ON CONFLICT clause is refused, and a file C made with one cannot be read | SQLite |
| [crimson-knight/grant#404](https://github.com/crimson-knight/grant/issues/404) | SQLite engine: INSERT fails on a column whose DEFAULT is a bare word, which C reads as text | SQLite |
| [crimson-knight/grant#406](https://github.com/crimson-knight/grant/issues/406) | SQLite engine: eleven small results from SQLite's own tests that differ from C 3.51.0 | SQLite |
| [crimson-knight/grant#407](https://github.com/crimson-knight/grant/issues/407) | SQLite engine: hand-edited and writable&#95;schema schemas give other results than C 3.51.0 | SQLite |
| [crimson-knight/grant#409](https://github.com/crimson-knight/grant/issues/409) | SQLite engine: an upsert whose target is an expression index, such as ON CONFLICT(lower(email)), is refused | SQLite |
| [crimson-knight/grant#410](https://github.com/crimson-knight/grant/issues/410) | SQLite engine: statement forms the random REPLACE comparison never produces | SQLite |
| [crimson-knight/grant#415](https://github.com/crimson-knight/grant/issues/415) | SQLite engine: three smaller foreign key and ON CONFLICT differences from C 3.51.0 found reviewing #340 | SQLite |
| [crimson-knight/grant#416](https://github.com/crimson-knight/grant/issues/416) | SQLite engine: ON UPDATE CASCADE from a REAL key stores an integer in a child column without a type | SQLite |
| [crimson-knight/grant#417](https://github.com/crimson-knight/grant/issues/417) | SQLite engine: a STRICT type error under a BEFORE trigger leaves the table out of the column's name | SQLite |
| [crimson-knight/grant#418](https://github.com/crimson-knight/grant/issues/418) | SQLite engine: UNION ALL after a REAL column keeps integers where C gives reals | SQLite |
| [crimson-knight/grant#419](https://github.com/crimson-knight/grant/issues/419) | SQLite engine: an upsert's DO UPDATE cannot read the INSERT's WITH clause | SQLite |
| [crimson-knight/grant#420](https://github.com/crimson-knight/grant/issues/420) | SQLite engine: DROP TABLE is refused when the table's own foreign key parent is missing and another table refers to it | SQLite |
| [crimson-knight/grant#426](https://github.com/crimson-knight/grant/issues/426) | SQLite engine: a scalar or EXISTS subquery with a LIMIT that is no whole number is refused with "datatype mismatch"; C runs it | SQLite |
| [crimson-knight/grant#427](https://github.com/crimson-knight/grant/issues/427) | Named difference from C SQLite 3.51.0: EXISTS over a UNION whose last query is empty is true in Grant and false in C | SQLite |
| [crimson-knight/grant#429](https://github.com/crimson-knight/grant/issues/429) | busy&#95;budget&#95;spec.cr:214 can fail when the engine takes the lock between the two holds | all |
| [crimson-knight/grant#430](https://github.com/crimson-knight/grant/issues/430) | SQLite engine: RENAME TO leaves the old name in a CHECK, partial index or trigger that names its own table, and C then cannot open the file | SQLite |
| [crimson-knight/grant#433](https://github.com/crimson-knight/grant/issues/433) | PostgreSQL: parameters above 2 GiB fail in the middle of a Bind message | PostgreSQL |
| [crimson-knight/grant#434](https://github.com/crimson-knight/grant/issues/434) | PostgreSQL: Interval#to&#95;spans does not compile | PostgreSQL |
| [crimson-knight/grant#435](https://github.com/crimson-knight/grant/issues/435) | PostgreSQL: bulk writes split at 32,767 parameters, half of what the driver sends | PostgreSQL |
| [crimson-knight/grant#436](https://github.com/crimson-knight/grant/issues/436) | PostgreSQL: index names are checked in characters, but the server cuts them at 63 bytes | PostgreSQL |
| [crimson-knight/grant#437](https://github.com/crimson-knight/grant/issues/437) | PostgreSQL: table, column and constraint names above 63 bytes are cut with no error | PostgreSQL |
| [crimson-knight/grant#438](https://github.com/crimson-knight/grant/issues/438) | PostgreSQL: infinity and dates outside the years 1 to 9999 raise a bare ArgumentError | PostgreSQL |
| [crimson-knight/grant#439](https://github.com/crimson-knight/grant/issues/439) | Two bulk chunking specs count 0 statements on the Mac Studio | all |
| [crimson-knight/grant#440](https://github.com/crimson-knight/grant/issues/440) | SQLite engine: schemas C refuses are accepted, such as ALTER TABLE ADD COLUMN n VARCHAR(20) on a STRICT table, and C then cannot open the file | SQLite |
| [crimson-knight/grant#441](https://github.com/crimson-knight/grant/issues/441) | SQLite engine: a view that reads itself does not give the error C gives, view v is circularly defined | SQLite |
| [crimson-knight/grant#442](https://github.com/crimson-knight/grant/issues/442) | SQLite engine: INSERT INTO d SELECT &#42; FROM s is refused when both tables have the same generated column | SQLite |
| [crimson-knight/grant#443](https://github.com/crimson-knight/grant/issues/443) | SQLite engine: PRIMARY KEY(x AUTOINCREMENT) as a table constraint is refused, and a C file with one cannot be read | SQLite |
| [crimson-knight/grant#445](https://github.com/crimson-knight/grant/issues/445) | SQLite engine: more small results from SQLite's own tests that differ from C 3.51.0 (second group) | SQLite |
| [crimson-knight/grant#446](https://github.com/crimson-knight/grant/issues/446) | SQLite engine: a subquery in RETURNING gives back another value than C in an upsert that inserts and updates, or after a TEMP trigger | SQLite |
| [crimson-knight/grant#449](https://github.com/crimson-knight/grant/issues/449) | SQLite engine: an aggregate's alias in GROUP BY is refused in a subquery whose value nothing reads; C runs it | SQLite |
| [crimson-knight/grant#451](https://github.com/crimson-knight/grant/issues/451) | SQLite engine: CREATE INDEX reads COLLATE in an expression, "rowid", t.a and NULLS FIRST differently than C, and C then finds the file damaged or cannot open it | SQLite |
| [crimson-knight/grant#452](https://github.com/crimson-knight/grant/issues/452) | SQLite engine: an invalid DO UPDATE stores its row when nothing conflicts | SQLite |
| [crimson-knight/grant#453](https://github.com/crimson-knight/grant/issues/453) | SQLite engine: JSON in excluded, NEW, RETURNING and generated columns is read as text, where C reads JSON | SQLite |
| [crimson-knight/grant#455](https://github.com/crimson-knight/grant/issues/455) | SQLite engine: an index on (email COLLATE NOCASE) sorts by case, and existing files need a safe upgrade path before that can be fixed | SQLite |
| [crimson-knight/grant#456](https://github.com/crimson-knight/grant/issues/456) | SQLite engine: UNIQUE((a)) in CREATE TABLE is refused, and a file C made with it cannot be used | SQLite |
| [crimson-knight/grant#458](https://github.com/crimson-knight/grant/issues/458) | SQLite engine: the LIMIT of a compound query can read a column of its first SELECT | SQLite |
| [crimson-knight/grant#460](https://github.com/crimson-knight/grant/issues/460) | SQLite engine: UNION ALL runs every SELECT before the first row, so it can report an error C never reaches | SQLite |
| [crimson-knight/grant#461](https://github.com/crimson-knight/grant/issues/461) | SQLite engine: a write is refused when C leaves out the join or DISTINCT around an aggregate over the written row | SQLite |
| [crimson-knight/grant#463](https://github.com/crimson-knight/grant/issues/463) | SQLite engine: a large write transaction holds every changed page in memory until COMMIT | SQLite |
| [crimson-knight/grant#464](https://github.com/crimson-knight/grant/issues/464) | SQLite engine: WHERE over a UNION ALL of different column types keeps rows C leaves out | SQLite |
| [crimson-knight/grant#466](https://github.com/crimson-knight/grant/issues/466) | SQLite engine: CREATE TRIGGER ... ON main.t goes into the TEMP database when a TEMP table t exists, and is gone after a reconnect | SQLite |
| [crimson-knight/grant#467](https://github.com/crimson-knight/grant/issues/467) | SQLite engine: integrity&#95;check reports a healthy database as damaged when a TEMP table with an index has the name of a main table | SQLite |
| [crimson-knight/grant#468](https://github.com/crimson-knight/grant/issues/468) | SQLite engine: with foreign keys on, deleting a parent row reads the whole child table, even when the child column is indexed | SQLite |
| [crimson-knight/grant#469](https://github.com/crimson-knight/grant/issues/469) | SQLite engine: in a UTF-16 database, text searches miss rows and UPDATE or DELETE by text can change the wrong ones | SQLite |
| [crimson-knight/grant#472](https://github.com/crimson-knight/grant/issues/472) | SQLite engine: a one-row INSERT in a transaction takes about 14% longer than in 0.32.1 | SQLite |
| [crimson-knight/grant#474](https://github.com/crimson-knight/grant/issues/474) | SQLite engine: RENAME COLUMN changes a table name, operator or type word equal to the column's name, and skips a column named left or right | SQLite |
| [crimson-knight/grant#478](https://github.com/crimson-knight/grant/issues/478) | SQLite engine: 0 AND x reports a missing name in x, where C SQLite drops x while parsing | SQLite |
| [crimson-knight/grant#479](https://github.com/crimson-knight/grant/issues/479) | SQLite engine: CREATE TABLE accepts a computed column with IN and a table name, which C refuses | SQLite |
| [crimson-knight/grant#480](https://github.com/crimson-knight/grant/issues/480) | SQLite engine: some invalid SET lists still run, such as a column set twice whose first value names a missing column | SQLite |
| [crimson-knight/grant#481](https://github.com/crimson-knight/grant/issues/481) | SQLite engine: a write finds a missing function in a DEFAULT or CHECK late or not at all, where C refuses the statement | SQLite |
| [crimson-knight/grant#482](https://github.com/crimson-knight/grant/issues/482) | SQLite engine: count(&#42;) in the VALUES of an INSERT is stored where C refuses it, and refused where C runs it | SQLite |
| [crimson-knight/grant#483](https://github.com/crimson-knight/grant/issues/483) | SQLite engine: UPDATE of a view that sets rowid is refused, and a DELETE refused after RAISE(IGNORE) in a cascade restores rows C drops | SQLite |
| [crimson-knight/grant#484](https://github.com/crimson-knight/grant/issues/484) | SQLite engine: SELECT count(&#42;) FROM sqlite&#95;schema on a database without tables says the file is malformed | SQLite |
| [crimson-knight/grant#486](https://github.com/crimson-knight/grant/issues/486) | SQLite: rename&#95;index cannot find the indexes of an attached database's table, and rename&#95;table and rename&#95;column leave their default names | SQLite |
| [crimson-knight/grant#487](https://github.com/crimson-knight/grant/issues/487) | SQLite engine: a write is refused when a nested subquery reads an aggregate over the written row through two FROM subqueries; C runs it | SQLite |
| [crimson-knight/grant#488](https://github.com/crimson-knight/grant/issues/488) | SQLite engine: a trigger that changes the parent key of the row an UPDATE OR REPLACE is writing leaves a child without its parent (as C does) | SQLite |
| [crimson-knight/grant#489](https://github.com/crimson-knight/grant/issues/489) | SQLite engine: a prepared write to an attached file runs its old plan after another connection changes that file's schema, and can write to another table or damage the file | SQLite |
| [crimson-knight/grant#492](https://github.com/crimson-knight/grant/issues/492) | SQLite engine: RENAME COLUMN and DROP COLUMN do not see a TEMP trigger that names the column, and later writes on that connection fail | SQLite |
| [crimson-knight/grant#493](https://github.com/crimson-knight/grant/issues/493) | SQLite engine: ALTER TABLE ADD COLUMN with DEFAULT ('x') is refused, and with DEFAULT (true) the earlier rows cannot be read | SQLite |
| [crimson-knight/grant#494](https://github.com/crimson-knight/grant/issues/494) | Specs: database&#95;tasks&#95;spec.cr fails when seeds&#95;spec.cr runs before it | all |
| [crimson-knight/grant#495](https://github.com/crimson-knight/grant/issues/495) | Schema: change&#95;table cannot rename two columns of the same index | all |
| [crimson-knight/grant#498](https://github.com/crimson-knight/grant/issues/498) | SQLite engine: a SELECT on an attached file returns old rows after another connection writes to that file | SQLite |
| [crimson-knight/grant#499](https://github.com/crimson-knight/grant/issues/499) | SQLite engine: RENAME TO misses UPDATE OR ... in a trigger body, and renames a common table expression that has the table's name | SQLite |
| [crimson-knight/grant#504](https://github.com/crimson-knight/grant/issues/504) | SQLite engine: a large integer matches a REAL parent key it only rounds to | SQLite |
| [crimson-knight/grant#505](https://github.com/crimson-knight/grant/issues/505) | SQLite engine: after DETACH and ATTACH, a SELECT that ran before fails with "Bad file descriptor" | SQLite |
| [crimson-knight/grant#506](https://github.com/crimson-knight/grant/issues/506) | SQLite engine: a transaction writes an attached WAL file over changes it has not read, where C refuses | SQLite |
| [crimson-knight/grant#508](https://github.com/crimson-knight/grant/issues/508) | SQLite: remove&#95;column and change&#95;column fail on a table with a generated column | SQLite |
| [crimson-knight/grant#509](https://github.com/crimson-knight/grant/issues/509) | SQLite engine: a file whose CHECK holds x AND 0 with no column x can be read but not written, as C can | SQLite |
| [crimson-knight/grant#511](https://github.com/crimson-knight/grant/issues/511) | SQLite engine: DROP COLUMN of a column named desc is refused when an index sorts DESC | SQLite |
| [crimson-knight/grant#512](https://github.com/crimson-knight/grant/issues/512) | SQLite engine: a writing statement locks every attached file, where C locks only the files it changes | SQLite |
| [crimson-knight/grant#514](https://github.com/crimson-knight/grant/issues/514) | SQLite engine: writing a view of an attached file says "no such table" where C fires its INSTEAD OF trigger | SQLite |
| [crimson-knight/grant#515](https://github.com/crimson-knight/grant/issues/515) | SQLite engine: a crash in the middle of a COMMIT over several rollback-journal files can leave some changed and others not | SQLite |
| [crimson-knight/grant#516](https://github.com/crimson-knight/grant/issues/516) | SQLite engine: any SELECT in a transaction also read-locks the main file, where C locks only the files it reads | SQLite |
| [crimson-knight/grant#517](https://github.com/crimson-knight/grant/issues/517) | SQLite engine: an upsert on a partial index is refused when its WHERE is spelled differently, such as "deleted&#95;at" IS NULL | SQLite |
| [crimson-knight/grant#518](https://github.com/crimson-knight/grant/issues/518) | SQLite engine: INSERT OR IGNORE and REPLACE that fail with "datatype mismatch" in a transaction keep their earlier rows (as C does) | SQLite |
| [crimson-knight/grant#521](https://github.com/crimson-knight/grant/issues/521) | SQLite engine: in a UTF-16 database, C's integrity&#95;check finds a damaged index when its expression uses text as bytes or bytes as text | SQLite |
| [crimson-knight/grant#522](https://github.com/crimson-knight/grant/issues/522) | Move the pinned C SQLite from 3.51.0 to 3.55.0 | SQLite |
| [crimson-knight/grant#528](https://github.com/crimson-knight/grant/issues/528) | SQLite engine: 43 random workloads differ from C SQLite 3.51.0 without a rule, 36 of them where a trigger changes a key during the statement | SQLite |
| [crimson-knight/grant#529](https://github.com/crimson-knight/grant/issues/529) | SQLite engine: a finished statement stepped again without a reset starts over in C, not in Grant | SQLite |
| [crimson-knight/grant#532](https://github.com/crimson-knight/grant/issues/532) | SQLite engine: in a UTF-16 database, a text with half a surrogate pair makes integrity&#95;check report a sound file, and a search can miss other rows | SQLite |
| [crimson-knight/grant#534](https://github.com/crimson-knight/grant/issues/534) | SQLite engine: an array or object from json&#95;each or json&#95;tree is read as text, so json&#95;group&#95;array(value) stores it quoted | SQLite |
| [crimson-knight/grant#536](https://github.com/crimson-knight/grant/issues/536) | SQLite: truncate&#95;tables and reset&#95;pk&#95;sequence! miss the id counter after a TEMP table with AUTOINCREMENT | SQLite |
| [crimson-knight/grant#538](https://github.com/crimson-knight/grant/issues/538) | SQLite engine: an index on an expression that passes JSON through nullif, min, max, + or CAST holds another entry than C's | SQLite |
| [crimson-knight/grant#540](https://github.com/crimson-knight/grant/issues/540) | SQLite engine: PRAGMA wal&#95;checkpoint under an open SELECT runs, and the SELECT then mixes two states of the file | SQLite |
| [crimson-knight/grant#541](https://github.com/crimson-knight/grant/issues/541) | CI: run each kind of statement beside the last release, and fail when one stops working | all |
| [crimson-knight/grant#542](https://github.com/crimson-knight/grant/issues/542) | SQLite engine: a view in an attached file cannot be read ("no such table") | SQLite |
| [crimson-knight/grant#543](https://github.com/crimson-knight/grant/issues/543) | SQLite engine: a write is refused with "database is locked" because of an attached file it does not use, after that file changed | SQLite |
| [crimson-knight/grant#544](https://github.com/crimson-knight/grant/issues/544) | SQLite engine: IN over a UNION compares text with the first SELECT's collation, C with the last one's | SQLite |
| [crimson-knight/grant#545](https://github.com/crimson-knight/grant/issues/545) | SQLite engine: CREATE TEMP TRIGGER, REINDEX and PRAGMA optimize answer unlike C after another program changed an attached file's schema | SQLite |
| [crimson-knight/grant#546](https://github.com/crimson-knight/grant/issues/546) | SQLite engine: journal&#95;mode = wal runs under an open SELECT of an attached file, and a constant ORDER BY locks the file it names | SQLite |
| [crimson-knight/grant#547](https://github.com/crimson-knight/grant/issues/547) | SQLite engine: PRAGMA table&#95;info on a view gives no rows, where C lists its columns | SQLite |
| [crimson-knight/grant#548](https://github.com/crimson-knight/grant/issues/548) | SQLite engine: a view or trigger in the main file that names an attached file is accepted, and C then cannot open the file | SQLite |
| [crimson-knight/grant#549](https://github.com/crimson-knight/grant/issues/549) | SQLite engine: closing a WAL connection keeps two file descriptors open when its folder has become read-only | SQLite |
| [crimson-knight/grant#555](https://github.com/crimson-knight/grant/issues/555) | SQLite engine: a prepared ALTER TABLE run again changes main's table when another program has just made one of the same name | SQLite |
| [crimson-knight/grant#556](https://github.com/crimson-knight/grant/issues/556) | SQLite engine: CREATE INDEX i ON t creates an index in an attached file where C refuses the statement | SQLite |
| [crimson-knight/grant#557](https://github.com/crimson-knight/grant/issues/557) | SQLite engine: a prepared CREATE INDEX run again after the table was dropped gives another error than C | SQLite |
| [crimson-knight/grant#558](https://github.com/crimson-knight/grant/issues/558) | SQLite engine: PRAGMA encoding, PRAGMA p.table&#95;info and VACUUM p INTO also need a read lock on the main file | SQLite |
| [crimson-knight/grant#559](https://github.com/crimson-knight/grant/issues/559) | SQLite engine: BEGIN IMMEDIATE inside a transaction leaves main unlocked, where C locks it before it fails | SQLite |
| [crimson-knight/grant#560](https://github.com/crimson-knight/grant/issues/560) | SQLite engine: PRAGMA table&#95;list gives its rows in another order than C | SQLite |
| [crimson-knight/grant#561](https://github.com/crimson-knight/grant/issues/561) | SQLite engine: PRAGMA incremental&#95;vacuum with nothing to free takes no write lock | SQLite |
| [crimson-knight/grant#562](https://github.com/crimson-knight/grant/issues/562) | SQLite engine: VACUUM runs beside an open SELECT or another program's write lock, where C refuses it | SQLite |
| [crimson-knight/grant#563](https://github.com/crimson-knight/grant/issues/563) | SQLite engine: ATTACH that fails gives code 1, where C gives code 14 | SQLite |
| [crimson-knight/grant#564](https://github.com/crimson-knight/grant/issues/564) | SQLite engine: REINDEX p.v succeeds where C refuses it, when main has a view v | SQLite |
| [crimson-knight/grant#565](https://github.com/crimson-knight/grant/issues/565) | SQLite engine: a table function with a schema name, p.json&#95;each(...), says "no such table" | SQLite |
| [crimson-knight/grant#566](https://github.com/crimson-knight/grant/issues/566) | SQLite engine: PRAGMA p.max&#95;page&#95;count answers 4294967294 while the file is locked, and an old number after another program made it grow | SQLite |
| [crimson-knight/grant#567](https://github.com/crimson-knight/grant/issues/567) | SQLite engine: a write to one attached file is refused while another one with a table of the same name is locked, when a TEMP trigger names that table without a schema | SQLite |
| [crimson-knight/grant#568](https://github.com/crimson-knight/grant/issues/568) | SQLite engine: PRAGMA data&#95;version returns no row | SQLite |
| [crimson-knight/grant#569](https://github.com/crimson-knight/grant/issues/569) | SQLite engine: three answers of a restore differ from C (after BEGIN, into memory with another page size, error code in WAL mode) | SQLite |
| [crimson-knight/grant#577](https://github.com/crimson-knight/grant/issues/577) | max&#95;pool&#95;size=0 in a connection URL also sets the initial and the idle connections to 0 | all |
| [crimson-knight/grant#585](https://github.com/crimson-knight/grant/issues/585) | SQLite engine: WAL index fails with 64 KiB memory pages | SQLite |
| [crimson-knight/grant#587](https://github.com/crimson-knight/grant/issues/587) | Specs: cover file errors through a model, and make four specs steady | all |
| [crimson-knight/grant#588](https://github.com/crimson-knight/grant/issues/588) | Specs: compare with C SQLite 3.51.3 or later; 3.51.0 can hang | SQLite |
| [crimson-knight/grant#594](https://github.com/crimson-knight/grant/issues/594) | Positions in the SQL text scanners are signed: use UInt32 in both files | all |
| [crimson-knight/grant#598](https://github.com/crimson-knight/grant/issues/598) | Specs: capture&#95;sql misses statements slower than 100 ms | all |
| [crimson-knight/grant#599](https://github.com/crimson-knight/grant/issues/599) | MySQL: error 1290 of a --read-only server is not a ReadOnlyError | MySQL |
| [crimson-knight/grant#600](https://github.com/crimson-knight/grant/issues/600) | MySQL adapter: hold the error number as UInt16 | MySQL |
| [crimson-knight/grant#601](https://github.com/crimson-knight/grant/issues/601) | Connection specs: two files declare a primary abstract class, one example fails | all |
| [crimson-knight/grant#604](https://github.com/crimson-knight/grant/issues/604) | SQLite engine: when an attached rollback-journal file cannot be written, C keeps a WAL main file's change and Grant undoes it | SQLite |
| [crimson-knight/grant#605](https://github.com/crimson-knight/grant/issues/605) | SQLite engine: changes() and total&#95;changes() count a statement that was refused with "database is locked" | SQLite |
| [crimson-knight/grant#609](https://github.com/crimson-knight/grant/issues/609) | SQLite engine: an INSERT error leaves out the schema that the statement names | SQLite |
| [crimson-knight/grant#610](https://github.com/crimson-knight/grant/issues/610) | SQLite engine: a refused constraint gives the extended code 19, not which kind of constraint it was | SQLite |
| [crimson-knight/grant#611](https://github.com/crimson-knight/grant/issues/611) | SQLite engine: ALTER TABLE ADD COLUMN past 2000 columns gives another text than C | SQLite |
| [crimson-knight/grant#616](https://github.com/crimson-knight/grant/issues/616) | SQLite engine: synchronous=EXTRA with a rollback journal protects no more than FULL | SQLite |
| [crimson-knight/grant#620](https://github.com/crimson-knight/grant/issues/620) | Read replicas: a new health check interval leaves the balancer with a stopped monitor | all |
| [crimson-knight/grant#626](https://github.com/crimson-knight/grant/issues/626) | SQLite engine: a prepared statement moves to a new table of the same name in main, where C goes on reading the attached file | SQLite |
| [crimson-knight/grant#639](https://github.com/crimson-knight/grant/issues/639) | PostgreSQL: NUMERIC infinity raises, and to&#95;big&#95;d overflows for 510000 | PostgreSQL |
| [crimson-knight/grant#642](https://github.com/crimson-knight/grant/issues/642) | SQLite engine: ORDER BY with an index prefix sorts all rows before the first | SQLite |
| [crimson-knight/grant#658](https://github.com/crimson-knight/grant/issues/658) | MySQL: a new record with a negative key raises Arithmetic overflow | MySQL |
| [crimson-knight/grant#677](https://github.com/crimson-knight/grant/issues/677) | SQLite: execute("BEGIN") in a migration raises EmptyError, and a failed list with BEGIN reports the ROLLBACK's error | SQLite |
| [crimson-knight/grant#678](https://github.com/crimson-knight/grant/issues/678) | Async::Coordinator#all&#95;completed? is false after every operation succeeded | all |
| [crimson-knight/grant#679](https://github.com/crimson-knight/grant/issues/679) | SQLite engine: JSON through nullif() turns into quoted text when the query groups by an expression | SQLite |
| [crimson-knight/grant#680](https://github.com/crimson-knight/grant/issues/680) | SQLite engine: of two failing arguments, C reports the constant under COLLATE and Grant the first one | SQLite |
| [crimson-knight/grant#701](https://github.com/crimson-knight/grant/issues/701) | lock!, reload&#95;with&#95;lock and with&#95;lock keep a mark for destruction and built records that reload discards | all |
| [crimson-knight/grant#703](https://github.com/crimson-knight/grant/issues/703) | belongs&#95;to touch: two records that touch each other end in a stack overflow | all |
| [crimson-knight/grant#704](https://github.com/crimson-knight/grant/issues/704) | sum of an integer column gives a BigDecimal when the query is read in chunks | all |
| [crimson-knight/grant#708](https://github.com/crimson-knight/grant/issues/708) | Two pluck calls do not compile, and a sharded pluck with an order leaves NULL out | all |
| [crimson-knight/grant#710](https://github.com/crimson-knight/grant/issues/710) | Grant 0.32.6 and Amber 2.0.0-beta.26 cannot be installed together: they pin different versions of Beryl | all |
| [crimson-knight/grant#714](https://github.com/crimson-knight/grant/issues/714) | SQLite: a change that rebuilds a table does not find it by a name in another case | SQLite |
| [crimson-knight/grant#715](https://github.com/crimson-knight/grant/issues/715) | SQLite engine: seven statements of SQLite 3.55.0 are refused (ALTER COLUMN, ADD and DROP CONSTRAINT, REINDEX EXPRESSIONS, a TEMP trigger that writes another file) | SQLite |
| [crimson-knight/grant#716](https://github.com/crimson-knight/grant/issues/716) | SQLite engine: a text or record over 1,000,000,000 bytes gives another error than C | SQLite |
| [crimson-knight/grant#717](https://github.com/crimson-knight/grant/issues/717) | SQLite engine: five smaller answers differ from SQLite 3.55.0 (JSONB past 1,000 levels, INDEXED BY, the CHECK error code, 2,000 index terms, integrity&#95;check) | SQLite |
| [crimson-knight/grant#718](https://github.com/crimson-knight/grant/issues/718) | A model whose only column is its generated id cannot be saved on SQLite | SQLite |
| [crimson-knight/grant#719](https://github.com/crimson-knight/grant/issues/719) | read&#95;attribute gives another value for a symbol than for a string | all |
| [crimson-knight/grant#720](https://github.com/crimson-knight/grant/issues/720) | validates&#95;associated on two records that name each other never ends | all |
| [crimson-knight/grant#722](https://github.com/crimson-knight/grant/issues/722) | save raises instead of returning false when an invalid stored child moves to a new parent | all |
| [crimson-knight/grant#726](https://github.com/crimson-knight/grant/issues/726) | PostgreSQL: an untyped read of timestamptz&#91;&#93; gives raw bytes | PostgreSQL |
| [crimson-knight/grant#727](https://github.com/crimson-knight/grant/issues/727) | PostgreSQL: enums and intervals in a bound array are written differently from the same value alone | PostgreSQL |
| [crimson-knight/grant#731](https://github.com/crimson-knight/grant/issues/731) | The two polymorphic counter calls disagree about an empty column | all |
| [crimson-knight/grant#732](https://github.com/crimson-knight/grant/issues/732) | Take a Decimal128 amount for a BigDecimal column in every counter call | all |
| [crimson-knight/grant#735](https://github.com/crimson-knight/grant/issues/735) | Move the SQLite build of the install-pages job at each release | SQLite |
| [crimson-knight/grant#736](https://github.com/crimson-knight/grant/issues/736) | A failed increment! or decrement! leaves its amount in the record | all |
| [crimson-knight/grant#740](https://github.com/crimson-knight/grant/issues/740) | A write that is undone loses the typed-in value of a column (attribute&#95;before&#95;type&#95;cast) | all |
| [crimson-knight/grant#741](https://github.com/crimson-knight/grant/issues/741) | A primary key column with limit: 2 cannot be read on PostgreSQL and MySQL | PostgreSQL, MySQL |
| [crimson-knight/grant#742](https://github.com/crimson-knight/grant/issues/742) | One rule for transactions left open at the end of a schema tenant block | all |
| [crimson-knight/grant#772](https://github.com/crimson-knight/grant/issues/772) | SQLite engine: INDEXED BY a partial index still runs for conditions whose answer the rules leave open | SQLite |
| [crimson-knight/grant#774](https://github.com/crimson-knight/grant/issues/774) | validates&#95;uniqueness&#95;of misses a duplicate on a model with a composite key | all |
| [crimson-knight/grant#775](https://github.com/crimson-knight/grant/issues/775) | &#96;:neq&#96; and &#96;:ltgt&#96; with an empty list select no row, while &#96;:nin&#96; selects every row | all |
| [crimson-knight/grant#776](https://github.com/crimson-knight/grant/issues/776) | SQLite engine: "database or disk is full" keeps the transaction open for three more kinds of unused expressions and some VALUES | SQLite |
| [crimson-knight/grant#778](https://github.com/crimson-knight/grant/issues/778) | SQLite: with statement&#95;limit: 0 a dropped statement stays open, and the connection cannot close | SQLite |
| [crimson-knight/grant#780](https://github.com/crimson-knight/grant/issues/780) | PRAGMA table&#95;info raises IndexError for a type of four emoji (Grant's SQLite engine) | SQLite |
| [crimson-knight/grant#782](https://github.com/crimson-knight/grant/issues/782) | An app's model named Contribution, Type or Handle is hidden by a constant of Grant | all |
| [crimson-knight/grant#794](https://github.com/crimson-knight/grant/issues/794) | Grant's SQLite engine reads the whole table for a range on an indexed column | SQLite |
| [crimson-knight/grant#798](https://github.com/crimson-knight/grant/issues/798) | SQLite: find an amount of more than 18 digits with one search instead of up to three | SQLite |
| [crimson-knight/grant#799](https://github.com/crimson-knight/grant/issues/799) | update&#95;all and delete&#95;all on a joined query raise when both tables have an id column | all |
<!-- open-issues:end -->

Open issues of milestone 2.0.0 without a line on this page: 0

Open issues · [Amber](https://github.com/amberframework/amber/issues?q=is%3Aissue%20is%3Aopen) · [Amber CLI](https://github.com/amberframework/amber_cli/issues?q=is%3Aissue%20is%3Aopen) · [Grant](https://github.com/crimson-knight/grant/issues?q=is%3Aissue%20is%3Aopen) · [Asset Pipeline](https://github.com/amberframework/asset_pipeline/issues?q=is%3Aissue%20is%3Aopen) · [Beryl](https://github.com/amberframework/beryl/issues?q=is%3Aissue%20is%3Aopen) · [Mica](https://github.com/amberframework/mica/issues?q=is%3Aissue%20is%3Aopen)
