# Единый образ сервиса: статические Go-бинарники, база не нужна вовсе.
# Сборка бинарников — ./build.sh (CGO_ENABLED=0), поэтому FROM scratch.
FROM scratch

COPY dist/ /dist/

# По умолчанию — api. Роль выбирается через command в compose, поэтому здесь
# именно CMD (а не ENTRYPOINT): command переопределяет CMD, но не ENTRYPOINT.
CMD ["/dist/api"]
