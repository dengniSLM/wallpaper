package config

import (
	"errors"
	"fmt"
	"strconv"
	"strings"
)

// Config 描述 AuraWall 自部署元数据中心服务端的运行配置。
type Config struct {
	ListenAddr   string
	DatabaseURL  string
	APIToken     string
	MaxPushBatch int
}

// ParseFromEnv 从环境变量解析并校验服务端运行配置。
func ParseFromEnv(getenv func(string) string) (Config, error) {
	listenAddr := strings.TrimSpace(getenv("LISTEN_ADDR"))
	if listenAddr == "" {
		listenAddr = ":27185"
	}

	dbURL := strings.TrimSpace(getenv("DATABASE_URL"))
	if dbURL == "" {
		return Config{}, errors.New("环境变量 DATABASE_URL 不能为空（例如 postgres://user:pass@postgres:5432/aurawall?sslmode=disable）")
	}

	apiToken := strings.TrimSpace(getenv("API_TOKEN"))
	if len(apiToken) < 8 {
		return Config{}, errors.New("环境变量 API_TOKEN 长度至少需要 8 个字符以保障接口安全")
	}

	maxPushBatch := 200
	if rawMax := strings.TrimSpace(getenv("MAX_PUSH_BATCH")); rawMax != "" {
		n, err := strconv.Atoi(rawMax)
		if err != nil || n < 1 || n > 2000 {
			return Config{}, fmt.Errorf("无效的 MAX_PUSH_BATCH 值 %q（允许范围 1..2000）", rawMax)
		}
		maxPushBatch = n
	}

	return Config{
		ListenAddr:   listenAddr,
		DatabaseURL:  dbURL,
		APIToken:     apiToken,
		MaxPushBatch: maxPushBatch,
	}, nil
}
