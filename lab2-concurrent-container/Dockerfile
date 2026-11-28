# Образ для конкурентного управления файлами в общем томе.
# util-linux даёт полноценный flock, но flock есть и в busybox — образ остаётся
# минимальным (alpine + один скрипт).
FROM docker.io/library/alpine:3.20

# mkdir/printf/od/tr/sleep/flock — busybox; ставим только то, чего нет
RUN apk add --no-cache util-linux

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY monitor.sh /usr/local/bin/monitor.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh /usr/local/bin/monitor.sh

# общий том монтируется сюда
VOLUME ["/data"]
ENV DATA_DIR=/data

# контейнер должен уметь писать в примонтированный том, поэтому root;
# для rootless-режима podman достаточно `--userns=keep-id`
USER root

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
