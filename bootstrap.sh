#!/bin/sh

set -eu

# The repository this directory sits in, and how it is written in config
# files: with ~ when it is inside the home directory.
DOTFILES=$(cd "$(dirname "$0")/.." && pwd)
case "$DOTFILES" in
    "$HOME"/*) DOTFILES_SHORT="~${DOTFILES#"$HOME"}" ;;
    *)         DOTFILES_SHORT="$DOTFILES" ;;
esac
ADDED_HEADER="# added by ~/.dotfiles/bootstrap.sh"

GREEN=$(printf '\033[32m')
YELLOW=$(printf '\033[33m')
RED=$(printf '\033[31m')
PINK=$(printf '\033[95m')
GREY=$(printf '\033[90m')
ORANGE=$(printf '\033[38;5;208m')
RESET=$(printf '\033[0m')

added()   { printf '%s[Added]%s %s\n' "$GREEN" "$RESET" "$1"; }
done_()   { printf '%s[Already Done]%s %s\n' "$GREEN" "$RESET" "$1"; }
check()   { printf '%s[Check]%s %s\n' "$YELLOW" "$RESET" "$1"; }
failed()  { printf '%s[Failed]%s %s\n' "$RED" "$RESET" "$1"; }
fixed()   { printf '%s[Fixed]%s %s\n' "$GREEN" "$RESET" "$1"; }
skipped() { printf '%s[Skipped]%s %s\n' "$GREY" "$RESET" "$1"; }
warn()    { printf '%s[Warning]%s %s\n' "$ORANGE" "$RESET" "$1"; }
# ask QUESTION: print a prompt (no newline) and read the answer into $answer
ask()     { printf '%s[Question]%s %s ' "$PINK" "$RESET" "$1"; read -r answer; }

# Towards GitHub only post-quantum (hybrid) key exchanges are allowed. Written
# as the classical ones to remove from ssh's defaults, not as the ones to keep:
# ssh refuses a config that names an algorithm it doesn't know, a removal list
# works with every version and leaves whatever post-quantum ones it has.
# Keep in sync with "Host github.com" in ssh/config beside this script. Quote
# it: it has "*".
GITHUB_KEX="-curve25519*,ecdh*,diffie-hellman*"

# pq_only LIST: true if the comma-separated key exchanges are all post-quantum
pq_only() {
    [ -n "$1" ] && ! printf '%s\n' "$1" | tr ',' '\n' | grep -Evq '^(mlkem|sntrup)'
}

# One empty file per account whose old ssh key GitHub no longer knows, written
# by check_github_keys. Not tracked: it records what this machine last saw.
RETIRED_DIR="$HOME/.config/dotfiles/ssh/retired"

# --- git: include shared config ---------------------------------------------

setup_git_include() {
    include="$DOTFILES_SHORT/git/.gitconfig"
    expanded="$DOTFILES/git/.gitconfig"

    if ! command -v git >/dev/null 2>&1; then
        failed "include git config (git not installed)"
        return 1
    fi

    if git config --global --get-all include.path 2>/dev/null \
        | grep -Fxq -e "$include" -e "$expanded"; then
        done_ "include git config"
    else
        git config --global --add include.path "$include"
        added "include git config"
    fi
}

# --- identities.conf ---------------------------------------------------------
#
# Who am I where: clients, extra folders and GitHub accounts. Read with git's
# own config parser. Case matters: names are used exactly as written there.

IDENTITIES="$DOTFILES/identities.conf"

# idv KEY: print a value from identities.conf (empty if unset)
idv() {
    git config -f "$IDENTITIES" --get "$1" 2>/dev/null || true
}

# id_sections TYPE: print the names of all [TYPE "<name>"] sections
id_sections() {
    git config -f "$IDENTITIES" --name-only --get-regexp "^$1\\." 2>/dev/null \
        | sed "s/^$1\\.\\(.*\\)\\.[^.]*\$/\\1/" | LC_ALL=C sort -u
}

# The example and the template carry a [template] section. While it is there
# nothing is done: keys and logins would be for the made-up accounts.
check_identities_edited() {
    if git config -f "$IDENTITIES" --get-regexp '^template\.' >/dev/null 2>&1; then
        check "identities.conf still holds the example entries: replace them with yours, remove its [template] section, run again"
        exit 1
    fi
}

# client_active CLIENT: true unless its status is skip (unknown values skip too)
client_active() {
    case "$(idv "client.$1.status")" in
        ""|active) return 0 ;;
        *) return 1 ;;
    esac
}

active_clients() {
    for c in $(id_sections client); do
        client_active "$c" && echo "$c"
    done
    return 0
}

# account_known ACCOUNT: true if a [github-account "ACCOUNT"] exists (exact case)
account_known() {
    id_sections github-account | grep -Fxq "$1"
}

# target_account SECTION: the github-account of client.X or folder.X, if known
target_account() {
    a=$(idv "$1.github-account")
    if [ -n "$a" ] && ! account_known "$a"; then
        return 1
    fi
    printf '%s\n' "$a"
}

# target_value SECTION FIELD: own value, else the account's default
target_value() {
    v=$(idv "$1.$2")
    if [ -z "$v" ]; then
        a=$(idv "$1.github-account")
        [ -n "$a" ] && v=$(idv "github-account.$a.$2")
    fi
    printf '%s\n' "$v"
}

# account_key ACCOUNT: the account's ssh key by convention (with ~)
account_key() {
    echo "~/.ssh/id_github_$1"
}

# old_account_key ACCOUNT: its key from before ECDSA-384 (with ~)
old_account_key() {
    if [ "$1" = "$(idv defaults.github-account)" ]; then
        echo "~/.ssh/id_ed25519"
    else
        echo "~/.ssh/id_ed25519_github_$1"
    fi
}

# account_keys ACCOUNT: the keys to offer (with ~), best first: the new key,
# then the old one, until GitHub no longer knows it (see RETIRED_DIR)
account_keys() {
    any=false
    for k in "$(account_key "$1")" "$(old_account_key "$1")"; do
        [ -f "$(expand_home "$k")" ] || continue
        if $any && [ -e "$RETIRED_DIR/$1" ]; then
            continue
        fi
        echo "$k"
        any=true
    done
    $any || account_key "$1"
}

expand_home() {
    printf '%s\n' "$1" | sed "s|^~|$HOME|"
}

# Where the client folders live: [defaults] work-dir, as written there (with ~)
# for config files, and expanded.
WORK_SHORT=$(idv defaults.work-dir)
WORK_SHORT=${WORK_SHORT:-"~/data/work"}
WORK_SHORT=${WORK_SHORT%/}
WORK=$(expand_home "$WORK_SHORT")

# ssh_command ACCOUNT: only ever offers that account's keys; none without one.
# A shell command line, as git runs it: it contains quotes.
ssh_command() {
    if [ -n "$1" ]; then
        echo "ssh$(account_keys "$1" | sed 's/^/ -i /' | tr -d '\n') -o IdentitiesOnly=yes -o 'KexAlgorithms=$GITHUB_KEX' -F /dev/null"
    else
        echo "ssh -o IdentityFile=none -o IdentitiesOnly=yes -o 'KexAlgorithms=$GITHUB_KEX' -F /dev/null"
    fi
}

# used_accounts: accounts of active clients and folders
used_accounts() {
    {
        for c in $(active_clients); do
            target_account "client.$c" 2>/dev/null || true
        done
        id_sections folder | while IFS= read -r f; do
            target_account "folder.$f" 2>/dev/null || true
        done
    } | grep -v '^$' | LC_ALL=C sort -u
}

# client_dir CLIENT: the client's folder, preferring the exact case
client_dir() {
    d=$(find "$WORK" -mindepth 1 -maxdepth 1 -type d -name "$1" 2>/dev/null | head -n 1)
    [ -n "$d" ] || d=$(find "$WORK" -mindepth 1 -maxdepth 1 -type d -iname "$1" 2>/dev/null | head -n 1)
    [ -n "$d" ] && printf '%s\n' "$d"
}

require_identities() {
    if [ ! -f "$IDENTITIES" ]; then
        failed "$IDENTITIES missing"
        return 1
    fi
    if ! git config -f "$IDENTITIES" --list >/dev/null 2>&1; then
        failed "$IDENTITIES can't be parsed, see: git config -f $IDENTITIES --list"
        return 1
    fi
}

# --- git: identities generated from identities.conf --------------------------
#
# git/.gitconfig includes GEN_DIR/identities.gitconfig. It and one file per
# client/folder are generated here; they are not tracked and never edited.

GEN_DIR="$HOME/.config/dotfiles/git"
GEN_HEADER="# generated by ~/.dotfiles/bootstrap.sh from identities.conf, do not edit"

# write_identity FILE SECTION: user and sshCommand for one client or folder
write_identity() {
    echo "$GEN_HEADER" > "$1"
    if ! account=$(target_account "$2"); then
        failed "${2#*.}: github-account \"$(idv "$2.github-account")\" not in identities.conf (case matters), ssh disabled"
        account=""
    fi
    name=$(target_value "$2" git-name)
    email=$(target_value "$2" git-email)
    if [ -z "$name" ] || [ -z "$email" ]; then
        check "${2#*.}: git-name or git-email missing in identities.conf"
    fi
    [ -n "$name" ] && git config -f "$1" user.name "$name"
    [ -n "$email" ] && git config -f "$1" user.email "$email"
    git config -f "$1" core.sshCommand "$(ssh_command "$account")"
}

# gen_label FILE: name of a generated file in the output
gen_label() {
    case "$(basename "$1" .gitconfig)" in
        identities) echo "includes" ;;
        client-*)   echo "for client $(basename "$1" .gitconfig | sed 's/^client-//')" ;;
        folder-*)   echo "for folder $(basename "$1" .gitconfig | sed 's/^folder-//')" ;;
    esac
}

setup_git_identities() {
    require_identities || return 0

    tmp=$(mktemp -d)
    main="$tmp/identities.gitconfig"
    echo "$GEN_HEADER" > "$main"

    for c in $(id_sections client); do
        if ! client_active "$c"; then
            note=$(idv "client.$c.note")
            skipped "client $c${note:+: $note}"
            continue
        fi
        write_identity "$tmp/client-$c.gitconfig" "client.$c"
        # gitdir/i: a folder whose case differs still gets its identity.
        git config -f "$main" --add "includeIf.gitdir/i:$WORK_SHORT/$c/.path" \
            "~/.config/dotfiles/git/client-$c.gitconfig"
    done

    id_sections folder > "$tmp/folders"
    while IFS= read -r f; do
        file="folder-$(printf '%s' "${f#\~/}" | tr -c 'A-Za-z0-9' '-' | sed 's/^-*//; s/-*$//').gitconfig"
        write_identity "$tmp/$file" "folder.$f"
        git config -f "$main" --add "includeIf.gitdir/i:${f%/}/.path" "~/.config/dotfiles/git/$file"
    done < "$tmp/folders"
    rm -f "$tmp/folders"

    mkdir -p "$GEN_DIR"
    changed=false
    for new in "$tmp"/*.gitconfig; do
        old="$GEN_DIR/$(basename "$new")"
        if [ ! -f "$old" ]; then
            cp "$new" "$old"
            added "git identity $(gen_label "$new")"
            changed=true
        elif ! cmp -s "$new" "$old"; then
            cp "$new" "$old"
            fixed "git identity $(gen_label "$new") (updated)"
            changed=true
        fi
    done
    # Our own generated files for clients/folders that are gone or skipped.
    for old in "$GEN_DIR"/*.gitconfig; do
        [ -f "$old" ] || continue
        if [ ! -f "$tmp/$(basename "$old")" ] && head -n 1 "$old" | grep -Fxq "$GEN_HEADER"; then
            rm -f "$old"
            fixed "git identity $(gen_label "$old") (removed)"
            changed=true
        fi
    done
    rm -rf "$tmp"

    $changed || done_ "git identities"
}

# check_work_folders: every folder in the work dir should be an active client
check_work_folders() {
    require_identities 2>/dev/null || return 0
    clients=$(id_sections client)

    for dir in "$WORK"/*/; do
        [ -d "$dir" ] || continue
        name=$(basename "$dir")
        if printf '%s\n' "$clients" | grep -Fxq "$name"; then
            client_active "$name" || check "$WORK/$name exists, but client $name is skipped"
        elif match=$(printf '%s\n' "$clients" | grep -Fxi "$name"); then
            check "$WORK/$name: case differs from client $match in identities.conf (identity still applies)"
        else
            check "$WORK/$name has no client in identities.conf (git commits there will fail)"
        fi
    done
}

