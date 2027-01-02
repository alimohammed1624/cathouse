<h1 align="center">cathouse</h1>

<p align="center"><strong>A discreet establishment for well-behaved agents.</strong></p>

<p align="center">Every coding agent gets a room of its own. When it's over, the room is gone, but the agent remembers everything.</p>

| The menu | For short | What you get |
| --- | --- | --- |
| `cathouse lineup` | `ls` | See who's in tonight |
| `cathouse warmup` | `start` | Start a container |
| `cathouse entertain` | `run` | An agent and a folder, in a room of their own |
| `cathouse visit` | `shell` | Open a shell inside it |
| `cathouse keyhole` | `screen` | Watch what an agent does on its screen, and take over |
| `cathouse overnight` | `keep` | Keep it going, even when idle |
| `cathouse lightsout` | `stop` | Stop it |
| `cathouse freshenup` | `fresh` | Same session, fresh container |
| `cathouse checkout` | `rm` | Remove it, but keep your files and the agent's memory |
| `cathouse housekeeping` | `clean` | Clean up. Runs by itself every minute. |
| `cathouse frontdesk` | `ui` | Do all of this from a web page |
| `cathouse touchup` | `update` | Get the newest version. Runs by itself, too. |
| `cathouse mood` | `services` | See if the house is ready for company |
| `cathouse housecall` | `doctor` | Find out what's wrong, and how to fix it |
| `cathouse turnon` | `services start` | Start everything in the background |
| `cathouse turnoff` | `services stop` | Stop it all |
| `cathouse everynight` | `services enable` | Start by itself, whenever the computer does |
| `cathouse byappointment` | `services disable` | Only start when you ask |

<p align="center">
  <img alt="Demo: listing sessions in a terminal, running Claude in a new one, then keeping one session on and stopping another from the web page" src="docs/demo.gif" width="860">
</p>

<p align="center">
  <img alt="Status: early prototype" src="https://img.shields.io/badge/status-early%20prototype-e0a800?style=flat-square">
  <img alt="Platforms: macOS, Ubuntu and Arch Linux" src="https://img.shields.io/badge/platform-macOS%20%7C%20Ubuntu%20%7C%20Arch-informational?style=flat-square">
  <img alt="Agents: Claude Code, Codex, Pi and OpenCode" src="https://img.shields.io/badge/agents-Claude%20Code%20%7C%20Codex%20%7C%20Pi%20%7C%20OpenCode-8a5cf6?style=flat-square">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-3d7b46?style=flat-square"></a>
</p>

<p align="center">
  <a href="#install"><strong>Install</strong></a> ·
  <a href="#first-night">First night</a> ·
  <a href="#the-morning-after">The morning after</a> ·
  <a href="#house-rules">House rules</a> ·
  <a href="#the-front-desk">The front desk</a> ·
  <a href="#room-service">Room service</a> ·
  <a href="#behind-the-curtain">Behind the curtain</a>
</p>

## Why

Run a few coding agents at once and they start to fight over ports, databases and packages. cathouse
gives each one its own disposable Linux container.

- **No sharing.** Each has its own ports, processes, packages, databases and Docker. They can all use
  port 3000.
- **No clean-up.** Containers appear when you need them and stop when idle.
- **No hard feelings.** Your files and the agent's history live outside, so you can throw a container
  away and carry on in a fresh one.
- **No strings attached.** Your agents run unmodified, from the terminal or from an app.

## Install

