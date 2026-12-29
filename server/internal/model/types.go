package model

import (
	"encoding/hex"
	"strings"
)

// ServerVersion 为当前元数据同步服务端协议版本号。
const ServerVersion = "1.0.0"

// 统一 API 错误码常量
const (
	ErrCodeBadRequest   = "ERR_BAD_REQUEST"
	ErrCodeUnauthorized = "ERR_UNAUTHORIZED"
	ErrCodeInternal     = "ERR_INTERNAL"
)

// TagEntry 描述单条壁纸标签（不含本地路径耦合的 folder 映射标签）。
type TagEntry struct {
	ID         string   `json:"id,omitempty"`
	Name       string   `json:"name"`
	Source     string   `json:"source"`
	Confidence *float64 `json:"confidence,omitempty"`
}

// WallpaperMetadataRecord 描述以纯内容指纹 contentHash 为唯一主键的单张图片附属元数据。
type WallpaperMetadataRecord struct {
	ContentHash      string     `json:"contentHash"`
	FileSizeBytes    int64      `json:"fileSizeBytes"`
	PixelWidth       int        `json:"pixelWidth"`
	PixelHeight      int        `json:"pixelHeight"`
	PrimaryHex       string     `json:"primaryHex"`
	PaletteHexList   []string   `json:"paletteHexList"`
	StandardColor    string     `json:"standardColor"`
	Brightness       string     `json:"brightness"`
	Warmth           string     `json:"warmth"`
	StyleCategory    string     `json:"styleCategory"`
	Tags             []TagEntry `json:"tags"`
	IsAnalyzed                 bool       `json:"isAnalyzed"`
	IsFavorite                 bool       `json:"isFavorite"`
	IsGlobalBlocked            bool       `json:"isGlobalBlocked"`
	ContentRating              *string    `json:"contentRating,omitempty"`
	IsRatingManuallyOverridden *bool      `json:"isRatingManuallyOverridden,omitempty"`
	FocalPointX                *float64   `json:"focalPointX,omitempty"`
	FocalPointY                *float64   `json:"focalPointY,omitempty"`
	IsFocalManuallyOverridden  *bool      `json:"isFocalPointManuallyOverridden,omitempty"`
	SourcePlatform             string     `json:"sourcePlatform"`
	SourcePageURL    *string    `json:"sourcePageUrl,omitempty"`
	OriginalImageURL *string    `json:"originalImageUrl,omitempty"`
	OriginalTitle    *string    `json:"originalTitle,omitempty"`
	AuthorName       *string    `json:"authorName,omitempty"`
	AuthorID         *string    `json:"authorId,omitempty"`
	ArtworkID        *string    `json:"artworkId,omitempty"`
	MetadataFetched  bool       `json:"metadataFetched"`
	ClientUpdatedAt  int64      `json:"clientUpdatedAt"`
	OriginDeviceID   string     `json:"originDeviceId,omitempty"`
	ServerSeq        int64      `json:"serverSeq,omitempty"`
}

// NormalizeAndValidate 规范化哈希格式、剥离可能混入的文件夹标签并校验记录合法性。
func (r *WallpaperMetadataRecord) NormalizeAndValidate() bool {
	cleanedHash := strings.ToLower(strings.TrimSpace(r.ContentHash))
	if len(cleanedHash) < 16 || len(cleanedHash) > 128 {
		return false
	}
	if _, err := hex.DecodeString(cleanedHash); err != nil {
		return false
	}
	r.ContentHash = cleanedHash

	// 过滤 folder 映射标签并按名称不区分大小写去重
	seen := make(map[string]struct{}, len(r.Tags))
	cleanTags := make([]TagEntry, 0, len(r.Tags))
	for _, t := range r.Tags {
		name := strings.TrimSpace(t.Name)
		if name == "" || strings.EqualFold(t.Source, "folder") {
			continue
		}
		key := strings.ToLower(name)
		if _, exists := seen[key]; exists {
			continue
		}
		seen[key] = struct{}{}
		t.Name = name
		cleanTags = append(cleanTags, t)
	}
	r.Tags = cleanTags
	if r.PaletteHexList == nil {
		r.PaletteHexList = []string{}
	}
	if r.FocalPointX != nil {
		v := clampUnit(*r.FocalPointX)
		r.FocalPointX = &v
	}
	if r.FocalPointY != nil {
		v := clampUnit(*r.FocalPointY)
		r.FocalPointY = &v
	}
	return true
}

