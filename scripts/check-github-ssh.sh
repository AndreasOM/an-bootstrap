#!/bin/sh
# Does this machine's ssh to GitHub hold up against quantum attacks?
# Run inside a repository you push from. Windows: use Git Bash.
# Contacts github.com once with your normal git ssh settings, changes nothing.
# Exit: 0 fine, 1 action needed, 2 could not check.

cmd=${GIT_SSH_COMMAND:-$(git config core.sshCommand 2>/dev/null)}
out=$(sh -c "${cmd:-ssh} -v -T -o BatchMode=yes -o ControlPath=none -o ConnectTimeout=10 git@github.com" 2>&1 </dev/null | tr -d '\r')

kex=$(printf '%s\n' "$out" | sed -n 's/.*kex: algorithm: //p' | head -n 1)
set -- $(printf '%s\n' "$out" | grep 'Server accepts key' | head -n 1 \
    | awk '{ for (i = 2; i <= NF; i++) if ($i ~ /^SHA256:/) print $(i-1), $i }')
type=${1:-} fp=${2:-}
bits=$({ ssh-add -l; for f in ~/.ssh/*.pub; do ssh-keygen -lf "$f"; done; } 2>/dev/null \
    | awk -v fp="$fp" '$2 == fp { print $1; exit }')

if [ -z "$kex" ]; then
    echo "?? could not reach github.com over ssh:"
    printf '%s\n' "$out" | grep -v '^debug' | tail -n 3
    exit 2
fi
rc=0

case $kex in
    mlkem*|sntrup*) echo "OK   key exchange: $kex" ;;
    *)  rc=1
        echo "FIX  key exchange: $kex is not post-quantum"
        echo "     Needs OpenSSH 9.0 or newer (yours: $(ssh -V 2>&1)), and in ~/.ssh/config:"
        echo "         Host github.com"
        echo "             KexAlgorithms -curve25519*,ecdh*,diffie-hellman*" ;;
esac

case $type:${bits:-0} in
    :*) rc=2; echo "??   login key: GitHub accepted none of the keys ssh offered here" ;;
    ECDSA:0|RSA:0) rc=2; echo "??   login key: $type $fp, size unknown: ssh-keygen -lf <its .pub file>, want ECDSA >= 384 or RSA >= 3072" ;;
    *)  if { [ "$type" = ECDSA ] && [ "$bits" -ge 384 ]; } || { [ "$type" = RSA ] && [ "$bits" -ge 3072 ]; }; then
            echo "OK   login key: $type-$bits $fp"
        else
            rc=1
            echo "FIX  login key: $type${bits:+-$bits} $fp is too weak"
            echo "     ssh-keygen -t ecdsa -b 384 -f ~/.ssh/id_ecdsa_github"
            echo "     Add the .pub at https://github.com/settings/keys, make git use it, then delete the old key there."
        fi ;;
esac
exit $rc