# check_own_repository: the repository this runs from needs an account as
# well. Without one git offers GitHub no key there, and neither the repository
# nor its submodule can be fetched anymore.
check_own_repository() {
    require_identities 2>/dev/null || return 0
    git -C "$DOTFILES" rev-parse --git-dir >/dev/null 2>&1 || return 0

    case "$(git -C "$DOTFILES" config core.sshCommand 2>/dev/null || true)" in
        *" -i "*)
            done_ "github account for $DOTFILES_SHORT"
            ;;
        *)
            warn "$DOTFILES_SHORT has no github-account in identities.conf: git can't fetch it or its submodule from GitHub"
            echo "    Add to $IDENTITIES:"
            echo "        [folder \"$DOTFILES_SHORT\"]"
            echo "            github-account = <login>"
            ;;
    esac
}

# --- ssh: one key per GitHub account -----------------------------------------
#
# ~/.ssh/id_github_<account>, ECDSA-384. Keys from before (old_account_key) are
# never replaced, renamed or removed: other hosts may know them. The new key is
# created beside the old one, and git offers both until the old one is gone.
# File names follow identities.conf's case.

# rename_exact FROM TO: rename, also when only the case differs
rename_exact() {
    mv "$1" "$1.rename-tmp" && mv "$1.rename-tmp" "$2"
}

