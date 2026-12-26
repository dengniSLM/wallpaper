package repo

import (
	"context"

	"aurawall-server/internal/model"
)

// PushResult 汇总一次批量推送的落库结果。
type PushResult struct {
	Accepted     int
	MaxSeq       int64
	TotalRecords int64
	Conflicts    []model.WallpaperMetadataRecord
}

// PullResult 汇总一次按 server_seq 游标增量拉取的结果。
type PullResult struct {
	Items        []model.WallpaperMetadataRecord
	NextSeq      int64
	HasMore      bool
	HighSeq      int64
	TotalRecords int64
}

// Repository 定义壁纸附属元数据持久化仓储接口（支持 PostgreSQL 生产实现与内存测试实现）。
type Repository interface {
	Stats(ctx context.Context) (totalRecords int64, highSeq int64, err error)
	PushBatch(ctx context.Context, deviceID string, items []model.WallpaperMetadataRecord) (PushResult, error)
	PullChanges(ctx context.Context, sinceSeq int64, limit int) (PullResult, error)
	Close() error
}
