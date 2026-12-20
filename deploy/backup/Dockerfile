# The backup sidecar for bureau-server: hourly VACUUM INTO, age encryption, upload with rclone.
# See backup.sh for its settings. Build: docker build -t bureau-backup deploy/backup
FROM alpine:3.22
RUN apk add --no-cache sqlite age rclone tini ca-certificates \
    && adduser -D -H -u 10001 -s /sbin/nologin bureau
COPY --chmod=755 backup.sh /usr/local/bin/backup.sh
USER 10001:10001
WORKDIR /tmp
ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/backup.sh"]
CMD ["loop"]