setup_ssh_keys() {
    require_identities || return 0

    for account in $(used_accounts); do
        key=$(expand_home "$(account_key "$account")")
        old=$(expand_home "$(old_account_key "$account")")
        base=$(basename "$key")

        matches=$(find "$HOME/.ssh" -maxdepth 1 -type f -iname "$base" 2>/dev/null)
        if [ "$(printf '%s\n' "$matches" | grep -c .)" -gt 1 ]; then
            check "several spellings of $key exist, left unchanged"
            continue
        fi

        if [ -n "$matches" ] && [ "$matches" != "$key" ]; then
            rename_exact "$matches" "$key"
            [ -f "$matches.pub" ] && rename_exact "$matches.pub" "$key.pub"
            fixed "case of ssh key $(basename "$matches") -> $base"
        fi

        if [ -f "$key" ]; then
            done_ "ssh key $key ($account)"
            continue
        fi

        if [ -f "$old" ]; then
            # Without a terminal check_ssh_pq reports the weak key.
            [ -t 0 ] || continue
            ask "Create ECDSA-384 ssh key $key for $account, beside $old? [Y/n]"
            case "$answer" in
                [nN]*) continue ;;
            esac
        else
            if [ ! -t 0 ]; then
                check "no ssh key for $account yet, run again in a terminal"
                continue
            fi
            ask "Create ECDSA-384 ssh key $key for $account? [Y/n]"
            case "$answer" in
                [nN]*) skipped "ssh key $key ($account)"; continue ;;
            esac
        fi

        mkdir -p -m 700 "$HOME/.ssh"
        email=$(idv "github-account.$account.git-email")
        echo "Creating ssh key $key for $account (choose a passphrase, or leave empty)"
        if ssh-keygen -q -t ecdsa -b 384 -C "${email:-$account}" -f "$key"; then
            added "ssh key $key ($account)"
            echo "    The mgh step uploads it to $account once a client folder has an mgh account."
        else
            failed "ssh key $key ($account)"
        fi
    done
}

# --- ssh: include shared config ---------------------------------------------
#
# An Include must come before the first Host/Match line, otherwise ssh only
# applies it inside that block. Existing content is kept below it.

# The generic part: the "Host github.com" block, beside this script. As a
# path inside the repository.
SSH_GITHUB_CONFIG="$(basename "$(cd "$(dirname "$0")" && pwd)")/ssh/config"

