#!/bin/bash
# Pumps one application log source into the journal, minus its own timestamp and stack frames, so
# that journalctl and the console show every source in one format. Run by uos-journal-pump@.service.
# levels: prefix each line with the syslog priority its level word means, <3> error, <4> warning,
# <6> info, so that journalctl -p and the console stream (notice and up) can filter it. Lines without a
# level word keep the unit's SyslogLevel, notice.
case $1 in
    unifi-core)
        files=(/data/unifi-core/logs/system.log /data/unifi-core/logs/errors.log)
        strip='s/^[0-9T:.+-]* - //'
        levels='s/^error: /<3>&/;s/^warn: /<4>&/;s/^info: /<6>&/;s/^debug: /<7>&/'
        ;;
    unifi)
        files=(/data/unifi/logs/server.log)
        strip='s/^\[[^]]*\] //'
        levels='s/^<[^>]*> ERROR/<3>&/;s/^<[^>]*> WARN/<4>&/;s/^<[^>]*> INFO/<6>&/;s/^<[^>]*> DEBUG/<7>&/;s/^Caused by:/<3>&/'
        ;;
    postgres)
        files=(/var/log/postgresql/postgresql-14-main.log)
        # [pid], then user@db on lines from client sessions
        p='^\[[0-9]*\] \([^ ]*@[^ ]* \)\?'
        strip='s/^[0-9-]* [0-9:.]* [A-Z]* //'
        levels="s/$p\\(ERROR\\|FATAL\\|PANIC\\):/<3>&/;s/${p}WARNING:/<4>&/;s/${p}NOTICE:/<5>&/;s/$p\\(LOG\\|DETAIL\\|HINT\\|STATEMENT\\|INFO\\):/<6>&/"
        ;;
    *)
        echo "unknown log source: $1" >&2
        exit 1
        ;;
esac
# Kept in the files but out of the journal: stack frames ("    at ...", "... 13 common frames
# omitted"), the "Error: message" line Node prints under each logged error (it repeats the
# message), and unifi-core errors without a [module] tag, which come from system.log and are
# already in errors.log with the tag.
# tail's own messages (file missing on a first boot, rotated, appeared) are not application logs.
tail -q -F -n0 "${files[@]}" 2> /dev/null | sed -u \
    -e "$strip" \
    -e '/^[[:space:]]\+at /d' \
    -e '/^[[:space:]]*\.\.\. [0-9]\+ .*\(omitted\|more\)$/d' \
    -e '/^[A-Za-z]*Error:/d' \
    -e '/^error: [^[]/d' \
    -e "$levels"
