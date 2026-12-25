<h1 align="center">cathouse</h1>

<p align="center"><strong>A house of ill repute for well-behaved agents.</strong></p>

<p align="center">Every coding agent gets a room of its own. When it's over, the room is gone, but the agent remembers everything.</p>

<p align="center">
  <img alt="Status: early prototype" src="https://img.shields.io/badge/status-early%20prototype-e0a800?style=flat-square">
  <img alt="Platform: Ubuntu" src="https://img.shields.io/badge/platform-Ubuntu-informational?style=flat-square">
  <img alt="Agents: Claude and Codex" src="https://img.shields.io/badge/agents-Claude%20%7C%20Codex-8a5cf6?style=flat-square">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-3d7b46?style=flat-square"></a>
</p>

<p align="center">
  <a href="#install"><strong>Install</strong></a> ·
  <a href="#the-menu">The menu</a> ·
  <a href="#first-night">First night</a> ·
  <a href="#the-morning-after">The morning after</a> ·
  <a href="#house-rules">House rules</a> ·
  <a href="#behind-the-curtain">Behind the curtain</a>
</p>

> [!NOTE]
> **Unofficial.** cathouse is not affiliated with T3 Code or its makers. Report cathouse problems
> here, not upstream.

## What it is

cathouse runs each coding agent session in its own [Incus](https://linuxcontainers.org/incus/)
container. Use it from the terminal with Claude Code or Codex:

```sh
cathouse hookup ~/code/my-app claude
```

Or use it through [T3 Code](https://github.com/pingdotgg/t3code), where every chat gets a container
automatically and they all show up as a single machine.

- **No sharing.** Each session has its own ports, processes, packages, databases and Docker. Two
  agents can both use port 3000.
- **No clean-up.** Containers appear when you need them and stop when idle. In T3 Code, archiving a
  chat removes its container.
- **No hard feelings.** Project files and agent history live outside the containers, so you can throw
  one away and carry on in a fresh one.
- **No strings attached.** Your agents and T3 Code stay unmodified.

## The menu

With T3 Code you won't need these day to day. From the terminal, `hookup` is the main one.

| Command | For the shy | What it does |
| --- | --- | --- |
| `cathouse hookup <folder> [command]` | `run` | Runs an agent, or anything else, in the folder's own container |
| `cathouse lineup` | `ls` | Shows who's in tonight |
| `cathouse turnon <session> [folder]` | `start` | Starts a container |
| `cathouse slipinto <session>` | `shell` | Opens a shell inside it |
| `cathouse allnighter <session> [off]` | `keep` | Keeps it going, even when idle |
| `cathouse pullout <session>` | `stop` | Stops it |
| `cathouse roundtwo <session>` | `fresh` | Same session, fresh container |
| `cathouse kickout <session>` | `rm` | Removes it, but keeps project files and history |
| `cathouse changethesheets` | `clean` | Cleans up. Runs by itself every minute. |

`<session>` is a name from `cathouse lineup`, a T3 Code thread ID, or any name you choose.

## Install

You need Ubuntu, and [Claude Code](https://code.claude.com/docs) or Codex. To use it with T3 Code, first
install version 0.1.17 or newer as the `t3` command.

```sh
curl -fsSL https://raw.githubusercontent.com/alimohammed1624/cathouse/main/install.sh | sh
```

The installer lists any system changes and asks before using sudo. It then asks for your
[CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) address and key, and, if you have
T3 Code, finishes with a link to connect it. It takes about four minutes. Run it again to upgrade.

<details>
<summary><strong>What it changes on your computer</strong></summary>

<br>

- Installs Incus and a few small tools, if they're missing.
- Sets up Incus, if it isn't already, with up to 15 GB of disk for containers.
- Adds you to the `incus-admin` group, which is **equivalent to root access**.
- Keeps your user services running after you log out.
- Adds a firewall rule if you use Docker or ufw, so containers can get online.
- If you have T3 Code, runs a second server on port 3780, next to your normal one.
- Keeps agent history and settings in `~/.t3-cathouse`.

</details>

<details>
<summary><strong>Installer options and reading the script first</strong></summary>

<br>

| Variable | Effect |
| --- | --- |
| `CATHOUSE_YES=1` | Don't ask any questions |
| `CATHOUSE_POOL=30GiB` | Let containers use more disk in total. Only applies when Incus isn't set up yet. |
| `CATHOUSE_T3=/path/to/t3` | Use a different T3 Code version from your usual one |
| `CATHOUSE_REF=main` | Install a specific branch, tag or commit |

Put them before `sh`, on the right of the pipe. To read the script before running it:

```sh
curl -fsSL https://raw.githubusercontent.com/alimohammed1624/cathouse/main/install.sh -o install.sh
less install.sh
sh install.sh
```

</details>

<details>
<summary><strong>Uninstall</strong></summary>

<br>

This removes the services and every container. Your agent history stays in `~/.t3-cathouse`.

```sh
systemctl --user disable --now cathouse cathouse-ports cathouse-clean.timer
incus list '^cathouse-' -c n -f csv | xargs -r -n1 incus delete -f
```

</details>

## First night

### From the terminal

```sh
cathouse hookup ~/code/my-app claude   # or codex, or any command; with none, you get a shell
```

A folder always gets the same container. To run several agents on one project, give each its own Git
worktree.

### In T3 Code

1. In T3 Code, open **Settings → Environments → Add environment** and paste the link from the
   installer. A new machine appears.
2. Press **Ctrl+K**, choose **Add project → Git URL** and paste a repo's address.
3. Say something. The chat gets its own Git worktree and container, and starts working.

Dev servers show up in T3 Code under the chat that started them. If two chats use the same port, the
second gets the next free number, so go by what T3 Code shows rather than what the agent says.

## The morning after

| | Container stopped | Container removed |
| --- | --- | --- |
| Project files and agent history | Kept | Kept |
| Packages, databases and files outside the project | Kept | **Gone** |

In T3 Code, archiving a chat removes its container and keeps the chat. Deleting a chat removes its
history too, and T3 Code offers to delete its worktree, so push anything you care about.

Containers stop after 30 idle minutes and start again when you next use them. An open terminal, a
running command, a preview in use or an `allnighter` keeps one going.

## House rules

- **Three at a time.** Each container gets up to 2 CPUs, 2 GB of memory and 10 GB of disk. When the
  house is full, the longest-idle one is stopped to make room. Change this in
  `~/.config/cathouse/env`, then run `systemctl --user restart cathouse`.
- **Big parties need planning.** To run more than about eight at once, first raise two Linux limits,
  or new containers fail to start however much memory is free. See the fine print.
- **Everyone gets their own worktree.** A T3 Code chat set to use the project's current checkout is refused.
- **Push from outside.** Your GitHub login isn't passed into containers. In T3 Code, use its Git menu.
- **Thin walls.** This keeps agents out of each other's way, but it is **not a security boundary**.
  Every container can read your model key, the project's Git data and the shared agent history. Use a
  key you can revoke.

<details>
<summary><strong>The fine print</strong></summary>

<br>

- For more than about eight containers at once:

  ```sh
  printf 'fs.inotify.max_user_instances=8192\nkernel.keys.maxkeys=5000\nkernel.keys.maxbytes=2000000\n' | sudo tee /etc/sysctl.d/60-cathouse.conf
  sudo sysctl --system
  ```

- In T3 Code, use the Claude and Codex providers the installer sets up. Ones you add yourself can bypass cathouse.
- Codex chats in T3 Code don't get automatic titles.
- Sessions in the same project share its Git branches and settings, as Git worktrees normally do.
- Files an agent creates with `sudo` inside the project folder belong to root on your computer too.
- T3 Code's file viewer, Git actions and browser run outside the containers.
- Cleanup reads T3 Code's internal database, and Codex support relies on how T3 Code and Codex talk
  to each other. An update to either could break them.

</details>

## Behind the curtain

cathouse copies a prepared container, shares your project folder into it at the same path, and runs the
agent there. For T3 Code, a second, unmodified server runs next to your normal one, and small wrappers
send each chat's work into its container.

<details>
<summary><strong>How it fits together</strong></summary>

<br>

| File | What it does |
| --- | --- |
| `bin/claude` | T3 Code runs this as Claude. It starts the real one inside the chat's container. |
| `bin/codex` | T3 Code shares one Codex connection between chats. This routes each chat to its own Codex, inside its container. |
| `shell/bash` | T3 Code runs this as its shell, so a chat's terminals open inside its container. |
| `bin/cathouse` | Creates, starts, stops and removes containers, and runs things in them. |
| `bin/cathouse-ports` | Makes dev servers inside containers show up in T3 Code, under the right chat. |
| `install.sh` | Prepares the system, then runs `setup.sh`. |
| `setup.sh` | Builds the base container and sets up the services. |

Containers are copy-on-write copies of one base container, so a new one takes seconds and starts out
using little disk. Other chats' worktrees are visible but read-only, because `git worktree prune`
would otherwise unregister them.

If a container can't start, the session fails with an error. It never falls back to running on
your computer.

</details>

<details>
<summary><strong>Running the tests</strong></summary>

<br>

`test/e2e.sh` runs real T3 Code, Claude Code and Codex against a stand-in model. It creates and
deletes containers, so use a disposable machine with both agents pointed at `test/mock_model.py`.

Tested with T3 Code 0.1.17, Claude Code 2.1.358, Codex 0.180.0 and Incus 6.0.5, on Ubuntu 26.04.
In a load test with the stand-in model, a 128 GB computer ran 78 T3 Code chats at once inside a virtual machine.

</details>

## License

[MIT](LICENSE)