# ssh_config_include FILE LABEL: put an Include of the repository's FILE at
# the top of ~/.ssh/config
ssh_config_include() {
    config="$HOME/.ssh/config"
    include="$DOTFILES_SHORT/$1"

    # Line of our Include and of the first Host/Match (0 if none).
    positions=$(awk -v short="$include" -v full="$DOTFILES/$1" '
        {
            line = $0
            sub(/^[ \t]+/, "", line)
            keyword = tolower(line)
            if (!first_block && keyword ~ /^(host|match)[ \t=]/) first_block = NR
            if (!found && keyword ~ /^include[ \t=]/) {
                value = line
                sub(/^[^ \t=]+[ \t]*=?[ \t]*/, "", value)
                gsub(/"/, "", value)
                sub(/[ \t]+$/, "", value)
                if (value == short || value == full) found = NR
            }
        }
        END { print found + 0, first_block + 0 }
    ' "$config" 2>/dev/null || echo "0 0")
    found=${positions% *}
    first_block=${positions#* }

    if [ "$found" -gt 0 ]; then
        if [ "$first_block" -gt 0 ] && [ "$found" -gt "$first_block" ]; then
            check "Include $include in $config is inside a Host/Match block, move it to the top"
        else
            done_ "$2"
        fi
        return 0
    fi

    if [ ! -d "$HOME/.ssh" ]; then
        mkdir -p -m 700 "$HOME/.ssh"
    fi

    tmp=$(mktemp)
    {
        printf '%s\nInclude %s\n' "$ADDED_HEADER" "$include"
        if [ -s "$config" ]; then
            echo
            cat "$config"
        fi
    } > "$tmp"

    if [ -f "$config" ]; then
        # Rewrite in place to keep the file's permissions and any symlink.
        cat "$tmp" > "$config"
    else
        (umask 077 && cat "$tmp" > "$config")
    fi
    rm -f "$tmp"
    added "$2"
}

# Each one goes to the top, so the last one added is read first: the
# github.com block has to win over anything else, first value found counts.
setup_ssh_config_include() {
    ssh_config_include "ssh/config" "include ssh config"
    ssh_config_include "$SSH_GITHUB_CONFIG" "include ssh config for github.com"
}

# --- ssh: permissions -------------------------------------------------------
#
# Only ever removes access, so fixes are applied without asking.

# ensure_mode PATH MODE MASK: if PATH has any bit of MASK set, chmod it to MODE
ensure_mode() {
    [ -e "$1" ] || return 0

    owner=$(stat -L -f %Su "$1")
    if [ "$owner" != "$(id -un)" ]; then
        check "$1 is owned by $owner, not $(id -un)"
        ssh_permissions_ok=false
        return 0
    fi

    mode=$(stat -L -f %Lp "$1")
    if [ $(( 0$mode & $3 )) -ne 0 ]; then
        chmod "$2" "$1"
        fixed "permissions of $1 ($mode -> $(stat -L -f %Lp "$1"))"
        ssh_permissions_ok=false
    fi
}

setup_ssh_permissions() {
    ssh_permissions_ok=true

    ensure_mode "$HOME/.ssh" 700 077
    ensure_mode "$HOME/.ssh/config" 600 077
    # ssh refuses included files others can write to.
    ensure_mode "$DOTFILES/ssh/config" go-w 022
    ensure_mode "$DOTFILES/$SSH_GITHUB_CONFIG" go-w 022

    for file in "$HOME"/.ssh/*; do
        [ -f "$file" ] || continue
        if head -n 1 "$file" 2>/dev/null | grep -Eq '^-----BEGIN .*PRIVATE KEY-----$'; then
            ensure_mode "$file" 600 077
        fi
    done

    if $ssh_permissions_ok; then
        done_ "ssh permissions"
    fi
}

# --- ssh: post-quantum checks ------------------------------------------------
#
# Read-only. Key exchange towards GitHub must be a post-quantum hybrid, and
# auth keys should be ECDSA >= 384 or RSA >= 3072 until GitHub takes ML-DSA.
# Weak keys are only reported here, never replaced.

# key_strength PUBFILE: print "TYPE-BITS"; fails if the key is weak
key_strength() {
    info=$(ssh-keygen -lf "$1" 2>/dev/null) || return 0
    bits=${info%% *}
    type=$(printf '%s\n' "$info" | sed 's/.*(\(.*\))$/\1/')
    printf '%s-%s\n' "$type" "$bits"
    case "$type" in
        ECDSA)   [ "$bits" -ge 384 ] ;;
        RSA)     [ "$bits" -ge 3072 ] ;;
        ML-DSA*|MLDSA*) return 0 ;;
        *)       return 1 ;;
    esac
}

check_ssh_pq() {
    left=$(ssh -F /dev/null -o "KexAlgorithms=$GITHUB_KEX" -G github.com 2>/dev/null \
        | sed -n 's/^kexalgorithms *//p')
    if ! pq_only "$left"; then
        check "$(ssh -V 2>&1) has no post-quantum key exchange among its defaults: ssh to GitHub fails until OpenSSH is 9.0 or newer"
        return 0
    fi

    # Outside client folders git uses plain ssh, configured by SSH_GITHUB_CONFIG:
    # post-quantum key exchange only, and no key, so no account is guessed.
    plain=$(ssh -G github.com 2>/dev/null || true)
    kex=$(printf '%s\n' "$plain" | sed -n 's/^kexalgorithms *//p')
    if pq_only "$kex"; then
        done_ "post-quantum key exchange only for plain ssh to github.com"
    else
        check "plain ssh to github.com may use a classical key exchange, see $DOTFILES/$SSH_GITHUB_CONFIG and its Include in ~/.ssh/config"
    fi
    if [ "$(printf '%s\n' "$plain" | sed -n 's/^identityfile //p')" = "none" ] \
        && printf '%s\n' "$plain" | grep -Fxq "identitiesonly yes"; then
        done_ "plain ssh to github.com offers no key"
    else
        check "plain ssh to github.com offers a key outside client folders, see $DOTFILES/$SSH_GITHUB_CONFIG and its Include in ~/.ssh/config"
    fi

    require_identities 2>/dev/null || return 0

    for account in $(used_accounts); do
        key=$(expand_home "$(account_keys "$account" | head -n 1)")
        old=$(expand_home "$(old_account_key "$account")")
        [ -f "$key.pub" ] || continue

        if strength=$(key_strength "$key.pub"); then
            [ -n "$strength" ] && done_ "ssh key $key ($account) is $strength"
        else
            warn "ssh key $key ($account) is $strength: weak against quantum attacks, run bootstrap in a terminal to add an ECDSA-384 key"
        fi

        out=$(sh -c "$(ssh_command "$account") -o BatchMode=yes -o ConnectTimeout=5 -vT git@github.com" 2>&1 \
            | tr -d '\r' || true)
        kex=$(printf '%s\n' "$out" | sed -n 's/.*kex: algorithm: //p' | head -n 1)
        case "$kex" in
            "")
                skipped "GitHub ssh check for $account (no connection)"
                continue
                ;;
            mlkem*|sntrup*)  done_ "GitHub key exchange for $account ($kex)" ;;
            *)               warn "GitHub key exchange for $account is $kex, not post-quantum" ;;
        esac

        # Keys are offered best first, so the accepted one shows where we are.
        accepted=$(printf '%s\n' "$out" \
            | sed -n 's/.*Server accepts key: .* \(SHA256:[^ ]*\).*/\1/p' | head -n 1)
        if [ -z "$accepted" ]; then
            check "GitHub accepts no ssh key for $account from this machine yet (uploaded by the mgh step)"
        elif [ "$accepted" = "$(ssh-keygen -lf "$key.pub" 2>/dev/null | cut -d ' ' -f 2)" ]; then
            done_ "GitHub accepts ssh key $key ($account)"
        else
            check "GitHub does not accept $key yet, $account still logs in with $old: check upload and SSO at https://github.com/settings/keys"
        fi
    done
}

