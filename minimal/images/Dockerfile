# Builds any app under ../apps: docker build --build-arg APP=sentiment ../apps
# The Go toolchain lives in the first stage, so the host needs only Docker.
FROM golang:1.26-alpine AS build
ARG APP
WORKDIR /src
COPY shared shared
COPY ${APP}/app ${APP}/app
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    cd ${APP}/app && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/app ./cmd/${APP}

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/app /app
ENV PORT=8080 HOME=/tmp
ENTRYPOINT ["/app"]
