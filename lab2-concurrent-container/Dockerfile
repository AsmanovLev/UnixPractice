FROM docker.io/library/alpine:3.20

RUN apk add --no-cache util-linux

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY monitor.sh /usr/local/bin/monitor.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh /usr/local/bin/monitor.sh

VOLUME ["/data"]
ENV DATA_DIR=/data

USER root

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
