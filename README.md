<h1 align="center">cathouse</h1>

<p align="center"><strong>A house of ill repute for well-behaved agents.</strong></p>

<p align="center">Every <a href="https://github.com/pingdotgg/t3code">T3 Code</a> chat gets a room of its own. When it's over, the room is gone, but the chat remembers everything.</p>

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

cathouse runs each T3 Code chat in its own [Incus](https://linuxcontainers.org/incus/) container,
while T3 Code still shows a single machine.

- **No sharing.** Each chat has its own ports, processes, packages, databases and Docker. Two chats
  can both use port 3000.
- **No clean-up.** Start a chat and its container appears. Archive the chat and it's removed.
- **No hard feelings.** History lives outside the containers, so you can reopen an old chat and carry
  on in a fresh one.
- **No new app to learn.** You do everything in T3 Code, which stays unmodified.

## The menu

You won't need these day to day, but they're there when you want them.

| Command | For the shy | What it does |
| --- | --- | --- |
| `cathouse lineup` | `ls` | Shows who's in tonight |
| `cathouse turnon <chat> [folder]` | `start` | Starts a chat's container |
| `cathouse slipinto <chat>` | `shell` | Opens a shell inside it |
| `cathouse allnighter <chat> [off]` | `keep` | Keeps it going, even when idle |
| `cathouse pullout <chat>` | `stop` | Stops it |
| `cathouse roundtwo <chat>` | `fresh` | Same chat, fresh container |
| `cathouse kickout <chat>` | `rm` | Removes the container and keeps the chat |
| `cathouse changethesheets` | `clean` | Cleans up. Runs by itself every minute. |

`<chat>` is a name from `cathouse lineup`, or a T3 Code thread ID.

## Install

You need Ubuntu, [T3 Code](https://github.com/pingdotgg/t3code) 0.1.17 or newer as the `t3` command,
and [Claude Code](https://code.claude.com/docs). Codex is optional; install it first if you want it.

```sh
curl -fsSL https://raw.githubusercontent.com/alimohammed1624/cathouse/main/install.sh | sh
```

The installer lists any system changes and asks before using sudo. It then asks for your
[CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI) address and key, and finishes with a
link that connects T3 Code. It takes about four minutes. Run it again to upgrade.

<details>
<summary><strong>What it changes on your computer</strong></summary>

<br>

- Installs Incus and a few small tools, if they're missing.
- Sets up Incus, if it isn't already, with up to 15 GB of disk for containers.
- Adds you to the `incus-admin` group, which is **equivalent to root access**.
- Keeps your user services running after you log out.
- Adds a firewall rule if you use Docker or ufw, so containers can get online.
- Runs a second T3 Code server on port 3780, next to your normal one. Its data is in
  `~/.t3-cathouse`.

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

This removes the services and every chat's container. Your chat history stays in `~/.t3-cathouse`.

```sh
systemctl --user disable --now cathouse cathouse-ports cathouse-clean.timer
incus list '^cathouse-' -c n -f csv | xargs -r -n1 incus delete -f
```

</details>

## First night

1. In T3 Code, open **Settings → Environments → Add environment** and paste the link from the
   installer. A new machine appears.
2. Press **Ctrl+K**, choose **Add project → Git URL** and paste a repo's address.
3. Say something. The chat gets its own Git worktree and container, and starts working.

Dev servers show up in T3 Code under the chat that started them. If two chats use the same port, the
second gets the next free number, so go by what T3 Code shows rather than what the agent says.

## The morning after

| | Container stopped | Chat archived | Chat deleted |
| --- | --- | --- | --- |
| Chat history | Kept | Kept | Gone |
| Packages, databases and files outside the project | Kept | **Gone** | **Gone** |

Project files live in a Git worktree outside the container, managed by T3 Code. Push anything you
care about.

Containers stop after 30 idle minutes and start again with your next message. An open terminal, a
preview in use or an `allnighter` keeps one going.

## House rules

- **Three at a time.** Each container gets up to 2 CPUs, 2 GB of memory and 10 GB of disk. When the
  house is full, the longest-idle one is stopped to make room. Change this in
  `~/.config/cathouse/env`, then run `systemctl --user restart cathouse`.
- **Everyone gets their own worktree.** A chat set to use the project's current checkout is refused.
- **Push from T3 Code.** Your GitHub login isn't passed into containers, so use T3 Code's Git menu.
- **Thin walls.** This keeps chats out of each other's way, but it is **not a security boundary**.
  Every container can read your model key, the project's Git data and the shared agent history. Use a
  key you can revoke.

<details>
<summary><strong>The fine print</strong></summary>

<br>

- Use the Claude and Codex providers the installer sets up. Ones you add yourself can bypass cathouse.
- Codex chats don't get automatic titles.
- Chats in the same project share its Git branches and settings, as T3 Code worktrees normally do.
- Files an agent creates with `sudo` inside the project folder belong to root on your computer too.
- T3 Code's file viewer, Git actions and browser run outside the containers.
- Cleanup reads T3 Code's internal database, and Codex support relies on how T3 Code and Codex talk
  to each other. An update to either could break them.

</details>

## Behind the curtain

A second, unmodified T3 Code server runs next to your normal one, and small wrappers send each chat's
work into its container.

<details>
<summary><strong>How it fits together</strong></summary>

<br>

| File | What it does |
| --- | --- |
| `bin/claude` | T3 Code runs this as Claude. It starts the real one inside the chat's container. |
| `bin/codex` | T3 Code shares one Codex connection between chats. This routes each chat to its own Codex, inside its container. |
| `shell/bash` | T3 Code runs this as its shell, so a chat's terminals open inside its container. |
| `bin/cathouse` | Creates, starts, stops and removes containers. |
| `bin/cathouse-ports` | Makes dev servers inside containers show up in T3 Code, under the right chat. |
| `install.sh` | Prepares the system, then runs `setup.sh`. |
| `setup.sh` | Builds the base container and sets up the services. |

Containers are copy-on-write copies of one base container, so a new one takes seconds and starts out
using little disk. Other chats' worktrees are visible but read-only, because `git worktree prune`
would otherwise unregister them.

If a chat's container can't start, the chat fails with an error. It never falls back to running on
your computer.

</details>

<details>
<summary><strong>Running the tests</strong></summary>

<br>

`test/e2e.sh` runs real T3 Code, Claude Code and Codex against a stand-in model. It creates and
deletes containers, so use a disposable machine with both agents pointed at `test/mock_model.py`.

Tested with T3 Code 0.1.17, Claude Code 2.1.358, Codex 0.180.0 and Incus 6.0.5, on Ubuntu 26.04.

</details>

## License

[MIT](LICENSE)