# --- ssh: do the organizations take the new key? -----------------------------
#
# GitHub accepting a key for the account says nothing about an organization:
# SSO and key policies only show when a repository is read. So while the old
# key is still offered beside the new one, read one repository per GitHub
# owner found in the client folders, with the new key alone. Read-only.

# probe_repo KEYFILE OWNER/REPO: read the repository with that key only;
# prints what ssh and git complain about
probe_repo() {
    GIT_SSH_COMMAND="ssh -i $1 -o IdentitiesOnly=yes -o 'KexAlgorithms=$GITHUB_KEX' -F /dev/null -o BatchMode=yes -o ConnectTimeout=5" \
        git ls-remote "git@github.com:$2.git" HEAD 2>&1 >/dev/null
}

# key_line PUBFILE: "TYPE-BITS FINGERPRINT"
key_line() {
    echo "$(key_strength "$1" || true) $(ssh-keygen -lf "$1" 2>/dev/null | cut -d ' ' -f 2)"
}

check_github_orgs() {
    require_identities 2>/dev/null || return 0

    for account in $(used_accounts); do
        # Only during the change-over: both keys on offer.
        [ "$(account_keys "$account" | wc -l | tr -d ' ')" -eq 2 ] || continue
        new=$(expand_home "$(account_key "$account")")
        old=$(expand_home "$(old_account_key "$account")")
        title="$(hostname -s) ($account) $(key_strength "$new.pub" | tr 'A-Z' 'a-z')"

        # One "OWNER/REPO" per owner, from the clones in this account's clients.
        repos=$(for c in $(active_clients); do
            [ "$(target_account "client.$c" 2>/dev/null || true)" = "$account" ] || continue
            dir=$(client_dir "$c") || continue
            find "$dir" -mindepth 2 -maxdepth 3 -name .git 2>/dev/null | while IFS= read -r g; do
                git -C "${g%/.git}" remote get-url origin 2>/dev/null || true
            done
        done | sed -n 's#^.*github\.com[:/]\([^/]*/[^/]*\)$#\1#p' | sed 's#\.git$##' \
            | LC_ALL=C sort -u | awk -F / '!seen[$1]++')

        accepted=""
        for repo in $repos; do
            owner=${repo%%/*}
            if err=$(probe_repo "$new" "$repo"); then
                accepted="$accepted${accepted:+, }$owner"
                continue
            fi
            err=$(printf '%s\n' "$err" | tr -d '\r' | grep -v '^$' | head -n 3)

            case "$err" in
                *"Could not resolve"*|*"timed out"*|*"Connection refused"*|*"Network is unreachable"*)
                    skipped "organization check for $account (no connection)"
                    break
                    ;;
                *"SAML SSO"*)
                    check "$owner wants the new ssh key of $account authorized for SSO"
                    echo "    Key \"$title\": \"Configure SSO\" -> Authorize"
                    echo "    Signed in as $account: https://github.com/settings/keys#:~:text=$(urlencode "$title")"
                    continue
                    ;;
            esac

            if probe_repo "$old" "$repo" >/dev/null; then
                warn "$owner rejects the new ssh key of $account, the old one still works there"
                echo "    Message for an owner of $owner (https://github.com/orgs/$owner/people?query=role%3Aowner):"
                echo "    --------"
                echo "    Hi, $owner rejects my new SSH key, while my previous key still works."
                echo "    Could you check whether the organization restricts SSH keys"
                echo "    (SSO, SSH certificate authorities, a key policy)?"
                echo ""
                echo "    Account:      $account"
                echo "    Repository:   $repo"
                echo "    New key:      $(key_line "$new.pub"), on GitHub as \"$title\""
                echo "    Previous key: $(key_line "$old.pub")"
                echo "    Checked:      $(date +%Y-%m-%d)"
                echo "    GitHub says:"
                printf '%s\n' "$err" | sed 's/^/        /'
                echo "    --------"
            else
                skipped "$repo can't be read with either ssh key of $account, not a key problem"
            fi
        done

        if [ -n "$accepted" ]; then
            done_ "new ssh key of $account accepted for repositories of: $accepted"
        fi
    done
}

# --- mgh: per-client GitHub account -----------------------------------------
#
# Clients live in <work-dir>/<client>. Each client folder needs a working
# mgh account (its .mgh.toml is written there by `mgh auth login`).

MGH_MIN_VERSION="0.1.0"

# version_ge A B: true if version A >= version B
version_ge() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        na = split(a, x, "."); nb = split(b, y, ".")
        n = na > nb ? na : nb
        for (i = 1; i <= n; i++) {
            if (x[i] + 0 > y[i] + 0) exit 0
            if (x[i] + 0 < y[i] + 0) exit 1
        }
        exit 0
    }'
}

# ensure_github_ssh_key DIR ACCOUNT: upload the account's best ssh key, via DIR's mgh
ensure_github_ssh_key() {
    key=$(expand_home "$(account_keys "$2" | head -n 1)")

    if [ ! -f "$key.pub" ]; then
        check "ssh key $key.pub for $2 is missing"
        return 0
    fi

    # GitHub lists keys as "<type> <base64>", without the comment.
    pub=$(cut -d ' ' -f 1,2 "$key.pub")
    title="$(hostname -s) ($2) $(key_strength "$key.pub" | tr 'A-Z' 'a-z')"

    if ! keys=$(cd "$1" && mgh api user/keys --paginate --jq '.[].key' 2>/dev/null); then
        check "can't list GitHub ssh keys for $2, run: cd $1 && mgh auth refresh -s admin:public_key"
        return 0
    fi

    if printf '%s\n' "$keys" | grep -Fxq "$pub"; then
        done_ "ssh key $key.pub on GitHub ($2)"
    elif (cd "$1" && mgh ssh-key add "$key.pub" --type authentication \
            --title "$title" >/dev/null); then
        added "ssh key $key.pub on GitHub ($2)"
        echo "    If the org uses SSO: https://github.com/settings/keys -> \"Configure SSO\" -> Authorize"
    else
        failed "ssh key $key.pub on GitHub ($2)"
    fi
}

# urlencode TEXT: percent-encode all but letters, digits and "._~"
urlencode() {
    printf '%s' "$1" | od -An -v -tx1 | tr -s ' \n' '\n\n' | while read -r h; do
        [ -n "$h" ] || continue
        c=$(printf "\\$(printf '%03o' "0x$h")")
        case "$c" in
            [A-Za-z0-9._~]) printf '%s' "$c" ;;
            *)              printf '%%%s' "$h" ;;
        esac
    done
}

# weak_key_table FILE: print its "<title> TAB <strength> TAB <added>" lines, aligned
weak_key_table() {
    awk -F '\t' '
        NR == FNR { if (length($1) > w) w = length($1); next }
        { printf "        %-*s  %s  added %s\n", w, $1, $2, $3 }
    ' "$1" "$1"
}

# check_github_keys DIR ACCOUNT: report the weak ssh keys on the GitHub account,
# via DIR's mgh, and note whether this machine's old key is still among them.
# Nothing is deleted on GitHub, and other machines' keys are theirs to rotate.
check_github_keys() {
    new=$(expand_home "$(account_key "$2")")
    old=$(expand_home "$(old_account_key "$2")")

    # A failure was already reported by ensure_github_ssh_key.
    list=$(cd "$1" && mgh api user/keys --paginate \
        --jq '.[] | [.key, .created_at[0:10], .title] | @tsv' 2>/dev/null) || return 0

    new_pub=""
    old_pub=""
    if [ -f "$new.pub" ]; then new_pub=$(cut -d ' ' -f 1,2 "$new.pub"); fi
    if [ -f "$old.pub" ]; then old_pub=$(cut -d ' ' -f 1,2 "$old.pub"); fi

    new_on=false
    old_on=false
    if [ -n "$new_pub" ] && printf '%s\n' "$list" | cut -f 1 | grep -Fxq "$new_pub"; then new_on=true; fi
    if [ -n "$old_pub" ] && printf '%s\n' "$list" | cut -f 1 | grep -Fxq "$old_pub"; then old_on=true; fi

    # Weak keys as "<title> TAB <strength> TAB <added>", this machine's apart.
    weak=$(mktemp -d)
    : > "$weak/mine"
    : > "$weak/others"
    printf '%s\n' "$list" | while IFS="$(printf '\t')" read -r k created title; do
        [ -n "$k" ] || continue
        if strength=$(printf '%s\n' "$k" | key_strength -); then
            continue
        fi
        if [ "$k" != "$old_pub" ]; then
            printf '%s\t%s\t%s\n' "$title" "$strength" "$created" >> "$weak/others"
        elif $new_on; then
            printf '%s\t%s\t%s\n' "$title" "$strength" "$created" >> "$weak/mine"
        fi
        # This machine's weak key without a better one: see check_ssh_pq.
    done

    count=$(cat "$weak/mine" "$weak/others" | wc -l | tr -d ' ')
    if [ "$count" -gt 0 ]; then
        check "$2 has weak ssh keys on GitHub: $count (https://github.com/settings/keys)"
        if [ -s "$weak/mine" ]; then
            while IFS="$(printf '\t')" read -r title strength created; do
                echo "    Delete on GitHub: \"$title\" ($strength, added $created)"
                echo "        It is this machine's weak key $(old_account_key "$2")."
                echo "        Its replacement $(account_key "$2") is registered."
                echo "        Signed in as $2: https://github.com/settings/keys#:~:text=$(urlencode "$title")"
            done < "$weak/mine"
        fi
        if [ -s "$weak/others" ]; then
            echo "    Keep for now: weak keys of other machines. Run bootstrap on each machine to replace them."
            weak_key_table "$weak/others"
        fi
    fi
    rm -rf "$weak"

    [ -f "$old" ] || return 0
    if $new_on && ! $old_on; then
        if [ -e "$RETIRED_DIR/$2" ]; then
            skipped "old ssh key $old is not on GitHub anymore ($2), git does not offer it; the file stays"
        else
            mkdir -p "$RETIRED_DIR"
            : > "$RETIRED_DIR/$2"
            fixed "old ssh key $old is gone from GitHub ($2), git stops offering it; the file stays"
            retired_changed=true
        fi
    elif [ -e "$RETIRED_DIR/$2" ]; then
        rm -f "$RETIRED_DIR/$2"
        fixed "old ssh key $old is needed for GitHub again ($2), git offers it again"
        retired_changed=true
    fi
}

# mgh_user DIR: the account mgh uses in DIR (fails without one)
mgh_user() {
    out=$(cd "$1" && mgh whoami 2>/dev/null) || return 1
    printf '%s\n' "$out" | head -n 1 | sed 's/@.*//'
}

# mgh_usable: true if mgh is installed and at least MGH_MIN_VERSION.
# Sets mgh_problem to the reason when it isn't.
mgh_usable() {
    if ! command -v mgh >/dev/null 2>&1; then
        mgh_problem="mgh not found"
        return 1
    fi

    version=$(mgh version 2>/dev/null | sed -n 's/^mgh version \([0-9.]*\).*/\1/p' | head -n 1)
    if [ -z "$version" ] || ! version_ge "$version" "$MGH_MIN_VERSION"; then
        mgh_problem="mgh ${version:-(unknown version)} is older than $MGH_MIN_VERSION"
        return 1
    fi
}

# github_keys DIR ACCOUNT: upload and review the account's keys, once per account
github_keys() {
    case " $keys_checked " in
        *" $2 "*) return 0 ;;
    esac
    keys_checked="$keys_checked $2"
    ensure_github_ssh_key "$1" "$2"
    check_github_keys "$1" "$2"
}

