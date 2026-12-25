# cathouse

**A house of ill repute for well-behaved agents.**

Gives every coding agent session its own disposable container, so agents don't trip over each other or your other work.

- Each session has its own ports, processes, packages, databases and Docker.
- Project files and agent history stay outside the container, so you can throw it away and carry on in a fresh one.
- Works with Claude Code and Codex, from the terminal or through [T3 Code](https://github.com/pingdotgg/t3code).

```sh
cathouse hookup ~/code/my-app claude
```

With T3 Code, every chat gets its own container automatically, and it all shows up as one machine.

Containers run on [Incus](https://linuxcontainers.org/incus/).

**Status: early prototype.** All checks pass in Ubuntu 26.04 virtual machines on two computers, with T3 Code 0.1.17, Incus 6.0.5, Claude Code 2.1.358, Codex CLI 0.180.0 and a stand-in model server. It also works on Ubuntu 26.10 with Incus 7.0.1 and real models, but it hasn't been used for real work yet.

## How it works

`cathouse` copies a prepared base container, shares your project folder into it at the same path, and runs the agent there. Copies use copy-on-write storage, so a new one is quick to create and starts out using little disk.

| File | What it does |
|---|---|
| `bin/cathouse` | Creates, starts, stops and removes containers, and runs things in them. |
| `install.sh` | Builds the base container and sets up the services. |
| `test/e2e.sh` | Checks all of this on a disposable machine, using a stand-in model. |

These connect it to T3 Code, without changing T3 Code itself:

| File | What it does |
|---|---|
| `bin/claude` | T3 Code runs this as its Claude binary. It starts the real one inside the chat's container. |
| `bin/codex` | Routes T3 Code's shared app-server connection to a separate Codex app-server in each chat's container. |
| `shell/bash` | T3 Code runs this as its shell, so a chat's terminals open inside its container. |
| `bin/cathouse-ports` | Makes dev servers inside containers show up in T3 Code, under the right chat. |

## Install

You need Ubuntu with Incus set up on a btrfs or zfs storage pool, plus `git`, `jq`, `python3`, `sqlite3`, and Claude Code or Codex. T3 Code is optional. Your user must be in the `incus-admin` group, which is equivalent to root access.

```sh
./install.sh
```

For Codex, install the official Linux CLI before running the installer, and rerun it after upgrading Codex. With Codex installed, cathouse adds AppArmor, bubblewrap and zsh to the image for new containers. Existing containers keep their packages.

Put your model address and key in `~/.config/cathouse/env`. For Codex, use the CLIProxyAPI Responses API base URL reachable from inside a container, including `/v1`. Replace the example address with your bridge address and fill in the key.

```sh
CATHOUSE_CODEX_URL=http://10.0.0.1:8317/v1
CATHOUSE_CODEX_KEY=
```

## Use it from the terminal

```sh
cathouse hookup ~/code/my-app claude   # or codex, or any command; with none, you get a shell
```

A folder always gets the same container. To run several agents on one project, give each its own Git worktree.

| Command | Plain version | What it does |
|---|---|---|
| `cathouse hookup <folder> [command]` | `run` | Runs an agent, or anything else, in the folder's container |
| `cathouse lineup` | `ls` | Lists the containers |
| `cathouse turnon <session> [folder]` | `start` | Creates or starts one |
| `cathouse slipinto <session>` | `shell` | Opens a shell inside it |
| `cathouse allnighter <session> [off]` | `keep` | Keeps it running even when idle |
| `cathouse pullout <session>` | `stop` | Stops it |
| `cathouse roundtwo <session>` | `fresh` | Same session, fresh container |
| `cathouse kickout <session>` | `rm` | Removes it, but keeps project files and agent history |
| `cathouse changethesheets` | `clean` | Cleans up. This runs every minute by itself. |

`<session>` is a container name from `cathouse lineup`, a T3 Code thread ID, or any name you choose.

## Use it with T3 Code

The installer adds a second, unmodified T3 Code server next to your normal one. Add it to T3 Code as a machine:

```sh
systemctl --user restart cathouse
t3 pair --base-dir ~/.t3-cathouse
```

After that you don't need the terminal. To clone a repo and start working, press **Ctrl+K** and choose **Add project → Git URL**. To keep the server running after you log out, run `sudo loginctl enable-linger $USER`.

Each chat uses T3 Code's own Git worktree for it as the project folder. Other chats' worktrees are visible but read-only, because `git worktree prune` would otherwise unregister them.

Codex starts and resumes threads with a T3 Code chat ID in the shell configuration. The wrapper uses that ID to start the right container, then routes turns, approvals and interrupts by Codex thread ID. Only provider discovery and history management can use the local app-server. If check-in fails, the turn fails. After a container disappears, the next turn resumes from `~/.t3-cathouse/codex`.

## What is kept

| | Container stopped | Container removed |
|---|---|---|
| Project files and agent history | Kept | Kept |
| Packages, databases and files outside the project | Kept | **Lost** |

In T3 Code, archiving a chat removes its container and keeps the chat. Deleting a chat also removes its history, and T3 Code may offer to delete its worktree, so push anything you care about.

Containers stop after 30 minutes without activity and start again when you next use them. An open terminal, a running command or a preview in use keeps one going.

By default, each container gets 2 CPUs, 2 GB of memory and 10 GB of disk, and three can run at once. At that limit, the longest-idle one is stopped to make room. You can change all of this in `~/.config/cathouse/env`.

To run more than about eight containers at once, raise two Linux limits first. Otherwise new containers fail to start, however much memory is free:

```sh
printf 'fs.inotify.max_user_instances=8192\nkernel.keys.maxkeys=5000\nkernel.keys.maxbytes=2000000\n' | sudo tee /etc/sysctl.d/60-cathouse.conf
sudo sysctl --system
```

## Limits

- This keeps sessions out of each other's way. It is not a security boundary: every container can read the model key, the project's Git data and the shared Claude and Codex settings and history.
- Sessions in the same project share its Git branches and settings, as Git worktrees normally do.
- Files an agent creates with `sudo` inside the project folder belong to root on your computer too.
- GitHub logins are not passed into containers, so push from outside.

With T3 Code:

- Use the Codex and Claude providers set up by the installer. Custom provider instances can bypass cathouse. Codex features that call `codex exec` outside a chat, such as automatic title generation, are disabled.
- Chats must use worktrees, which the installer makes the default. A chat set to use the project's current checkout is refused.
- If two chats use the same port, the second one gets the next free number on your computer. T3 Code shows the right one for each chat, but an agent will still mention its own number.
- T3 Code's file viewer, Git actions and browser run outside the containers.
- Codex routing depends on T3 Code sending `shell_environment_policy.set.T3CODE_THREAD_ID` and on the Codex app-server protocol, and cleanup reads T3 Code's internal database. An update could break either, so run `test/e2e.sh` on a disposable installation after updating.

## Remove

This deletes the containers and services, but keeps agent history in `~/.t3-cathouse`:

```sh
systemctl --user disable --now cathouse cathouse-ports cathouse-clean.timer
incus list '^cathouse-' -c n -f csv | xargs -r -n1 incus delete -f
```

## License

MIT
