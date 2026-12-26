# 构建阶段
FROM golang:1.26-alpine AS builder

WORKDIR /app

COPY go.mod go.sum ./
RUN go mod download

COPY cmd ./cmd
COPY internal ./internal

RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-w -s" -o aurawall-server ./cmd/aurawall-server

# 运行阶段
FROM alpine:3.21

WORKDIR /app

RUN apk add --no-cache ca-certificates tzdata wget \
    && adduser -D -u 1000 aurawall \
    && chown -R aurawall:aurawall /app

COPY --from=builder /app/aurawall-server /usr/local/bin/aurawall-server

USER aurawall

ENV TZ=Asia/Shanghai \
    LISTEN_ADDR=":27185"

EXPOSE 27185

ENTRYPOINT ["aurawall-server"]