setup_mgh() {
    if ! mgh_usable; then
        check "$mgh_problem, skipping client folder setup"
        return 0
    fi
    require_identities || return 0

    keys_checked=""
    retired_changed=false

    for client in $(active_clients); do
        dir=$(client_dir "$client") || continue

        account=$(target_account "client.$client" 2>/dev/null || true)
        if [ -z "$account" ]; then
            check "client $client has no known github-account in identities.conf, skipping mgh"
            continue
        fi

        if user=$(mgh_user "$dir"); then
            if [ "$user" = "$account" ]; then
                done_ "mgh account for $client ($account)"
                github_keys "$dir" "$account"
            else
                check "mgh account for $client is $user, identities.conf says $account (see $dir/.mgh.toml)"
            fi
            continue
        fi

        if [ -e "$dir/.mgh.toml" ]; then
            check "mgh account for $client is not usable, see: cd $dir && mgh whoami"
            continue
        fi

        if [ -t 0 ]; then
            ask "No mgh account for $client. Log in as $account now? [Y/n]"
            case "$answer" in
                [nN]*) ;;
                *)
                    echo "In the browser, sign in as $account."
                    if ! (cd "$dir" && mgh auth login --hostname github.com --git-protocol ssh \
                            --skip-ssh-key --web --clipboard --scopes admin:public_key); then
                        failed "mgh account for $client"
                    elif user=$(mgh_user "$dir") && [ "$user" = "$account" ]; then
                        added "mgh account for $client ($account)"
                        github_keys "$dir" "$account"
                    else
                        failed "logged in as ${user:-unknown}, but $client needs $account. Remove $dir/.mgh.toml and run bootstrap again"
                    fi
                    continue
                    ;;
            esac
        fi
        check "no mgh account for $client, run: cd $dir && mgh auth login (as $account)"
    done

    # The generated sshCommand lists the keys to offer, and that just changed.
    if $retired_changed; then
        setup_git_identities
    fi
}

