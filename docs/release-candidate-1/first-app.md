# Give a pet a page

After [installing the tools](install.md), open a fresh shell in a folder where you can create `my_app`.
Run `amber new` in a folder that has no app of that name: it replaces the files of an existing one ([Amber CLI #257](https://github.com/amberframework/amber_cli/issues/257)).
A database URL from your shell takes priority over the app’s test settings.

## 1. Start a web app

```bash
unset DATABASE_URL AMBER_DATABASE_URL AMBER_ENV
amber new my_app --type web -y
cd my_app
grep -A3 '^  amber:' shard.lock
```

The `-y` option accepts the defaults.
Amber creates an app with SQLite.
It runs Minecart, which writes `shard.lock` and installs the dependencies.
With `--no-deps` it skips that step; [install them yourself](#install-the-dependencies-yourself) first.
The Amber version must be `2.0.0-rc.1` followed by `+git.commit.` and the full commit.
Compare that commit and the entire `sha256-v2:` value with **Amber commit** and **Amber Minecart checksum** on the [rc.1 release page](https://github.com/amberframework/amber/releases/tag/v2.0.0-rc.1).
Open `shard.lock` and check the other entries against the [dependency table and lock examples](../../RELEASE_NOTES_V2_RC1.md#pinned-dependencies).
Stop if any value is missing or differs. If you see a beta, check the CLI version.

With CLI 2.0.35, check for a new Git repository if Git is available.
Expect Amber to use an enclosing repository if that repository tracks `my_app/shard.yml` or would let you add it.
Use `--skip-git` at creation time to skip initialization.
You make the first commit.
If the generator warns that Git setup failed, fix that warning before step 4.

To check project setup, run `amber doctor` beside `shard.yml`.
With Claude Code, first open the project there once and accept its trust prompt.
Until you do, `amber doctor` marks that line `[FAIL]`; the app itself is not affected.
Review any hook files it identifies before trusting them.

```bash
amber assets check
amber watch
```

Leave the watcher running.
Open <http://127.0.0.1:3000> when the server starts.
Look for “Your new idea starts here.”
View the page source and open the stylesheet link under `/assets/`.
You should see CSS.

## 2. Change the page

Open `src/views/home/index.ecr`.
Replace `Your new idea` with `Your pet list` and save.
Wait for the watcher to rebuild and refresh the browser.
The heading should read “Your pet list starts here.”
Press **Ctrl-C** in the terminal.

## 3. Give each pet a name and species

Run these commands beside `shard.yml`.
A scaffold gives you the pages, a model, a migration, a controller, a schema and tests.
The two migration commands prepare separate databases.
Check for `db/my_app_development.db` and `db/my_app_test.db` after they run.

```bash
amber generate scaffold Pet pet_name:string:required species:string:required is_adopted:bool
amber database migrate
AMBER_ENV=test amber database migrate
AMBER_ENV=test crystal-alpha spec
```

Look for zero failures and zero errors.
If a spec fails, [report the first failure](testing.md) with its output.

```bash
amber watch
```

Open <http://127.0.0.1:3000/pets/new>.
Enter Pepper for the pet name and Cat for the species.
Save the form.
Open <http://127.0.0.1:3000/pets> and refresh.
Pepper should still be there.
Choose **Edit**, check the adoption box and save again.
Reopen the edit page and check that the box stays checked.
Stop the watcher with **Ctrl-C**.

## 4. Save your work

If you use Git, check your name and email are configured.
Run one line at a time.
See which files are new or changed.

```bash
git status --short
```

Keep local databases and secrets out of Git.
Keep `shard.lock`, `.minecart-policy.yml` and the generated project settings with the app.
If the app sits inside a repository with other staged work, commit that work first.
Add the files and folders you want by name, for example these.

```bash
git add -- .gitignore .minecart-policy.yml shard.yml shard.lock app config db/migrations public spec src
```

Repeat that line for the rest of the list. Then read exactly what will be committed: first the files, then their lines.

```bash
git diff --cached --stat
git diff --cached
git commit -m "New Amber app"
```

In a fresh clone, use the checked-in versions.

```bash
minecart install --frozen
```

### Install the dependencies yourself

Only an app made with `--no-deps` needs this, once, before you check `shard.lock` in step 1.

```bash
minecart install --strict-pinning
minecart assistant init
```

The first command writes `shard.lock` and installs the dependencies. The second sets up the project’s assistant files.

## Try a live page

Use the same disposable local app with the watcher stopped.
The generated socket accepts everyone.
Keep it local and use sample data.

```bash
amber generate channel Chat
```

In `config/routes.cr`, add this line inside the existing `routes :web do` block.

```crystal
websocket "/chat", ChatSocket
```

Append this code to `app/assets/javascript/app.js`.
It adds a button and a message to the home page.
The generated channel sends each message to subscribers in the same room.

```javascript
if (location.pathname === "/") {
  const button = document.createElement("button");
  const status = document.createElement("p");
  button.textContent = "Call Pepper";
  button.disabled = true;
  document.body.prepend(button, status);
  const socket = new WebSocket("ws://" + location.host + "/chat");
  const send = (event, payload) => socket.send(JSON.stringify({
    event, topic: "chat:lobby", payload
  }));
  socket.onopen = () => {
    send("join", {});
    button.disabled = false;
  };
  button.onclick = () => send("message", {message: "Pepper is here!"});
  socket.onclose = () => {
    button.disabled = true;
    status.textContent = "Connection closed";
  };
  socket.onmessage = ({data}) => {
    const reply = JSON.parse(data);
    if (reply.event === "message") status.textContent = reply.payload.message;
  };
}
```

```bash
amber watch
```

Open <http://127.0.0.1:3000> in two tabs.
Wait for both buttons to become active.
Click **Call Pepper** in one tab.
Look for “Pepper is here!” in the other tab without refreshing.
Press **Ctrl-C** when done.
See [WebSockets](https://github.com/amberframework/amber/blob/v2-dev/docs/guides/websockets.md) for how to check who may connect.
