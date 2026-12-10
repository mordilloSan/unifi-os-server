#!/bin/bash
# This fork's layer, run before upstream's uos-entrypoint.sh. That file is kept exactly as
# lemker/unifi-os-server ships it, so make sync-upstream merges it without conflicts: put changes here.

# log <INFO|WARN|ERROR> <message>: same format and UOS_LOG_* switches as uos-console-journal.py
log() {
    local level=$1 line="" color=32 tag="$1 "
    shift
    [ ${#level} -eq 4 ] && tag=" $level "
    [ "$level" = WARN ] && color=33
    [ "$level" = ERROR ] && color=31
    [[ ${UOS_LOG_TIMESTAMP,,} =~ ^(false|0|no|off)$ ]] || line+="$(date +%Y-%m-%dT%H:%M:%S) "
    if [[ ${UOS_LOG_COLOR,,} =~ ^(false|0|no|off)$ ]]; then
        line+="[$tag]"
    else
        line+=$(printf '[\e[%sm%s\e[0m]' "$color" "$tag")
    fi
    [[ ${UOS_LOG_SOURCE,,} =~ ^(false|0|no|off)$ ]] || line+=" entrypoint:"
    echo "$line $*"
}

# /var/log is a volume: make sure the per-service log dirs exist with the right owner
install -d -o nginx -g nginx /var/log/nginx
install -d -o mongodb -g mongodb /var/log/mongodb
[ "$APP_MODEL" == "UOSSERVER" ] && install -d -o rabbitmq -g rabbitmq /var/log/rabbitmq

# Volume contents are often created or restored with the wrong owner (host user, podman
# migration, see upstream issue lemker/unifi-os-server#53) and the services then fail to start.
# fix_owner <dir> <user:group>: chown only the entries under <dir> that are not <user:group>.
fix_owner() {
    [ -d "$1" ] || return 0
    local n
    n=$(find "$1" ! \( -user "${2%:*}" -group "${2#*:}" \) -exec chown -h "$2" {} + -print | wc -l)
    [ "$n" -gt 0 ] && log INFO "Fixed ownership of $n entries under $1 -> $2"
}
fix_owner /var/lib/mongodb mongodb:mongodb
fix_owner /var/log/mongodb mongodb:mongodb
fix_owner /var/log/rabbitmq rabbitmq:rabbitmq
fix_owner /data/postgresql postgres:postgres
fix_owner /data/uid uid:uid
fix_owner /srv/uid uid:uid
fix_owner /data/ulp-go ulp-go:ulp-go
fix_owner /srv/ulp-go ulp-go:ulp-go
fix_owner /data/ucs-agent ucs-agent:ucs-agent
fix_owner /data/ucs-user-assets unifi-credential-server:unifi-credential-server
fix_owner /data/unifi-directory unifi-directory:unifi-directory
fix_owner /data/unifi-identity-update ucs-update:ucs-update
fix_owner /var/log/unifi_package-identity-update ucs-update:ucs-update

# PostgreSQL refuses to start unless its data dir is 0700
for d in /data/postgresql/*/*/data; do
    if [ -d "$d" ] && [ "$(stat -c %a "$d")" != 700 ]; then
        chmod 700 "$d" && log INFO "Fixed mode of $d -> 700"
    fi
done

# systemd needs /run on tmpfs and UniFi needs exec on /run and /tmp; an unprivileged container
# cannot mount these itself, Docker must (tmpfs section of docker-compose.yaml).
# With CAP_SYS_ADMIN (privileged) systemd mounts them on its own, so skip the check.
if ! (((0x$(awk '/^CapEff/ {print $2}' /proc/self/status) >> 21) & 1)); then
    for want in /run:exec /tmp:exec /var/opt/unifi/tmp; do
        dir=${want%:*}
        if [ "$(findmnt -no FSTYPE -T "$dir" 2> /dev/null)" != "tmpfs" ]; then
            log WARN "$dir is not on tmpfs, add '$want' to the tmpfs section of docker-compose.yaml"
        elif [[ $want == *:exec && $(findmnt -no OPTIONS -T "$dir") == *noexec* ]]; then
            log WARN "$dir is mounted noexec, use '$want' in the tmpfs section of docker-compose.yaml"
        fi
    done
fi

# Options for the console log stream (UOS_LOG_*, see README): systemd units do not see the container environment
env | grep '^UOS_LOG_' > /etc/default/uos-log

# Upstream's entrypoint ends with a bare exec /sbin/init; systemd reads its log level from this
# variable instead of --log-level. notice keeps its info chatter (version banner, "Detected
# virtualization", "Set hostname", "Started X" in the journal) off the console; [  OK  ] lines and
# failures stay. PID 1 does not pass its environment on to the services.
export SYSTEMD_LOG_LEVEL=notice
exec /root/uos-entrypoint.sh "$@"
