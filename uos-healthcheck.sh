#!/bin/bash
# Docker healthcheck: unhealthy if one of the main units is not active (the Network application
# still starting counts), the boot has not reached sysready.target, any systemd unit has failed or
# UniFi OS does not answer on /api/ping. Prints one line per item; read it with:
# docker inspect --format '{{json .State.Health.Log}}' <container> | jq -r '.[-1].Output'
rc=0

# row <name> <state> <the state that means healthy>
row() {
    printf '%-13s %s\n' "$1" "$2"
    [ "$2" = "$3" ] || rc=1
}

while read -r unit name; do
    state=$(systemctl is-active "$unit" 2> /dev/null)
    row "$name" "${state:-unknown}" active
done << EOF
unifi-core UniFi Core
nginx nginx
postgresql@14-main PostgreSQL
unifi-mongodb MongoDB
rabbitmq-server RabbitMQ
unifi Network app
EOF

if [ "$(systemctl is-active sysready.target 2> /dev/null)" = active ]; then
    row Boot finished finished
else
    row Boot "not finished" finished
fi

failed=$(systemctl list-units --state=failed --plain --no-legend 2> /dev/null | awk '{print $1}' | paste -sd' ')
if [ -n "$failed" ]; then
    printf '%-13s %s\n' "Failed units" "$failed"
    rc=1
fi

if curl -fs -m 5 -o /dev/null http://127.0.0.1/api/ping; then
    row "UniFi OS" answering answering
else
    row "UniFi OS" "not answering on /api/ping" answering
fi
exit "$rc"
