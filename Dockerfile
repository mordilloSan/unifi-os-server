FROM ghcr.io/mordillosan/uosserver:afd1c817e292-multiarch

LABEL org.opencontainers.image.source="https://github.com/mordilloSan/unifi-os-server"

ENV container="docker"
ENV APP_VERSION="6.0.24"
ENV APP_MODEL="UOSSERVER"
ENV PRODUCT_NAME="UniFi OS Server"

STOPSIGNAL SIGRTMIN+3

RUN ["systemctl", "mask", "getty.target", "getty@.service", "serial-getty@.service", "console-getty.service", "container-getty@.service"]

COPY uos-patch-ui.sh /tmp/uos-patch-ui.sh
RUN ["bash", "-c", "bash /tmp/uos-patch-ui.sh && rm /tmp/uos-patch-ui.sh"]

COPY uos-discovery-forwarder.pl /usr/local/sbin/uos-discovery-forwarder
COPY uos-entrypoint.sh /root/uos-entrypoint.sh

RUN ["chmod", "+x", "/usr/local/sbin/uos-discovery-forwarder", "/root/uos-entrypoint.sh"]
ENTRYPOINT ["/root/uos-entrypoint.sh"]

# This fork's layer. Above is upstream's Dockerfile with only FROM and LABEL changed; keep this
# fork's changes below so make sync-upstream merges cleanly.
COPY uos-fork-entrypoint.sh uos-healthcheck.sh uos-journal-pump.sh uos-console-journal.py uos-failure-dump.sh uos-collation-refresh.sh /root/
COPY uos-console-journal.service uos-journal-pump@.service /etc/systemd/system/

RUN ["chmod", "+x", "/root/uos-fork-entrypoint.sh", "/root/uos-healthcheck.sh", "/root/uos-journal-pump.sh", "/root/uos-console-journal.py", "/root/uos-failure-dump.sh", "/root/uos-collation-refresh.sh"]
# Application logs go into the journal; with tty: true the journal is streamed to docker logs.
RUN systemctl enable uos-console-journal.service uos-journal-pump@unifi-core.service uos-journal-pump@unifi.service uos-journal-pump@postgres.service
# When one of the main services fails, copy the output of that run to docker logs (ExecStopPost hook)
RUN for u in unifi-core unifi unifi-mongodb postgresql@ rabbitmq-server nginx; do \
        mkdir -p /etc/systemd/system/$u.service.d \
        && printf '[Service]\nExecStopPost=+/root/uos-failure-dump.sh %%n\n' > /etc/systemd/system/$u.service.d/uos-failure-dump.conf; \
    done
# After a base image upgrade: rebuild the indexes and record the new collation versions, before the
# applications start. shortcut: gives up after 30 min and starts over on the next start, raise it if a
# database is too large to reindex in that time.
RUN printf '[Service]\nExecStartPost=-/usr/bin/timeout 30m /root/uos-collation-refresh.sh %%i\n' > /etc/systemd/system/postgresql@.service.d/uos-collation-refresh.conf
# On a new container UniFi's restore installs the Network application version the volume was running
# over the image's, but the boot was planned from the image's unit. Ask for unifi.service again once
# the restore is done, so that what the restored unit needs first (unifi-init.service) is started too.
RUN mkdir -p /etc/systemd/system/ubnt-dpkg-restore.service.d \
    && printf '[Service]\nExecStartPost=-/bin/systemctl --no-block start unifi.service\n' > /etc/systemd/system/ubnt-dpkg-restore.service.d/uos-requeue-unifi.conf
# Its stop job waits 20 s for the poweroff/reboot hooks of a real console. A container stop is
# halt.target, which starts neither, so the wait only got the container killed at Docker's 10 s.
RUN systemctl mask shutdown-hooks-holder.service
# UniFi's own install runs uos-discovery-client on the host and points unifi-core at it through
# host.docker.internal. Here the client runs inside the container, on 127.0.0.1:11002, so point
# unifi-core there (this is what the app's default.yaml already says). grep fails the build if
# UniFi changes the file so the drift is noticed.
RUN sed -i 's|host\.docker\.internal:11002|127.0.0.1:11002|g' /etc/default/unifi-core_advanced* \
    && grep -q '127.0.0.1:11002' /etc/default/unifi-core_advanced

# Replaces upstream's ENTRYPOINT above (the last one wins): uos-fork-entrypoint.sh runs first and
# execs upstream's /root/uos-entrypoint.sh. Upstream's line stays so their edits around it merge.
ENTRYPOINT ["/root/uos-fork-entrypoint.sh"]
HEALTHCHECK --interval=60s --timeout=15s --start-period=5m --retries=3 CMD ["/root/uos-healthcheck.sh"]
