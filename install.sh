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

# GitHub's ssh host keys, as published in its documentation under "GitHub's
# SSH key fingerprints". Stored before the first connection, so that ssh
# checks the server instead of asking you to.
GITHUB_HOST_KEYS="github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
github.com ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg="

say()  { printf '%s\n' "$1"; }
fail() { printf 'install: %s\n' "$1" >&2; exit 1; }

# ask QUESTION: the answer comes from the terminal, also when this script
# itself arrives on stdin
ask() {
    printf '%s ' "$1" > /dev/tty
    read -r answer < /dev/tty
}

# Host keys already known for github.com are left alone.
store_github_host_keys() {
    known="$HOME/.ssh/known_hosts"
    if ssh-keygen -F github.com -f "$known" >/dev/null 2>&1; then
        return 0
    fi
    mkdir -p "$HOME/.ssh"
    chmod 700 "$HOME/.ssh"
    printf '%s\n' "$GITHUB_HOST_KEYS" >> "$known"
    say "Stored GitHub's ssh host keys in $known"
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
    ( : < /dev/tty ) 2>/dev/null || fail "needs a terminal"
    if ! xcode-select -p >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
        fail "git is missing, run: xcode-select --install   and then this again"
    fi

    key="$HOME/.ssh/id_github_$account"
    ssh_command="ssh -i $key -o IdentitiesOnly=yes -o 'KexAlgorithms=$GITHUB_KEX' -F /dev/null"

    store_github_host_keys

    if [ -e "$dir/.git" ]; then
        say "$dir is already there, not cloning"
    else
        [ ! -e "$dir" ] || fail "$dir exists and is not a git repository"

        # A key from an earlier run may be on GitHub already: then the
        # repository can be read, and there is nothing to add.
        key_works=no
        if [ -f "$key" ]; then
            if GIT_SSH_COMMAND="$ssh_command" \
                git ls-remote "git@github.com:$repo.git" HEAD \
                < /dev/null >/dev/null 2>&1; then
                key_works=yes
                say "GitHub accepts $key for $repo"
            fi
        else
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

        if [ "$key_works" = no ]; then
            say ""
            say "Add this key on GitHub, signed in as $account, as an authentication key:"
            say "    https://github.com/settings/ssh/new"
            say ""
            cat "$key.pub"
            say ""
            ask "Press return when it is added."
        fi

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
