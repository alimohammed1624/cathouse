# cathouse

**A house of ill repute for well-behaved agents.**

Gives every [T3 Code](https://github.com/pingdotgg/t3code) chat its own container, while T3 Code still shows a single machine.

- A new chat creates an [Incus](https://linuxcontainers.org/incus/) container. Archiving or deleting the chat removes it.
- Each chat has its own ports, processes, packages, databases and Docker.
- Chat history stays outside the containers, so you can restore an old chat and carry on in a fresh one.

**Status: early prototype.** It has been tested in one Ubuntu 26.04 virtual machine with T3 Code 0.1.17, Incus 6.0.5, Claude Code 2.1.358, Codex CLI 0.180.0 and a stand-in model server. It has not been used for real work yet.

## How it works

A second, unmodified T3 Code server runs next to your normal one. The wrappers send each chat's work into its container.

| File | What it does |
|---|---|
| `bin/claude` | T3 Code runs this as its Claude binary. It starts the real one inside the chat's container. |
| `bin/codex` | Routes T3 Code's shared app-server connection to a separate Codex app-server in each chat's container. |
| `shell/bash` | T3 Code runs this as its shell, so a chat's terminals open inside its container. |
| `bin/cathouse` | Creates, starts, stops and removes containers. |
| `bin/cathouse-ports` | Makes dev servers inside containers show up in T3 Code, under the right chat. |
| `install.sh` | Prepares the system, then runs `setup.sh`. |
| `setup.sh` | Builds the base container and sets up the services. |
| `test/e2e.sh` | Checks all of this on a disposable machine, using a stand-in model. |

Codex starts and resumes threads with a T3 Code chat ID in the shell configuration. The wrapper uses that ID to start the right container, then routes turns, approvals and interrupts by Codex thread ID. Only provider discovery and history management can use the local app-server. If check-in fails, the turn fails. After a container disappears, the next turn resumes from `~/.t3-cathouse/codex`.

Each chat uses T3 Code's own Git worktree for it as the project folder. Other chats' worktrees are visible but read-only, because `git worktree prune` would otherwise unregister them.

Containers are copies of one base container on copy-on-write storage, so a new one is quick to create and starts out using little disk.

## Install

You need Ubuntu with Incus set up on a btrfs or zfs storage pool, plus `t3`, `claude`, `git`, `jq`, `python3` and `sqlite3`. Your user must be in the `incus-admin` group, which is equivalent to root access.

```sh
./install.sh
```

Codex is optional. Install the official Linux CLI before running the installer, or rerun it after installing or upgrading Codex. With Codex installed, cathouse adds AppArmor, bubblewrap and zsh to the image for new containers. Existing containers keep their packages.

Put your model address and key in `~/.config/cathouse/env`. For Codex, use the CLIProxyAPI Responses API base URL reachable from inside a container, including `/v1`. Replace the example address with your bridge address and fill in the key.

```sh
CATHOUSE_CODEX_URL=http://10.0.0.1:8317/v1
CATHOUSE_CODEX_KEY=
```

Restart and connect using the commands below.

```sh
systemctl --user restart cathouse
t3 project add --base-dir ~/.t3-cathouse /path/to/repo
t3 pair --base-dir ~/.t3-cathouse
```

The `cathouse` command is there if you want it, but everyday use happens in T3 Code. To clone a repo and start working, press **Ctrl+K** and choose **Add project → Git URL**.

| Command | Plain version | What it does |
|---|---|---|
| `cathouse lineup` | `ls` | Lists the containers |
| `cathouse turnon <chat> [folder]` | `start` | Creates or starts one |
| `cathouse slipinto <chat>` | `shell` | Opens a shell inside it |
| `cathouse allnighter <chat> [off]` | `keep` | Keeps it running even when idle |
| `cathouse pullout <chat>` | `stop` | Stops it |
| `cathouse roundtwo <chat>` | `fresh` | Same chat, fresh container |
| `cathouse kickout <chat>` | `rm` | Removes it, but keeps the chat |
| `cathouse changethesheets` | `clean` | Cleans up. This runs every minute by itself. |

`<chat>` is a container name from `cathouse lineup`, or a T3 Code thread ID.

To keep it running after you log out, run `sudo loginctl enable-linger $USER`.

## What is kept

| | Container stopped | Chat archived | Chat deleted |
|---|---|---|---|
| Chat history | Kept | Kept | Removed by T3 Code |
| Packages, databases and files outside the project | Kept | **Lost** | **Lost** |

Project files live in a Git worktree outside the container. T3 Code manages those, so push anything you care about.

Containers stop after 30 minutes without chat activity and start again with the next message. An open terminal or a preview in use keeps one running.

By default, each container gets 2 CPUs, 2 GB of memory and 10 GB of disk, and three can run at once. At that limit, the longest-idle one is stopped to make room. You can change all of this in `~/.config/cathouse/env`.

## Limits

- Use the Codex and Claude providers set up by the installer. Custom provider instances can bypass cathouse. Codex features that call `codex exec` outside a chat, such as automatic title generation, are disabled.
- Codex routing depends on T3 Code sending `shell_environment_policy.set.T3CODE_THREAD_ID` and on the Codex app-server protocol. Run `test/e2e.sh` on a disposable installation with both providers pointed at `test/mock_model.py` after updates.
- Chats must use worktrees, which the installer makes the default. A chat set to use the project's current checkout is refused.
- Chats in the same project share its Git branches and settings, as T3 Code worktrees normally do.
- Files an agent creates with `sudo` inside the project folder belong to root on your computer too.
- GitHub logins are not passed into containers. Push from T3 Code's Git menu instead.
- If two chats use the same port, the second one gets the next free number on your computer. T3 Code shows the right one for each chat, but an agent will still mention its own number.
- T3 Code's file viewer, Git actions and browser run outside the containers.
- Cleanup reads T3 Code's internal database without changing it. A T3 Code update could break that.
- This keeps chats out of each other's way. It is not a security boundary: every container can read the model key, the project's Git data and the shared Claude and Codex settings and history.

## Remove

This deletes the chats' containers and the services, but keeps chat history in `~/.t3-cathouse`:

```sh
systemctl --user disable --now cathouse cathouse-ports cathouse-clean.timer
incus list '^cathouse-' -c n -f csv | xargs -r -n1 incus delete -f
```

## License

MIT