# --- gh: default account ----------------------------------------------------
#
# Plain gh (outside mgh) uses the active account. `mgh auth login` makes each
# new login active, so this runs after setup_mgh and switches back.

GH_HOST="github.com"

# gh_logins [--active]: print the logged-in (or only the active) accounts
gh_logins() {
    gh auth status "$@" --hostname "$GH_HOST" --json hosts \
        --jq ".hosts[\"$GH_HOST\"][] | select(.state == \"success\") | .login" 2>/dev/null
}

setup_gh_default_account() {
    if ! command -v gh >/dev/null 2>&1; then
        check "gh not found, skipping default account"
        return 0
    fi
    require_identities || return 0

    GH_DEFAULT_USER=$(idv defaults.github-account)
    if [ -z "$GH_DEFAULT_USER" ]; then
        check "no [defaults] github-account in identities.conf, skipping default account"
        return 0
    fi

    if ! gh_logins | grep -Fxq "$GH_DEFAULT_USER"; then
        if [ -t 0 ]; then
            ask "$GH_DEFAULT_USER is not logged in to gh. Log in now? [Y/n]"
            case "$answer" in
                [nN]*) ;;
                *)
                    echo "In the browser, sign in as $GH_DEFAULT_USER."
                    if ! gh auth login --hostname "$GH_HOST" --git-protocol ssh \
                            --skip-ssh-key --web --clipboard --scopes admin:public_key; then
                        failed "gh login for $GH_DEFAULT_USER"
                        return 0
                    fi
                    ;;
            esac
        fi
        if ! gh_logins | grep -Fxq "$GH_DEFAULT_USER"; then
            check "$GH_DEFAULT_USER is not logged in to gh, run: gh auth login --hostname $GH_HOST"
            return 0
        fi
    fi

    active=$(gh_logins --active)
    if [ "$active" = "$GH_DEFAULT_USER" ]; then
        done_ "default gh account $GH_DEFAULT_USER"
    elif gh auth switch --hostname "$GH_HOST" --user "$GH_DEFAULT_USER" >/dev/null 2>&1; then
        fixed "default gh account (${active:-none} -> $GH_DEFAULT_USER)"
    else
        failed "switching default gh account to $GH_DEFAULT_USER"
    fi
}

