# an-bootstrap

The generic half of a dotfiles setup: one script that gives every client
folder its own git identity, ssh key and GitHub account, and keeps a machine
that way. Your private dotfiles repository holds the specific half and uses
this one as a submodule.

A foundation to fork, not a supported product. macOS only. The step list is
fixed: read the script, change what does not fit.

## What it does

`bootstrap.sh` can be run again at any time. Each step looks at what it finds
and reports `[Already Done]`, `[Added]`, `[Fixed]`, `[Check]`, `[Skipped]`,
`[Warning]` or `[Failed]`. It asks before creating keys, logging in or
touching a shell file.

- Git identities: name and email per client folder, generated from
  `identities.conf`. Outside configured folders commits fail instead of going
  out under a guessed email.
- ssh keys: one per GitHub account, `~/.ssh/id_github_<login>` (ECDSA-384),
  uploaded to that account. Git offers exactly that key in the account's
  folders and none elsewhere.
- ssh towards github.com: post-quantum key exchange only, no key offered by
  default.
- Includes: your `git/.gitconfig` in `~/.gitconfig`, your `ssh/config` and the
  github.com block in `~/.ssh/config`. File modes below `~/.ssh` are checked.
- GitHub: weak keys still registered, organisations that reject a new key or
  want it authorised for SSO, the default account of plain `gh`.
- `mgh`: a GitHub login per client folder, and optionally `alias gh=mgh`.

`scripts/check-github-ssh.sh` checks the key exchange and login towards GitHub
by itself.

## Requirements

- macOS with git and OpenSSH recent enough for a post-quantum key exchange.
- [`gh`](https://cli.github.com), the GitHub CLI. Without it the default
  account step is skipped.
- [`mgh`](https://github.com/AndreasOM/multi-gh), 0.1.0 or later: `gh` with
  one account per folder. Built with cargo, see its README. Without it the
  per-folder login steps are skipped, everything else still runs.

## Layout

The script takes the directory above its own as your dotfiles repository:

```
~/.dotfiles/
    an-bootstrap/       this repository, as a submodule
    identities.conf     who you are where
    git/.gitconfig      your git config
    ssh/config          your ssh config
```

## Setup

In your dotfiles repository:

```sh
git submodule add git@github.com:AndreasOM/an-bootstrap.git an-bootstrap
cp an-bootstrap/identities.conf.example identities.conf
```

Edit `identities.conf`; the format is described at the top of the example.
Replace the made-up entries with yours and delete the `[template]` section:
while it is there, `bootstrap.sh` stops before doing anything.

Add to your `git/.gitconfig`:

```
[user]
    useConfigOnly = true

[include]
    path = ../an-bootstrap/git/gitconfig

[include]
    path = ~/.config/dotfiles/git/identities.gitconfig
```

The first and the last block repeat what the included file sets. Keep them:
git skips a missing include silently, and with an empty submodule folder
there would be neither the guard nor the key to fetch the submodule with.

Then run:

```sh
./an-bootstrap/bootstrap.sh
```

## A fresh machine

Once your dotfiles repository is on GitHub, with your own entries in
`identities.conf`, a new machine needs one line:

```sh
curl -fsSL https://raw.githubusercontent.com/AndreasOM/an-bootstrap/main/install.sh | sh -s -- OWNER/REPO
```

`install.sh` stores GitHub's ssh host keys, creates an ssh key for your
account, waits until you have added it on GitHub, clones the repository to
`~/.dotfiles` and runs its bootstrap.
Read it first. Other account or folder: `OWNER/REPO ACCOUNT DIR`.

## What it writes

- `~/.gitconfig`: one include of your `git/.gitconfig`.
- `~/.ssh/config`: two `Include` lines at the top.
- `~/.ssh/id_github_<login>` and `.pub`: new keys, after asking.
- `~/.config/dotfiles/`: generated git config and state. Do not edit.
- `<client folder>/.mgh.toml`: written by `mgh auth login`.
- `~/.zshrc` or `~/.bash_profile`: `alias gh=mgh`, after asking.

Lines added to your own files sit below a `# added by ...` comment.

## AI disclosure

I am bad at writing documentation. So I had an AI question me about this
setup until what came out was good enough.

## License

MIT, see [LICENSE](LICENSE).
