#!/bin/sh
set -efu
umask 077
fail() { echo "$*" >&2; exit 1; }
# COMPOSE can include flags such as -p.
# shellcheck disable=SC2086
compose() { ${COMPOSE:-docker compose} "$@"; }
mounted() {
    docker container inspect --format '{{range .Mounts}}{{if and (eq .Destination "/data") (eq .Type "volume")}}{{.Name}}{{end}}{{end}}' "$1"
}
repository() {
    if [ "$1" = tingfeng:local ]; then
        echo sreio/tingfeng
    elif printf '%s\n' "$1" | grep -Eq '^(docker\.io/)?[a-z0-9][a-z0-9_.-]*/tingfeng(:(latest|v[0-9]+\.[0-9]+\.[0-9]+))?$'; then
        echo "${1%:*}"
    else
        fail '无法识别听风镜像，请核对 TINGFENG_IMAGE。'
    fi
}

[ "$(compose config --services)" = tingfeng ] || fail '请在听风独立项目目录中升级。'
cid=$(compose ps -q tingfeng)
[ -n "$cid" ] || fail '未找到运行中的听风实例，请先安装或启动原服务。'
old=$(docker container inspect --format '{{.Image}}' "$cid")
ref=$(docker container inspect --format '{{.Config.Image}}' "$cid")
repository "$ref" >/dev/null
volume=$(mounted "$cid")
[ -n "$volume" ] || fail '未找到 /data 命名卷，已停止升级。'
image=$(compose config --images)
repo=$(repository "$image")
target="$repo:latest"
[ -z "${TINGFENG_IMAGE+x}" ] || [ "$TINGFENG_IMAGE" = "$target" ] || fail '请先 unset TINGFENG_IMAGE，使用 .env 配置镜像。'

# Keep .env unchanged until the replacement container is healthy.
[ ! -L .env ] || fail '请先将 .env 符号链接改为本地文件。'
tmp=$(mktemp .env.upgrade.XXXXXX)
trap 'rm -f "$tmp"' EXIT
src=/dev/null
if [ -f .env ]; then src=.env; fi
awk -v image="$target" '
    /^[[:space:]]*(export[[:space:]]+)?TINGFENG_IMAGE[[:space:]]*=/ {next}
    {print}
    END {print "TINGFENG_IMAGE=" image}
' "$src" > "$tmp"
next() { compose --env-file "$tmp" "$@"; }
[ "$(next config --images)" = "$target" ] && [ "$(next ps -q tingfeng)" = "$cid" ] ||
    fail '无法确认新镜像和原 Compose 项目，已停止升级。'
# Confirm the resolved volume name and mount in Compose’s normalized output.
expected=$(next config | awk '
    $1=="-" && $2=="type:" {type=$3; src=""}
    $1=="source:" {src=$2}
    $1=="target:" && $2=="/data" {ok=(type=="volume" && src=="data")}
    /^[^ ]/ {volumes=($1=="volumes:")}
    volumes && $1=="data:" {data=1}
    volumes && data && $1=="name:" && ok {print $2; exit}
')
[ "$expected" = "$volume" ] || fail '新配置的 /data 卷与当前实例不一致，已停止升级。'

# Delete by immutable ID only. Never force removal of an alias or another container's image.
clean_images() {
    active=$1
    name=${repo#docker.io/}
    history=$(docker image ls -q --no-trunc --filter "before=$active" "$name") ||
        { echo '无法列出历史镜像，跳过历史清理。' >&2; history=; }
    for id in $(printf '%s\n' "$old" $history | sort -u); do
        [ "$id" != "$active" ] || continue
        tags=$(docker image inspect --format '{{range .RepoTags}}{{println .}}{{end}}' "$id") || continue
        if [ "$id" = "$old" ] && { [ -z "$tags" ] || [ "$tags" = "$ref" ]; }; then
            : # Includes an untagged former latest and the replaced local build.
        elif [ "${tags%:*}" != "$name" ] || ! printf '%s\n' "${tags##*:}" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
            continue
        fi
        users=$(docker ps -aq --filter "ancestor=$id") || continue
        [ -z "$users" ] || { echo '其他容器仍引用旧镜像，已保留。'; continue; }
        docker image rm --no-prune "$id" || echo '旧镜像暂时无法清理，升级已完成。' >&2
    done
}

docker pull "$target"
if [ "$ref" = "$target" ] && [ "$old" = "$(docker image inspect --format '{{.Id}}' "$target")" ] &&
    [ "$(docker container inspect --format '{{.State.Health.Status}}' "$cid")" = healthy ]; then
    if [ "$image" != "$target" ]; then mv "$tmp" .env; fi
    echo '已是最新版，无需备份或重启。'
    clean_images "$old"
    exit 0
fi
make backup
next up -d --no-build --pull never --wait --wait-timeout 120 tingfeng
new=$(next ps -q tingfeng)
[ -n "$new" ] && [ "$(mounted "$new")" = "$volume" ] || fail '升级后数据卷检查失败，已保留原镜像及 .env。'
[ "$(docker container inspect --format '{{.State.Health.Status}}' "$new")" = healthy ] ||
    fail '新容器未通过健康检查，已保留原镜像及 .env。'
current=$(docker container inspect --format '{{.Image}}' "$new")
[ -n "$current" ] && [ "$current" = "$(docker image inspect --format '{{.Id}}' "$target")" ] ||
    fail '新容器未运行目标镜像，已保留原镜像及 .env。'
mv "$tmp" .env
echo "升级成功，当前镜像 ${target}，数据卷 ${volume}。"
clean_images "$current"