# --- shell: gh=mgh alias ---------------------------------------------------
#
# Changes the user's shell profile, so the alias is only added after
# confirmation. The block also exports a marker: bootstrap runs in a child
# process and can't see the calling shell's aliases, but it inherits its
# environment, so the marker shows whether this shell has loaded the block.

GH_ALIAS_MARKER="export DOTFILES_GH_ALIAS=mgh"

check_gh_alias_active() {
    if [ "${DOTFILES_GH_ALIAS:-}" = "mgh" ]; then
        done_ "alias gh=mgh active in this shell"
    else
        check "alias gh=mgh is not active in this shell, please run: source $rc"
    fi
}

setup_gh_alias() {
    # setup_mgh already reported why mgh can't be used.
    mgh_usable || return 0

    case "$(basename "${SHELL:-}")" in
        zsh)  rc="$HOME/.zshrc" ;;
        bash) rc="$HOME/.bash_profile" ;;
        *)
            check "alias gh=mgh: shell ${SHELL:-(unknown)} not supported"
            return 0
            ;;
    esac

    if [ -f "$rc" ] && grep -Eq "^[[:space:]]*alias gh=[\"']?mgh[\"']?([[:space:]]|$)" "$rc"; then
        done_ "alias gh=mgh in $rc"

        if ! grep -Fxq "$GH_ALIAS_MARKER" "$rc"; then
            if ! grep -Fxq "$ADDED_HEADER" "$rc"; then
                # The user's own alias: leave it alone, activity can't be told.
                return 0
            fi
            # Our block from before the marker existed: add it below the alias.
            tmp=$(mktemp)
            awk -v header="$ADDED_HEADER" -v marker="$GH_ALIAS_MARKER" '
                { print }
                prev == header && $0 == "alias gh=mgh" { print marker }
                { prev = $0 }
            ' "$rc" > "$tmp"
            cat "$tmp" > "$rc"
            rm -f "$tmp"
            added "active-shell marker for alias gh=mgh in $rc"
        fi

        check_gh_alias_active
        return 0
    fi

    if [ -f "$rc" ] && grep -Eq '^[[:space:]]*alias gh=' "$rc"; then
        check "$rc already has a different gh alias, left unchanged"
        return 0
    fi

    if [ -t 0 ]; then
        echo "    With alias gh=mgh, gh uses the account of the current client folder,"
        echo "    but fails in folders without a .mgh.toml (use 'command gh' there)."
        ask "Add 'alias gh=mgh' to $rc? [y/N]"
        case "$answer" in
            [yY]*)
                # Separate the block from existing content by one blank line.
                if [ -s "$rc" ]; then
                    [ -n "$(tail -c 1 "$rc")" ] && echo >> "$rc"
                    echo >> "$rc"
                fi
                printf '%s\nalias gh=mgh\n%s\n' "$ADDED_HEADER" "$GH_ALIAS_MARKER" >> "$rc"
                added "alias gh=mgh in $rc"
                check_gh_alias_active
                return 0
                ;;
        esac
    fi
    check "alias gh=mgh not in $rc"
}

# First, and before anything is written: the example entries are not yours.
check_identities_edited
setup_git_include
# Before the git identities: their sshCommand offers the keys that exist.
setup_ssh_keys
setup_git_identities
check_work_folders
check_own_repository
setup_ssh_config_include
setup_ssh_permissions
setup_mgh
# After mgh, which uploads new keys.
check_ssh_pq
check_github_orgs
setup_gh_default_account
setup_gh_alias
