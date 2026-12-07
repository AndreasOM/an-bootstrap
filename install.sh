#!/bin/sh

# Sets up a fresh machine from your private dotfiles repository on GitHub:
# creates an ssh key for your account, waits until you have added it on
# GitHub, clones the repository with its submodule and runs its bootstrap.
#
#     install.sh OWNER/REPO [ACCOUNT [DIR]]
#
# ACCOUNT is the GitHub login that can read the repository, default OWNER.
# DIR is where it goes, default ~/.dotfiles.

set -eu

# The classical key exchanges to remove: towards GitHub only post-quantum
# ones. Keep in sync with bootstrap.sh.
GITHUB_KEX="-curve25519*,ecdh*,diffie-hellman*"

say()  { printf '%s\n' "$1"; }
fail() { printf 'install: %s\n' "$1" >&2; exit 1; }

# ask QUESTION: the answer comes from the terminal, also when this script
# itself arrives on stdin
ask() {
    printf '%s ' "$1" > /dev/tty
    read -r answer < /dev/tty
}

main() {
    [ $# -ge 1 ] || fail "usage: install.sh OWNER/REPO [ACCOUNT [DIR]]"
    repo=${1%.git}
    case "$repo" in
        */*/*|/*|*/|*[!A-Za-z0-9._/-]*) fail "not OWNER/REPO: $1" ;;
        */*) ;;
        *) fail "not OWNER/REPO: $1" ;;
    esac
    account=${2:-${repo%%/*}}
    case "$account" in
        ""|*[!A-Za-z0-9-]*) fail "not a GitHub login: $account" ;;
    esac
    dir=${3:-"$HOME/.dotfiles"}

    [ "$(uname -s)" = "Darwin" ] || fail "macOS only"
    [ -e /dev/tty ] || fail "needs a terminal"
    if ! xcode-select -p >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
        fail "git is missing, run: xcode-select --install   and then this again"
    fi

    key="$HOME/.ssh/id_github_$account"
    ssh_command="ssh -i $key -o IdentitiesOnly=yes -o 'KexAlgorithms=$GITHUB_KEX' -F /dev/null"

    if [ -e "$dir/.git" ]; then
        say "$dir is already there, not cloning"
    else
        [ ! -e "$dir" ] || fail "$dir exists and is not a git repository"

        if [ ! -f "$key" ]; then
            ask "Create ssh key $key for $account? [Y/n]"
            case "$answer" in
                ""|[yY]*) ;;
                *) fail "no key, nothing done" ;;
            esac
            mkdir -p "$HOME/.ssh"
            chmod 700 "$HOME/.ssh"
            ssh-keygen -q -t ecdsa -b 384 -C "$account" -f "$key" < /dev/tty
        fi
        [ -f "$key.pub" ] || fail "$key.pub is missing"

        say ""
        say "Add this key on GitHub, signed in as $account, as an authentication key:"
        say "    https://github.com/settings/ssh/new"
        say ""
        cat "$key.pub"
        say ""
        ask "Press return when it is added."

        GIT_SSH_COMMAND="$ssh_command" git clone --recurse-submodules \
            "git@github.com:$repo.git" "$dir" \
            || fail "clone failed; when the key is added, run this again"
    fi

    if [ -x "$dir/bootstrap.sh" ]; then
        bootstrap="$dir/bootstrap.sh"
    else
        bootstrap="$dir/an-bootstrap/bootstrap.sh"
        if [ ! -f "$bootstrap" ]; then
            GIT_SSH_COMMAND="$ssh_command" git -C "$dir" submodule update --init
        fi
    fi
    [ -f "$bootstrap" ] || fail "no bootstrap.sh in $dir"

    say ""
    say "Running $bootstrap"
    exec "$bootstrap" < /dev/tty
}

main "$@"
