#!/bin/bash
# A newer base image brings newer ICU and glibc libraries than the ones the databases were built
# with, and PostgreSQL then warns 'collation "en-x-icu" has version mismatch' on every connection.
# For each database of the cluster that has such collations: rebuild its indexes, which is what
# makes them right for the new library, then record the new versions. Finds nothing to do on the
# starts after that. Run with the instance name (14-main) as ExecStartPost of postgresql@.service,
# so the applications start once it is done. Never fails the unit: a database that could not be
# done keeps its warning and is retried on the next start.
# UniFi creates its clusters with trust authentication, so root can connect as postgres.
export PGCLUSTER=${1/-//} PGUSER=postgres PGOPTIONS='-c client_min_messages=warning'

# sql <database> <statement>
sql() {
    psql -XAtq -v ON_ERROR_STOP=1 -d "$1" -c "$2"
}

stale='FROM pg_collation WHERE collversion <> pg_collation_actual_version(oid)'
refresh="DO \$\$ DECLARE c regcollation; BEGIN
    FOR c IN SELECT oid $stale LOOP
        EXECUTE format('ALTER COLLATION %s REFRESH VERSION', c);
    END LOOP;
END \$\$"

# <4> and <5> are the journal priorities warning and notice, which the console stream shows
if ! dbs=$(sql postgres 'SELECT datname FROM pg_database WHERE datallowconn'); then
    echo "<4>Collation check skipped, could not list the databases of cluster $PGCLUSTER"
    exit 0
fi
while IFS= read -r db; do
    n=$(sql "$db" "SELECT count(*) $stale") || continue
    [ "${n:-0}" -gt 0 ] || continue
    echo "<5>Database $db: $n collations have a new library version, rebuilding its indexes"
    if reindexdb -q -d "$db" && sql "$db" "$refresh"; then
        echo "<5>Database $db: indexes rebuilt and collation versions recorded"
    else
        echo "<4>Database $db: that failed, the collation warning stays and the next start retries"
    fi
done <<< "$dbs"
exit 0
