package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"aurawall-server/internal/api"
	"aurawall-server/internal/config"
	"aurawall-server/internal/repo"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	logger := slog.New(slog.NewTextHandler(os.Stderr, nil))
	slog.SetDefault(logger)

	cfg, err := config.ParseFromEnv(os.Getenv)
	if err != nil {
		fmt.Fprintf(os.Stderr, "aurawall-server 配置错误: %v\n", err)
		os.Exit(1)
	}

	startupCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	pgRepo, err := repo.NewPostgresRepo(startupCtx, cfg.DatabaseURL)
	cancel()
	if err != nil {
		fmt.Fprintf(os.Stderr, "aurawall-server 连接 PostgreSQL 失败: %v\n", err)
		os.Exit(1)
	}
	defer func() { _ = pgRepo.Close() }()

	srv := api.NewServer(cfg, pgRepo)
	httpSrv := &http.Server{
		Addr:              cfg.ListenAddr,
		Handler:           srv.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
	}

	errCh := make(chan error, 1)
	go func() {
		logger.Info("AuraWall 元数据同步中心已启动", "listen_addr", cfg.ListenAddr)
		if serveErr := httpSrv.ListenAndServe(); serveErr != nil && !errors.Is(serveErr, http.ErrServerClosed) {
			errCh <- serveErr
			return
		}
		errCh <- nil
	}()

	select {
	case serveErr := <-errCh:
		if serveErr != nil {
			fmt.Fprintf(os.Stderr, "aurawall-server 运行异常: %v\n", serveErr)
			os.Exit(1)
		}
	case <-ctx.Done():
		logger.Info("正在优雅关闭 AuraWall 元数据同步中心...")
		shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer shutdownCancel()
		_ = httpSrv.Shutdown(shutdownCtx)
		<-errCh
	}
}
