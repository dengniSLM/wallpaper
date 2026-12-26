package repo

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"aurawall-server/internal/model"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// PostgresRepo 基于 PostgreSQL 与 JSONB 存储图片附属元数据与单调递增同步游标。
type PostgresRepo struct {
	pool *pgxpool.Pool
}

// NewPostgresRepo 建立 PostgreSQL 连接池并自动完成幂等表结构迁移。
func NewPostgresRepo(ctx context.Context, databaseURL string) (*PostgresRepo, error) {
	cfg, err := pgxpool.ParseConfig(databaseURL)
	if err != nil {
		return nil, err
	}
	cfg.MaxConns = 12
	cfg.MinConns = 1
	cfg.MaxConnIdleTime = 5 * time.Minute

	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, err
	}
	if err := pool.Ping(ctx); err != nil {
		pool.Close()
		return nil, err
	}

	r := &PostgresRepo{pool: pool}
	if err := r.ensureSchema(ctx); err != nil {
		pool.Close()
		return nil, err
	}
	return r, nil
}

func (r *PostgresRepo) ensureSchema(ctx context.Context) error {
	const ddl = `
CREATE SEQUENCE IF NOT EXISTS wallpaper_metadata_seq START WITH 1 INCREMENT BY 1;

CREATE TABLE IF NOT EXISTS wallpaper_metadata_records (
    content_hash      TEXT PRIMARY KEY,
    payload_json      JSONB NOT NULL,
    client_updated_at BIGINT NOT NULL,
    origin_device_id  TEXT NOT NULL DEFAULT '',
    server_seq        BIGINT NOT NULL,
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_wallpaper_metadata_server_seq
    ON wallpaper_metadata_records (server_seq);
`
	_, err := r.pool.Exec(ctx, ddl)
	return err
}

func (r *PostgresRepo) Close() error {
	if r.pool != nil {
		r.pool.Close()
	}
	return nil
}

func (r *PostgresRepo) Stats(ctx context.Context) (int64, int64, error) {
	var total, highSeq int64
	err := r.pool.QueryRow(ctx, `
		SELECT COUNT(*), COALESCE(MAX(server_seq), 0)
		FROM wallpaper_metadata_records
	`).Scan(&total, &highSeq)
	return total, highSeq, err
}

func (r *PostgresRepo) PushBatch(ctx context.Context, deviceID string, items []model.WallpaperMetadataRecord) (PushResult, error) {
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return PushResult{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()

	var accepted int
	var conflicts []model.WallpaperMetadataRecord

	for _, incoming := range items {
		if incoming.OriginDeviceID == "" {
			incoming.OriginDeviceID = deviceID
		}
		if incoming.ClientUpdatedAt <= 0 {
			incoming.ClientUpdatedAt = time.Now().UnixMilli()
		}

		var existingJSON []byte
		var existingSeq int64
		err := tx.QueryRow(ctx, `
			SELECT payload_json, server_seq
			FROM wallpaper_metadata_records
			WHERE content_hash = $1
			FOR UPDATE
		`, incoming.ContentHash).Scan(&existingJSON, &existingSeq)

		if errors.Is(err, pgx.ErrNoRows) {
			var newSeq int64
			if err := tx.QueryRow(ctx, `SELECT nextval('wallpaper_metadata_seq')`).Scan(&newSeq); err != nil {
				return PushResult{}, err
			}
			incoming.ServerSeq = newSeq
			rawJSON, err := json.Marshal(incoming)
			if err != nil {
				return PushResult{}, err
			}
			_, err = tx.Exec(ctx, `
				INSERT INTO wallpaper_metadata_records (
					content_hash, payload_json, client_updated_at, origin_device_id, server_seq, updated_at
				) VALUES ($1, $2, $3, $4, $5, NOW())
			`, incoming.ContentHash, rawJSON, incoming.ClientUpdatedAt, incoming.OriginDeviceID, newSeq)
			if err != nil {
				return PushResult{}, err
			}
			accepted++
			continue
		}
		if err != nil {
			return PushResult{}, err
		}

		var existing model.WallpaperMetadataRecord
		if err := json.Unmarshal(existingJSON, &existing); err != nil {
			return PushResult{}, err
		}
		existing.ServerSeq = existingSeq

		merged, shouldAdvance := model.MergeRecords(existing, incoming)
		if !shouldAdvance {
			conflicts = append(conflicts, existing)
			continue
		}

		var newSeq int64
		if err := tx.QueryRow(ctx, `SELECT nextval('wallpaper_metadata_seq')`).Scan(&newSeq); err != nil {
			return PushResult{}, err
		}
		merged.ServerSeq = newSeq
		if merged.OriginDeviceID == "" {
			merged.OriginDeviceID = deviceID
		}
		rawJSON, err := json.Marshal(merged)
		if err != nil {
			return PushResult{}, err
		}
		_, err = tx.Exec(ctx, `
			UPDATE wallpaper_metadata_records
			SET payload_json = $2,
			    client_updated_at = $3,
			    origin_device_id = $4,
			    server_seq = $5,
			    updated_at = NOW()
			WHERE content_hash = $1
		`, merged.ContentHash, rawJSON, merged.ClientUpdatedAt, merged.OriginDeviceID, newSeq)
		if err != nil {
			return PushResult{}, err
		}
		accepted++
	}

	var total, highSeq int64
	if err := tx.QueryRow(ctx, `
		SELECT COUNT(*), COALESCE(MAX(server_seq), 0)
		FROM wallpaper_metadata_records
	`).Scan(&total, &highSeq); err != nil {
		return PushResult{}, err
	}

	if err := tx.Commit(ctx); err != nil {
		return PushResult{}, err
	}

	return PushResult{
		Accepted:     accepted,
		MaxSeq:       highSeq,
		TotalRecords: total,
		Conflicts:    conflicts,
	}, nil
}

func (r *PostgresRepo) PullChanges(ctx context.Context, sinceSeq int64, limit int) (PullResult, error) {
	if limit <= 0 {
		limit = 200
	}
	if limit > 500 {
		limit = 500
	}

	total, highSeq, err := r.Stats(ctx)
	if err != nil {
		return PullResult{}, err
	}

	rows, err := r.pool.Query(ctx, `
		SELECT payload_json, server_seq
		FROM wallpaper_metadata_records
		WHERE server_seq > $1
		ORDER BY server_seq ASC
		LIMIT $2
	`, sinceSeq, limit+1)
	if err != nil {
		return PullResult{}, err
	}
	defer rows.Close()

	items := make([]model.WallpaperMetadataRecord, 0, limit)
	hasMore := false
	nextSeq := sinceSeq

	for rows.Next() {
		if len(items) == limit {
			hasMore = true
			break
		}
		var rawJSON []byte
		var seq int64
		if err := rows.Scan(&rawJSON, &seq); err != nil {
			return PullResult{}, err
		}
		var rec model.WallpaperMetadataRecord
		if err := json.Unmarshal(rawJSON, &rec); err != nil {
			return PullResult{}, err
		}
		rec.ServerSeq = seq
		items = append(items, rec)
		nextSeq = seq
	}
	if err := rows.Err(); err != nil {
		return PullResult{}, err
	}

	if !hasMore && len(items) == 0 && highSeq >= sinceSeq {
		nextSeq = sinceSeq
	}

	return PullResult{
		Items:        items,
		NextSeq:      nextSeq,
		HasMore:      hasMore,
		HighSeq:      highSeq,
		TotalRecords: total,
	}, nil
}