func clampUnit(v float64) float64 {
	if v < 0 {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}

// MergeRecords 对同一 contentHash 的存量记录与新推送记录执行时间戳优先 (LWW) + 已完成分析字段防冲刷保护合并。
// 返回合并后的记录，以及是否应采纳此次更新并推进 server_seq。
func MergeRecords(existing, incoming WallpaperMetadataRecord) (WallpaperMetadataRecord, bool) {
	if incoming.ClientUpdatedAt >= existing.ClientUpdatedAt {
		merged := incoming
		// 防白板冲刷保护：若新推记录尚未完成离线视觉分析，但旧记录已完成分析，保留旧记录的色彩与尺寸特征
		if !merged.IsAnalyzed && existing.IsAnalyzed {
			merged.IsAnalyzed = true
			merged.PixelWidth = existing.PixelWidth
			merged.PixelHeight = existing.PixelHeight
			merged.PrimaryHex = existing.PrimaryHex
			merged.PaletteHexList = existing.PaletteHexList
			merged.StandardColor = existing.StandardColor
			merged.Brightness = existing.Brightness
			merged.Warmth = existing.Warmth
			if merged.StyleCategory == "" || merged.StyleCategory == "其他创意" {
				merged.StyleCategory = existing.StyleCategory
			}
			merged.Tags = mergeMissingTags(merged.Tags, existing.Tags)
		}
		// 防原站元数据回退保护：若新推记录未拉取过原站信息，但旧记录已拉取，保留原站作品信息
		if !merged.MetadataFetched && existing.MetadataFetched {
			merged.MetadataFetched = true
			if merged.SourcePlatform == "" || merged.SourcePlatform == "local" {
				merged.SourcePlatform = existing.SourcePlatform
			}
			if merged.ArtworkID == nil {
				merged.ArtworkID = existing.ArtworkID
			}
			if merged.OriginalTitle == nil {
				merged.OriginalTitle = existing.OriginalTitle
			}
			if merged.AuthorName == nil {
				merged.AuthorName = existing.AuthorName
			}
			if merged.AuthorID == nil {
				merged.AuthorID = existing.AuthorID
			}
			if merged.SourcePageURL == nil {
				merged.SourcePageURL = existing.SourcePageURL
			}
			if merged.OriginalImageURL == nil {
				merged.OriginalImageURL = existing.OriginalImageURL
			}
			merged.Tags = mergeMissingTags(merged.Tags, existing.Tags)
		}
		// 内容分级保护：若新推记录非手动覆盖而存量记录为用户手动覆盖，保留手动覆盖结论；若新推尚未评估分级则保留存量分级
		if !isTruePtr(merged.IsRatingManuallyOverridden) && isTruePtr(existing.IsRatingManuallyOverridden) {
			merged.IsRatingManuallyOverridden = existing.IsRatingManuallyOverridden
			merged.ContentRating = existing.ContentRating
		} else if (merged.ContentRating == nil || *merged.ContentRating == "") && existing.ContentRating != nil && *existing.ContentRating != "" {
			merged.ContentRating = existing.ContentRating
		}
		// 视觉焦点防冲刷保护：手动锁定优先于自动检测；新推尚未定焦时无损继承存量焦点
		if !isTruePtr(merged.IsFocalManuallyOverridden) && isTruePtr(existing.IsFocalManuallyOverridden) && existing.FocalPointX != nil && existing.FocalPointY != nil {
			merged.IsFocalManuallyOverridden = existing.IsFocalManuallyOverridden
			merged.FocalPointX = existing.FocalPointX
			merged.FocalPointY = existing.FocalPointY
		} else if (merged.FocalPointX == nil || merged.FocalPointY == nil) && existing.FocalPointX != nil && existing.FocalPointY != nil {
			merged.FocalPointX = existing.FocalPointX
			merged.FocalPointY = existing.FocalPointY
		}
		return merged, true
	}

	// incoming 时间戳早于服务端存量记录：默认触发 LWW 冲突回传存量新版本，除非存量尚未分析而 incoming 恰好补齐了分析或原站数据
	enriched := existing
	supplemented := false
	if !existing.IsAnalyzed && incoming.IsAnalyzed {
		enriched.IsAnalyzed = true
		enriched.PixelWidth = incoming.PixelWidth
		enriched.PixelHeight = incoming.PixelHeight
		enriched.PrimaryHex = incoming.PrimaryHex
		enriched.PaletteHexList = incoming.PaletteHexList
		enriched.StandardColor = incoming.StandardColor
		enriched.Brightness = incoming.Brightness
		enriched.Warmth = incoming.Warmth
		if enriched.StyleCategory == "" || enriched.StyleCategory == "其他创意" {
			enriched.StyleCategory = incoming.StyleCategory
		}
		enriched.Tags = mergeMissingTags(enriched.Tags, incoming.Tags)
		supplemented = true
	}
	if !existing.MetadataFetched && incoming.MetadataFetched {
		enriched.MetadataFetched = true
		if enriched.SourcePlatform == "" || enriched.SourcePlatform == "local" {
			enriched.SourcePlatform = incoming.SourcePlatform
		}
		if enriched.ArtworkID == nil {
			enriched.ArtworkID = incoming.ArtworkID
		}
		if enriched.OriginalTitle == nil {
			enriched.OriginalTitle = incoming.OriginalTitle
		}
		if enriched.AuthorName == nil {
			enriched.AuthorName = incoming.AuthorName
		}
		if enriched.AuthorID == nil {
			enriched.AuthorID = incoming.AuthorID
		}
		if enriched.SourcePageURL == nil {
			enriched.SourcePageURL = incoming.SourcePageURL
		}
		if enriched.OriginalImageURL == nil {
			enriched.OriginalImageURL = incoming.OriginalImageURL
		}
		enriched.Tags = mergeMissingTags(enriched.Tags, incoming.Tags)
		supplemented = true
	}
	if !isTruePtr(existing.IsRatingManuallyOverridden) {
		if isTruePtr(incoming.IsRatingManuallyOverridden) && incoming.ContentRating != nil && *incoming.ContentRating != "" {
			enriched.IsRatingManuallyOverridden = incoming.IsRatingManuallyOverridden
			enriched.ContentRating = incoming.ContentRating
			supplemented = true
		} else if (existing.ContentRating == nil || *existing.ContentRating == "") && incoming.ContentRating != nil && *incoming.ContentRating != "" {
			enriched.ContentRating = incoming.ContentRating
			supplemented = true
		}
	}
	if !isTruePtr(existing.IsFocalManuallyOverridden) && incoming.FocalPointX != nil && incoming.FocalPointY != nil {
		if isTruePtr(incoming.IsFocalManuallyOverridden) {
			enriched.IsFocalManuallyOverridden = incoming.IsFocalManuallyOverridden
			enriched.FocalPointX = incoming.FocalPointX
			enriched.FocalPointY = incoming.FocalPointY
			supplemented = true
		} else if existing.FocalPointX == nil || existing.FocalPointY == nil {
			enriched.FocalPointX = incoming.FocalPointX
			enriched.FocalPointY = incoming.FocalPointY
			supplemented = true
		}
	}

	return enriched, supplemented
}

func isTruePtr(p *bool) bool {
	return p != nil && *p
}

func mergeMissingTags(primary, secondary []TagEntry) []TagEntry {
	seen := make(map[string]struct{}, len(primary)+len(secondary))
	out := make([]TagEntry, 0, len(primary)+len(secondary))
	for _, t := range primary {
		key := strings.ToLower(strings.TrimSpace(t.Name))
		if key == "" {
			continue
		}
		seen[key] = struct{}{}
		out = append(out, t)
	}
	for _, t := range secondary {
		key := strings.ToLower(strings.TrimSpace(t.Name))
		if key == "" {
			continue
		}
		if _, exists := seen[key]; !exists {
			seen[key] = struct{}{}
			out = append(out, t)
		}
	}
	return out
}

// StatusResponse 为 GET /api/v1/status 响应体。
type StatusResponse struct {
	Status       string `json:"status"`
	Service      string `json:"service"`
	Version      string `json:"version"`
	TotalRecords int64  `json:"totalRecords"`
	HighSeq      int64  `json:"highSeq"`
	ServerTimeMs int64  `json:"serverTimeMs"`
}

// PushRequest 为 POST /api/v1/sync/push 请求体。
type PushRequest struct {
	DeviceID   string                    `json:"deviceId"`
	DeviceName string                    `json:"deviceName,omitempty"`
	Items      []WallpaperMetadataRecord `json:"items"`
}

// PushResponse 为 POST /api/v1/sync/push 响应体。
type PushResponse struct {
	Accepted     int                       `json:"accepted"`
	MaxSeq       int64                     `json:"maxSeq"`
	TotalRecords int64                     `json:"totalRecords"`
	Conflicts    []WallpaperMetadataRecord `json:"conflicts,omitempty"`
}

// PullResponse 为 GET /api/v1/sync/changes 响应体。
type PullResponse struct {
	Items        []WallpaperMetadataRecord `json:"items"`
	NextSeq      int64                     `json:"nextSeq"`
	HasMore      bool                      `json:"hasMore"`
	HighSeq      int64                     `json:"highSeq"`
	TotalRecords int64                     `json:"totalRecords"`
}

// ErrorResponse 为统一错误响应体。
type ErrorResponse struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}