You need a Mac with [Docker Desktop](https://docs.docker.com/desktop/setup/install/mac-install/) or an
Ubuntu or Arch Linux computer, and [Claude Code](https://code.claude.com/docs), [Codex](https://github.com/openai/codex),
[Pi](https://pi.dev) or [OpenCode 2](https://opencode.ai). Run the installer again if you add one later.

```sh
curl -fsSL https://raw.githubusercontent.com/alimohammed1624/cathouse/main/install.sh | sh
```

The installer lists what it will change and asks first. Then it asks how your agents reach their
models: a Claude or ChatGPT plan, an API key, or your own router or proxy, such as
[CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI). One at `localhost` works too, with or without a key. It takes a few
minutes. After that, cathouse [updates itself](#staying-fresh).

Pi and OpenCode use the same API key or proxy. They can't use a Claude or ChatGPT plan you signed in to for
Claude Code or Codex, because the providers don't allow that.

<details>
<summary><strong>What it changes on your computer</strong></summary>

<br>

**On a Mac**

- Keeps agent history and settings in a Docker volume. Where this page says `~/.t3-cathouse`, that's inside it.
- Runs one Docker container called `cathouse`, which starts whenever Docker does. It's privileged and
  can read and change files in your home folder, but each session only gets its own project folder.
- Uses up to 15 GB of disk for sessions, inside Docker.
- Uses ports 3780, 3781 and 3800–3849, on your Mac only. Dev servers in sessions appear on the last
  group.
- Adds the `cathouse` command to `~/.local/bin`, and a background item to `~/Library/LaunchAgents` that looks for new versions.

**On Ubuntu or Arch**

- Installs Incus and a few small tools, if they're missing.
- Sets up Incus, if it isn't already, with up to 15 GB of disk for containers.
- Adds you to the `incus-admin` group, which is **equivalent to root access**.
- Keeps your user services running after you log out.
- Raises three Linux limits, because the defaults only allow about eight containers.
- Adds a firewall rule if you use Docker or ufw, so containers can get online.
- If you have T3 Code, runs a second server on port 3780, next to your normal one.
- Runs a small settings page on port 3781, reachable only from this computer.
- Asks GitHub for new versions every two hours, and installs them.
- Downloads Chrome from Google and a few packages from Ubuntu into the container that sessions are copied from, for their screens.
- Keeps agent history and settings in `~/.t3-cathouse`.
- Keeps itself in `~/.local/share/cathouse`. If your Codex or Node can't run in the containers, it gets its own
  copies there, up to 700 MB.
- On Arch, sets aside user IDs for containers in `/etc/subuid` and `/etc/subgid`, as Ubuntu does by itself.

</details>

<details>
<summary><strong>Installer options and reading the script first</strong></summary>

<br>

| Variable | Effect |
| --- | --- |
| `CATHOUSE_YES=1` | Don't ask any questions |
| `CATHOUSE_POOL=30GiB` | Let containers use more disk in total. Only applies when Incus isn't set up yet. |
| `CATHOUSE_T3=/path/to/t3` | Use this T3 Code instead of `~/.local/bin/t3`. Not on a Mac. |
| `CATHOUSE_REF=main` | Install a specific branch, tag or commit |
| `CATHOUSE_DESKTOP=off` | Leave out the screen and Chrome, which take about 1.2 GB, once for all sessions |
| `CATHOUSE_FRESH_BASE=1` | Give new sessions up-to-date packages. Upgrading doesn't do that by itself. |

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

```sh
curl -fsSL https://raw.githubusercontent.com/alimohammed1624/cathouse/main/uninstall.sh | sh
```

It asks first, then removes the services, every container and the keys you saved. It also asks whether to
delete agent history. Your projects and chats' working copies always stay, and so do Docker and Incus.

</details>

## First night

```sh
cathouse entertain ~/code/my-app claude
```

Swap `claude` for `codex`, `pi`, `opencode` or any other command. Leave it out and you get a shell.

Pi and OpenCode use your API keys or gateway. For a gateway, pick a `cathouse-anthropic` or
`cathouse-openai` model. Claude and ChatGPT plan sign-ins stay with their own agents. To sign in
separately, use Pi's `/login` in a room or run `cathouse entertain ~/code/my-app opencode auth login`.
With none of these, OpenCode starts on its own free hosted model.
Settings and history stay in `~/.t3-cathouse/pi` and `~/.t3-cathouse/opencode`.

A folder always gets the same container. Claude Code and Codex can use it together, and so can Pi and
OpenCode, but not one of each at the same moment. To run several agents on one project, give each its own Git
worktree, beside the project instead of inside it: two running sessions can't have the same files open.
The other commands take the same folder, or a session name from `cathouse lineup`:

```sh
cathouse visit ~/code/my-app
```

If an agent starts a dev server, open it in your browser as usual. When two sessions use the same port, the
second gets the next free one. `cathouse lineup` shows each session's addresses, and agents can look theirs up. This covers ports 1024 to
32767, where dev servers normally are. On a Mac, the addresses run from 3800 to 3849.

### A screen of its own

Every session can have a desktop with Chrome, so an agent can click through what it builds. Ask it to "check it in the browser", or to
"open the app on your screen". It starts when it's first used, and costs nothing until then.

```sh
cathouse keyhole ~/code/my-app
```

That prints a link to watch it in your browser, and an address and password for a VNC app, which can control it right away. **Take over** gives you the mouse and keyboard, for
example to sign in to a site, so you never paste a password into a chat. Sign-ins last as long as the container. In the front desk, it's under
the **···** of a session.

Sessions made before cathouse had screens need a `cathouse freshenup` first. To do without, switch it off in `cathouse frontdesk`, or
install with `CATHOUSE_DESKTOP=off`. The next update then takes Chrome out of new sessions too.

## The morning after

| | Container stopped | Container removed |
| --- | --- | --- |
| Project files and agent history | Kept | Kept |
| Packages, databases and files outside the project | Kept | **Gone** |

`cathouse lineup` shows which sessions are working, in use or idle, and `cathouse lineup --json` is the same for scripts. It also shows how much disk each container uses, which is what you get back when you check it out. `checkout` and
`freshenup` ask first when you type them. Scripts aren't asked, and neither are you with `--yes`.

Containers stop after 30 idle minutes and start again when you next use them. An open terminal, a
running command, a preview in use or an `overnight` keeps one going. Something left in the background, such as
`nohup` or `tmux`, doesn't, so use `overnight` for that.

## Closing time

cathouse keeps a few services running in the background: the T3 Code server, the front desk, housekeeping, and
the one that makes dev servers reachable.

```sh
cathouse mood            # how they're doing
cathouse turnoff         # until you turn them on, or restart the computer
cathouse turnon
cathouse byappointment   # don't start by themselves any more
cathouse everynight      # do
```

`byappointment` doesn't stop what's running and `everynight` doesn't start it: they only decide what happens at the next
start. Turning everything off ends what agents are doing in T3 Code, but sessions in a terminal carry on. Running the
installer puts everything back on.

## When something's wrong

```sh
cathouse housecall            # checks everything, and says what to do
cathouse housecall --live     # also has each agent say one word, which uses a little of your plan
cathouse housecall --report   # the same as text for an issue, without addresses, names or keys
```

`NO` marks what's wrong, and `-` what's only good to know, such as an agent you don't use. It changes nothing and sends nothing about you. With an API key or gateway it asks for the list of models, which is free. The installer does the
same check at the end.

## Staying fresh

cathouse looks for a new [release](https://github.com/alimohammed1624/cathouse/releases) every two hours and installs it when no chat is
working. If the new version doesn't work, the old one comes back, and `cathouse mood` says so. Services you turned off stay off, and
it never uses `sudo`: a version that needs more than that waits for you to run `cathouse touchup`.

To update right now, run `cathouse touchup`. To decide for yourself, switch it off in `cathouse frontdesk`, or set
`CATHOUSE_AUTO_UPDATE=off` in `~/.config/cathouse/env`. A version you picked with `CATHOUSE_REF` is never replaced by itself. Terminal
sessions carry on through an update. Your agents aren't updated with it.

Updating by itself means trusting whoever publishes the releases with your computer, as much as running the installer does.

## House rules

- **Limited capacity.** Each container gets up to 2 CPUs, 2 GB of memory and 10 GB of disk. When the
  house is full, the longest-idle one is stopped to make room. Change this with
  `cathouse frontdesk`.
- **Limited storage.** All containers share one pool of disk, 15 GB unless you chose otherwise. From 80% full, `cathouse lineup` and the
  front desk say so, and what to remove. `lineup` also gives the command that makes the pool larger, if yours can grow.
- **They bring your card.** If you're signed in to GitHub with `gh`, agents can push, open pull requests and use `gh` as you.
  They can do anything else that login allows too, such as deleting repositories.
- **And your variables.** Whatever your shell has set goes along, such as `NPM_TOKEN` or `DATABASE_URL`. What only makes sense
  on this computer doesn't: paths, sockets, display settings, and the model keys that cathouse handles itself.
  Switch off either in `cathouse frontdesk`, or with `CATHOUSE_PASS_GITHUB=off` or `CATHOUSE_PASS_ENV=off` in `~/.config/cathouse/env`.
- **No signatures.** Agents commit with your Git name and email, but your signing keys stay outside. Their commits are unsigned, and
  fail if the repository's own settings require signing.
- **Look, but knock first.** A session's screen is only reachable from this computer, and needs a password. That's in its link, so your browser's history has it too, but it changes every time
  it starts. The agent can read it, and see what you do there.
- **Thin walls.** This keeps agents out of each other's way, but it is **not a security boundary**.
  Every container can read your model key, GitHub login and variables, the project's Git data and the shared agent history. Use
  keys you can revoke.

<details>
<summary><strong>The fine print</strong></summary>

<br>

- An agent gets your variables when it starts. In T3 Code they come from your login shell, read again every ten minutes. On a Mac, they're the
  ones from the last time you used `cathouse` in a terminal. An address at `localhost` means the container in there, not your computer.
- `gh` is only in containers made after an upgrade. `cathouse freshenup` brings it to an older session.
- What a session can see is decided when it's made, and again when you freshen it: the whole Git repository its
  folder is in, or just the folder.
- Sessions in the same project share its Git branches and settings, as Git worktrees normally do.
- Repositories made with `git clone --shared` don't work in a session, because their files are elsewhere.
- On a Mac, Docker Desktop needs a paid plan at larger companies, and only projects inside your home folder work.
- On Linux, files an agent creates with `sudo` inside the project folder belong to root on your computer too.

</details>

## The front desk

Not a terminal person? `cathouse frontdesk` opens a page where you can manage sessions, sign in to your
models and set limits. New sessions start in T3 Code or a terminal.

<p align="center">
  <img alt="The front desk page, with three sessions, health, model access and limits" src="docs/front-desk.png" width="820">
</p>

It's only reachable from the computer cathouse runs on, and it never shows a saved key again.

## Room service

Prefer an app to a terminal? cathouse plugs into [T3 Code](https://github.com/pingdotgg/t3code). Every
chat gets its own container automatically, and they all show up as a single machine.

<p align="center">
  <img alt="Three chats running in cathouse containers in T3 Code, with one chat's dev server listed beside it" src="docs/t3-code.png" width="900">
</p>

1. Install T3 Code 0.1.17 or newer as the `t3` command, then run the cathouse installer. It finishes
   with a link.
2. In T3 Code, open **Settings → Environments → Add environment** and paste the link. It shows up under your
   computer's name.
3. Press **Ctrl+K**, choose **Add project → Git URL** and paste a repo's address.
4. Say something. The chat gets its own Git worktree and container, and starts working. Chats without a
   project work too, in a folder of their own.

**Just passing through?** For a repo you don't want to keep around, start a chat with **No project** and begin with its link:

> github.com/owner/repo fix the login bug

cathouse clones it before the agent starts, and nothing else needs setting up. When you're done, settle the chat
and the clone goes with its container about a minute later. See [Good to know](#room-service) for what happens to unpushed work.

Archive or delete a chat and its container goes. A deleted chat disappears from T3 Code, but the agent's own
transcript stays in `~/.t3-cathouse` with the others. T3 Code asks separately whether to delete the chat's
worktree.

<details>
<summary><strong>Good to know</strong></summary>

<br>

- Dev servers show up under the chat that started them. If two chats use the same port, the second
  gets the next free number. Agents are told to look that up, but if one gets it wrong, go by what the app shows.
- Each chat needs its own worktree, which is the default. A chat set to use the project's current
  checkout is refused, and so is one in a project that isn't a Git repository.
- Use the providers the installer sets up. Ones you add yourself can bypass cathouse.
- **Settling or deleting a chat that began with a repo link deletes its clone, including work you didn't push.** If T3 Code or
  an agent settles it, for example after a quiet week or a merged pull request, a clone with uncommitted changes, a stash or
  unpushed commits is kept, and `cathouse lineup` says why. Delete the chat to let go of it. Archiving keeps it too. Ignored files don't
  count as work. Carry on in a settled chat and it gets a new clone, so its empty folder stays until you delete the chat.
- Only the link in a chat's first message counts, and only without a project. It's read by plain code, not by a model. Links to GitHub, GitLab,
  Bitbucket and Codeberg work, and so does any address ending in `.git`. A link to a branch opens that branch. Private repos need a Git login on
  this computer that works without asking: a saved password or token, or an SSH key.
- T3 Code has no Git menu in a chat without a project. Ask the agent to open a pull request instead. T3 Code pushes the branch with your
  own login and shows the pull request beside the chat.
- On a Mac, private repos and pushing need `gh` on the Mac, signed in.
- Push from the app's Git menu in other chats. The file viewer, Git actions and browser run outside the containers. On a Mac,
  ask the agent to push and open the pull request instead, as the menu has no `gh` there.
- With Codex installed, T3 Code uses it for every chat's automatic title and branch name. That doesn't work here,
  so each new chat warns that its branch couldn't be renamed. It's harmless.
- If your router or proxy started after T3 Code, Pi and OpenCode have no models at first. They come back by
  themselves within about five minutes while T3 Code is open, or at once with **Refresh provider status** in T3 Code's settings.
- Cleanup reads T3 Code's internal database, and the wrappers rely on how T3 Code talks to each
  agent. An update could break them. OpenCode 1.x uses a different protocol and isn't supported.
- cathouse is unofficial and not affiliated with T3 Code. Report cathouse problems here, not upstream.

</details>

## Behind the curtain

cathouse copies a prepared container, shares your project folder into it at the same path, and runs the
agent there. Apps connect through small wrappers that send each session's work into its container.

<details>
<summary><strong>How it fits together</strong></summary>

<br>

| File | What it does |
| --- | --- |
| `bin/cathouse` | Creates, starts, stops and removes containers, and runs things in them. |
| `bin/claude` | T3 Code runs this as Claude. It starts the real one inside the chat's container. |
| `bin/codex` | T3 Code shares one Codex connection between chats. This routes each chat to its own Codex, inside its container. |
| `bin/pi` | Runs Pi and T3 Code's permission checks in the chat's container. |
| `bin/opencode` | Routes T3 Code's requests and events to one OpenCode 2 server per chat. |
| `bin/agent` | Gives Pi and OpenCode their settings, history and gateway models. |
| `shell/git` | Git inside containers. Stops one session from unregistering another's worktree. |
| `shell/rules.md` | What every agent is told about its container: what's kept, which address a dev server has, and when it stops. |
| `shell/codex-hooks.toml`, `shell/codex-hook` | How Codex gets that, on top of your own instructions. |
| `shell/desktop` | The `desktop` command inside containers: turns the screen on, and lets an agent look, click and type. |
| `shell/screen.html` | The page to watch a screen on, and take over. |
| `shell/codex` | Codex inside containers. Gives it your gateway, however it's started. |
| `shell/bash` | T3 Code runs this as its shell, so a chat's terminals open inside its container. |
| `bin/cathouse-update` | Installs new releases, and goes back if one doesn't work. |
| `bin/cathouse-ui`, `ui/` | The front desk page. Its fonts, DM Sans and IBM Plex Mono, are under the SIL Open Font License, which is next to them. |
| `bin/cathouse-ports` | Makes dev servers inside containers reachable from your browser, and show up in T3 Code under the right chat. |
| `install.sh` | Prepares the system, then runs `setup.sh`. |
| `setup.sh` | Builds the base container and sets up the services. |
| `uninstall.sh` | Takes it all away again. |

On a Mac, all of this runs in one Docker container, because the containers need Linux. `mac/` has its
image and the `cathouse` command that passes everything through.

Containers are copy-on-write copies of one base container, so a new one takes seconds and starts out
using little disk. A session can't see a project's other worktrees, so `git worktree prune` does nothing
inside a container: it would unregister them. That guards against accidents, not against an agent that's
determined to.

If a container can't start, the session fails with an error. It never falls back to running on
your computer.

</details>

<details>
<summary><strong>Running the tests</strong></summary>

<br>

`test/e2e.sh` runs real T3 Code and Claude Code, plus Codex, Pi and OpenCode if installed. It creates and
deletes containers, so use a disposable machine with both gateways pointed at `test/mock_model.py`.

Tested with T3 Code 0.1.17, Claude Code 2.1.358, Codex 0.180.0, Pi 1.11.0, OpenCode 2.6.7, on Ubuntu 26.04 with Incus 6.0.5
and Arch Linux with Incus 7.8.
The checks also pass on an M1 MacBook Air with 8 GB of memory, macOS 27.3 and Docker Desktop.
In a load test with the stand-in model, a 128 GB computer ran 78 sessions at once inside a virtual machine.

</details>

## License

[MIT](LICENSE)
