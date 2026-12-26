package repo

import (
	"context"
	"sort"
	"sync"
	"time"

	"aurawall-server/internal/model"
)

// MemoryRepo 提供与 PostgresRepo 语义严格一致的线程安全内存仓储（用于离线单元测试与协议集成验证）。
type MemoryRepo struct {
	mu      sync.RWMutex
	seq     int64
	records map[string]model.WallpaperMetadataRecord
}

// NewMemoryRepo 创建空的内存元数据仓储实例。
func NewMemoryRepo() *MemoryRepo {
	return &MemoryRepo{
		records: make(map[string]model.WallpaperMetadataRecord),
	}
}

func (m *MemoryRepo) Close() error {
	return nil
}

func (m *MemoryRepo) Stats(_ context.Context) (int64, int64, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return int64(len(m.records)), m.seq, nil
}

func (m *MemoryRepo) PushBatch(_ context.Context, deviceID string, items []model.WallpaperMetadataRecord) (PushResult, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	var accepted int
	var conflicts []model.WallpaperMetadataRecord

	for _, incoming := range items {
		if incoming.OriginDeviceID == "" {
			incoming.OriginDeviceID = deviceID
		}
		if incoming.ClientUpdatedAt <= 0 {
			incoming.ClientUpdatedAt = time.Now().UnixMilli()
		}

		existing, ok := m.records[incoming.ContentHash]
		if !ok {
			m.seq++
			incoming.ServerSeq = m.seq
			m.records[incoming.ContentHash] = cloneRecord(incoming)
			accepted++
			continue
		}

		merged, shouldAdvance := model.MergeRecords(existing, incoming)
		if !shouldAdvance {
			conflicts = append(conflicts, cloneRecord(existing))
			continue
		}

		m.seq++
		merged.ServerSeq = m.seq
		if merged.OriginDeviceID == "" {
			merged.OriginDeviceID = deviceID
		}
		m.records[merged.ContentHash] = cloneRecord(merged)
		accepted++
	}

	return PushResult{
		Accepted:     accepted,
		MaxSeq:       m.seq,
		TotalRecords: int64(len(m.records)),
		Conflicts:    conflicts,
	}, nil
}

func (m *MemoryRepo) PullChanges(_ context.Context, sinceSeq int64, limit int) (PullResult, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()

	if limit <= 0 {
		limit = 200
	}
	if limit > 500 {
		limit = 500
	}

	matched := make([]model.WallpaperMetadataRecord, 0)
	for _, rec := range m.records {
		if rec.ServerSeq > sinceSeq {
			matched = append(matched, cloneRecord(rec))
		}
	}
	sort.Slice(matched, func(i, j int) bool {
		return matched[i].ServerSeq < matched[j].ServerSeq
	})

	hasMore := false
	if len(matched) > limit {
		hasMore = true
		matched = matched[:limit]
	}

	nextSeq := sinceSeq
	if len(matched) > 0 {
		nextSeq = matched[len(matched)-1].ServerSeq
	}

	return PullResult{
		Items:        matched,
		NextSeq:      nextSeq,
		HasMore:      hasMore,
		HighSeq:      m.seq,
		TotalRecords: int64(len(m.records)),
	}, nil
}

func cloneRecord(r model.WallpaperMetadataRecord) model.WallpaperMetadataRecord {
	cp := r
	if r.PaletteHexList != nil {
		cp.PaletteHexList = append([]string(nil), r.PaletteHexList...)
	}
	if r.Tags != nil {
		cp.Tags = append([]model.TagEntry(nil), r.Tags...)
	}
	return cp
}
