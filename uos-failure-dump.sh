#!/bin/bash
# ExecStopPost hook, wired in the Dockerfile for the main services: when a service run ends in
# failure, copy that run's output from the journal to the console, which is docker logs with
# tty: true. systemd provides SERVICE_RESULT, EXIT_CODE, EXIT_STATUS and INVOCATION_ID.
# Only when the main process itself ended badly: a stop command that fails during shutdown, as
# RabbitMQ's does once epmd is gone, also gives SERVICE_RESULT=exit-code and is not worth a dump.
[ "$EXIT_CODE" = exited ] && [ "$EXIT_STATUS" = 0 ] && exit 0
[ "$(systemctl is-system-running 2> /dev/null)" = stopping ] && exit 0
[ -c /dev/console ] || exit 0
[ -f /etc/default/uos-log ] && . /etc/default/uos-log

line=""
[[ ${UOS_LOG_TIMESTAMP,,} =~ ^(|false|0|no|off)$ ]] || line+="$(date +%Y-%m-%dT%H:%M:%S) "
if [[ ${UOS_LOG_COLOR,,} =~ ^(false|0|no|off)$ ]]; then
    line+="[ERROR ]"
else
    line+=$'[\e[31mERROR \e[0m]'
fi
[[ ${UOS_LOG_SOURCE,,} =~ ^(false|0|no|off)$ ]] || line+=" systemd:"
# EXIT_CODE and EXIT_STATUS describe the main process; both are empty when a step before it failed
how="$SERVICE_RESULT${EXIT_CODE:+, $EXIT_CODE $EXIT_STATUS}"
[ -n "$EXIT_CODE" ] || how+=", before its main process started"
output=$(journalctl --quiet --no-pager --output=cat "_SYSTEMD_INVOCATION_ID=$INVOCATION_ID" | tail -n 30 | sed 's/^/    /')
if [ -n "$output" ]; then
    printf '%s\n%s\n' "$line $1 failed ($how), output of that run:" "$output"
else
    echo "$line $1 failed ($how), that run logged nothing"
fi > /dev/console
