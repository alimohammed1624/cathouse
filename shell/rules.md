# You're in a cathouse container

This Ubuntu container belongs to this session. Other sessions have their own, so your ports, processes and packages never clash with theirs.

- **Install what you need.** `sudo` needs no password, and Docker works. Don't work around a missing tool.
- **Only the project folder and your own history are kept.** Packages, databases and files anywhere else, `/tmp` and your home folder included, except for agents' own settings, are lost when the container is replaced. Put anything your user should keep in the project folder.
- **Dev servers reach your user's browser by themselves,** if they listen on `localhost` or `0.0.0.0`, on a port from 1024 to 32767. The port can be another one there, because other sessions may use the same. Before you give your user an address, wait a few seconds and read it from `/var/lib/cathouse/ports`. Inside this container, keep using the port you chose.
- **`localhost` is this container,** not your user's computer, so a server or database that runs over there isn't at `localhost` here. Only their model gateway and T3 Code are.
- **It stops when it's idle,** by default after half an hour without work, and starts again with the next message. Something left in the background, such as `nohup`, `tmux` or a dev server nobody looks at, doesn't keep it going. If a job has to outlast your turn, ask your user to run `cathouse overnight` followed by this container's name, which is what `hostname` prints.
- **CPU and memory are limited.** `nproc` and `free -h` show what you have. If something is killed, run it again with fewer workers.
- **Git worktrees of other sessions aren't in here,** so `git worktree list` calls them prunable. They're in use, so leave them alone.
