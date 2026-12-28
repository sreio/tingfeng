#!/bin/sh
# Run from the repository root. All Docker operations are simulated.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp Makefile "$tmp"
mkdir "$tmp/scripts"
cp scripts/upgrade.sh "$tmp/scripts"
cd "$tmp"
export PATH="$PWD:$PATH" COMPOSE='docker compose'
unset TINGFENG_IMAGE
cat > docker <<'MOCK'
#!/bin/sh
set -eu
echo "$*" >> commands
if [ "$1" = compose ]; then
    shift
    envfile=.env
    if [ "$1" = --env-file ]; then envfile=$2; shift 2; fi
    case "$*" in
        'config --services') echo tingfeng ;;
        'config --images') sed -n 's/^TINGFENG_IMAGE=//p' "$envfile" ;;
        'ps -q tingfeng') if [ "$TEST" != missing ]; then echo container; fi ;;
        config)
            echo '      - type: volume
        source: data
        target: /data
volumes:
  data:
    name: project_data' ;;
        stop|start) ;;
        'cp tingfeng:/data backups/'*) [ "$TEST" != backup_failed ] ;;
        'up -d --no-build --pull never --wait --wait-timeout 120 tingfeng') [ "$TEST" != unhealthy ] && touch changed || exit 1 ;;
        *) exit 2 ;;
    esac
    exit
fi
case "$*" in
    'container inspect'*'Health.Status'*) if [ "$TEST" = notready ]; then echo starting; else echo healthy; fi ;;
    'container inspect'*'{{.Image}}'*) if [ -f changed ] && [ "$TEST" != same ]; then echo new; else echo old; fi ;;
    'container inspect'*'.Config.Image}}'*) echo "$ORIGINAL" ;;
    'container inspect'*'.Mounts'*) if [ "$TEST" = wrong_volume ] || { [ -f changed ] && [ "$TEST" = switched ]; }; then echo other; else echo project_data; fi ;;
    'pull '*) [ "$TEST" != pull_failed ] ;;
    'image inspect'*'.Id}}'*) if [ "$TEST" = same ]; then echo old; else echo new; fi ;;
    'image ls -q --no-trunc --filter before='*)
        if [ "$TEST" = history ]; then printf '%s\n' new old history alias custom foreign inuse; fi ;;
    'image inspect'*'.RepoTags'*' history') echo sreio/tingfeng:v0.9.0 ;;
    'image inspect'*'.RepoTags'*' alias') printf '%s\n' other:name sreio/tingfeng:v0.9.1 ;;
    'image inspect'*'.RepoTags'*' custom') echo sreio/tingfeng:staging ;;
    'image inspect'*'.RepoTags'*' foreign') echo other/tingfeng:v1.0.0 ;;
    'image inspect'*'.RepoTags'*' inuse') echo sreio/tingfeng:v0.9.2 ;;
    'ps -aq --filter ancestor=inuse') echo other ;;
    'ps -aq --filter ancestor=history'|'image rm --no-prune history') ;;
    'ps -aq --filter ancestor=old') if [ "$TEST" = shared ]; then echo other; fi ;;
    'image inspect'*'.RepoTags'*) case "$TEST" in alias) echo other:mine ;; fixed) echo "$ORIGINAL" ;; esac ;;
    'image rm --no-prune old') ;;
    *) exit 2 ;;
esac
MOCK
chmod +x docker
for TEST in latest history fixed local shared alias same missing wrong_volume pull_failed backup_failed unhealthy switched notready foreign; do
    ORIGINAL=sreio/tingfeng:latest
    target=sreio/tingfeng:latest
    case "$TEST" in
        fixed) ORIGINAL=somebody/tingfeng:v1.0.0; target=somebody/tingfeng:latest ;;
        local) ORIGINAL=tingfeng:local ;;
        foreign) ORIGINAL=unrelated:1 ;;
    esac
    export ORIGINAL TEST
    printf 'PORT=80\nTINGFENG_IMAGE=%s\n' "$ORIGINAL" > .env
    cp .env original
    rm -f changed commands
    if make upgrade COMPOSE='docker compose' > output 2>&1; then
        case "$TEST" in latest|history|fixed|local|shared|alias|same) ;; *) exit 1 ;; esac
        grep -Fx "pull $target" commands >/dev/null
        grep -Fx "TINGFENG_IMAGE=$target" .env >/dev/null
        grep -Fx 'PORT=80' .env >/dev/null
        if [ "$TEST" = same ]; then
            if grep -E ' (stop|up|cp)( |$)' commands; then exit 1; fi
        else
            grep -q 'cp tingfeng:/data backups/' commands
        fi
    else
        case "$TEST" in missing|wrong_volume|pull_failed|backup_failed|unhealthy|switched|notready|foreign) ;; *) cat output commands; exit 1 ;; esac
        cmp .env original
    fi
    case "$TEST" in
        history) test "$(grep '^image rm' commands | sort)" = "image rm --no-prune history
image rm --no-prune old" ;;
        latest|fixed|local) grep -Fx 'image rm --no-prune old' commands >/dev/null ;;
        *) if grep -q '^image rm' commands; then exit 1; fi ;;
    esac
    echo "ok $TEST"
done
