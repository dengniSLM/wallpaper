package api_test

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"sync"
	"testing"

	"aurawall-server/internal/api"
	"aurawall-server/internal/config"
	"aurawall-server/internal/model"
	"aurawall-server/internal/repo"
)

const testToken = "aurawall-secret-token-2026"

func newTestServer() *httptest.Server {
	cfg := config.Config{
		ListenAddr:   ":0",
		DatabaseURL:  "postgres://unused",
		APIToken:     testToken,
		MaxPushBatch: 200,
	}
	mem := repo.NewMemoryRepo()
	srv := api.NewServer(cfg, mem)
	return httptest.NewServer(srv.Handler())
}

func strPtr(s string) *string { return &s }

func TestAuthAndHealthz(t *testing.T) {
	ts := newTestServer()
	defer ts.Close()

	// 1. /healthz 无需 Token
	resp, err := http.Get(ts.URL + "/healthz")
	if err != nil {
		t.Fatalf("healthz failed: %v", err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200, got %d", resp.StatusCode)
	}

	// 2. /api/v1/status 无 Token 应返回 401
	resp2, err := http.Get(ts.URL + "/api/v1/status")
	if err != nil {
		t.Fatalf("status failed: %v", err)
	}
	resp2.Body.Close()
	if resp2.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", resp2.StatusCode)
	}

	// 3. 携带正确 Bearer Token 返回 200
	req, _ := http.NewRequest(http.MethodGet, ts.URL+"/api/v1/status", nil)
	req.Header.Set("Authorization", "Bearer "+testToken)
	resp3, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("auth status failed: %v", err)
	}
	defer resp3.Body.Close()
	if resp3.StatusCode != http.StatusOK {
		t.Fatalf("expected 200, got %d", resp3.StatusCode)
	}
	var st model.StatusResponse
	if err := json.NewDecoder(resp3.Body).Decode(&st); err != nil {
		t.Fatalf("decode status: %v", err)
	}
	if st.TotalRecords != 0 || st.HighSeq != 0 {
		t.Fatalf("unexpected initial stats: %+v", st)
	}
}

func TestPushPullFolderStripAndLWWMerge(t *testing.T) {
	ts := newTestServer()
	defer ts.Close()

	hashA := "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"
	hashB := "b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90a1"

	pushReq := model.PushRequest{
		DeviceID:   "mac-studio",
		DeviceName: "Mac Studio",
		Items: []model.WallpaperMetadataRecord{
			{
				ContentHash:     strings.ToUpperIfNeeded(hashA),
				FileSizeBytes:   8192000,
				PixelWidth:      3840,
				PixelHeight:     2160,
				PrimaryHex:      "#1E3A8A",
				PaletteHexList:  []string{"#1E3A8A", "#60A5FA"},
				StandardColor:   "blue",
				Brightness:      "dark",
				Warmth:          "cool",
				StyleCategory:   "动漫插画",
				IsAnalyzed:      true,
				IsFavorite:      true,
				SourcePlatform:  "pixiv",
				ArtworkID:       strPtr("113245678"),
				OriginalTitle:   strPtr("フリーナ"),
				AuthorName:      strPtr("水神画师"),
				MetadataFetched: true,
				Tags: []model.TagEntry{
					{ID: "character:芙宁娜", Name: "芙宁娜", Source: "character"},
					{ID: "folder:旧目录名", Name: "旧目录名", Source: "folder"}, // 应被服务端自动剥离
					{ID: "manual:精选", Name: "精选", Source: "manual"},
				},
				ClientUpdatedAt: 1000,
			},
			{
				ContentHash:     hashB,
				FileSizeBytes:   4096000,
				PixelWidth:      2560,
				PixelHeight:     1440,
				PrimaryHex:      "#10B981",
				StandardColor:   "green",
				StyleCategory:   "自然风景",
				IsAnalyzed:      true,
				ClientUpdatedAt: 1005,
			},
		},
	}

	// 执行首次推送
	pushRes := doPush(t, ts.URL, pushReq)
	if pushRes.Accepted != 2 || pushRes.MaxSeq != 2 || pushRes.TotalRecords != 2 {
		t.Fatalf("unexpected push result: %+v", pushRes)
	}

	// 分页拉取 (limit=1)
	page1 := doPull(t, ts.URL, 0, 1)
	if len(page1.Items) != 1 || !page1.HasMore || page1.NextSeq != 1 {
		t.Fatalf("unexpected page1: %+v", page1)
	}
	// 验证 folder 标签已被剥离，且保留了 character 和 manual
	if len(page1.Items[0].Tags) != 2 {
		t.Fatalf("expected 2 non-folder tags, got %+v", page1.Items[0].Tags)
	}

	page2 := doPull(t, ts.URL, page1.NextSeq, 10)
	if len(page2.Items) != 1 || page2.HasMore || page2.NextSeq != 2 {
		t.Fatalf("unexpected page2: %+v", page2)
	}

	// 测试旧时间戳推送触发 LWW 冲突回传，不覆盖新数据
	stalePush := model.PushRequest{
		DeviceID: "macbook-air",
		Items: []model.WallpaperMetadataRecord{
			{
				ContentHash:     hashA,
				IsFavorite:      false,
				IsAnalyzed:      true,
				MetadataFetched: true,
				ClientUpdatedAt: 500, // 比 1000 更旧
			},
		},
	}
	staleRes := doPush(t, ts.URL, stalePush)
	if staleRes.Accepted != 0 || len(staleRes.Conflicts) != 1 || !staleRes.Conflicts[0].IsFavorite {
		t.Fatalf("expected LWW conflict returning newer record, got %+v", staleRes)
	}

	// 测试新电脑刚导入未分析的白板记录（时间戳 2000 更新，但 IsAnalyzed=false, IsFavorite=true）不会冲掉已有的 AI 分析与原站信息
	blankUpdate := model.PushRequest{
		DeviceID: "macbook-air",
		Items: []model.WallpaperMetadataRecord{
			{
				ContentHash:     hashA,
				IsAnalyzed:      false,
				MetadataFetched: false,
				IsFavorite:      true,
				IsGlobalBlocked: true, // 用户在新电脑操作了屏蔽
				Tags: []model.TagEntry{
					{Name: "新电脑手动标签", Source: "manual"},
				},
				ClientUpdatedAt: 2000,
			},
		},
	}
	mergeRes := doPush(t, ts.URL, blankUpdate)
	if mergeRes.Accepted != 1 || mergeRes.MaxSeq != 3 {
		t.Fatalf("expected merged update accepted, got %+v", mergeRes)
	}

	delta := doPull(t, ts.URL, 2, 10)
	if len(delta.Items) != 1 {
		t.Fatalf("expected 1 delta item, got %d", len(delta.Items))
	}
	got := delta.Items[0]
	if !got.IsAnalyzed || !got.MetadataFetched || !got.IsGlobalBlocked {
		t.Fatalf("expected AI & platform metadata preserved alongside new block state: %+v", got)
	}
	if got.ArtworkID == nil || *got.ArtworkID != "113245678" || len(got.Tags) != 3 {
		t.Fatalf("expected preserved artworkId and 3 merged tags, got artwork=%v tags=%+v", got.ArtworkID, got.Tags)
	}
}

func TestContentRatingManualOverrideProtection(t *testing.T) {
	ts := newTestServer()
	defer ts.Close()

	hash := "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
	safeStr := "safe"
	r18Str := "r18"
	manualTrue := true

	// 1. 设备 A 用户手动锁定为 safe
	res1 := doPush(t, ts.URL, model.PushRequest{
		DeviceID: "mac-a",
		Items: []model.WallpaperMetadataRecord{
			{
				ContentHash:                hash,
				IsAnalyzed:                 true,
				ContentRating:              &safeStr,
				IsRatingManuallyOverridden: &manualTrue,
				ClientUpdatedAt:            1000,
			},
		},
	})
	if res1.Accepted != 1 {
		t.Fatalf("expected push 1 accepted, got %+v", res1)
	}

	// 2. 设备 B 推送较新时间戳的自动识别 r18（未带 manualOverride），服务端应保护用户的手动 safe 结论
	res2 := doPush(t, ts.URL, model.PushRequest{
		DeviceID: "mac-b",
		Items: []model.WallpaperMetadataRecord{
			{
				ContentHash:     hash,
				IsAnalyzed:      true,
				ContentRating:   &r18Str,
				ClientUpdatedAt: 2000,
			},
		},
	})
	if res2.Accepted != 1 {
		t.Fatalf("expected push 2 accepted, got %+v", res2)
	}

	pulled := doPull(t, ts.URL, 0, 10)
	if len(pulled.Items) != 1 {
		t.Fatalf("expected 1 pulled item, got %d", len(pulled.Items))
	}
	got := pulled.Items[0]
	if got.ContentRating == nil || *got.ContentRating != "safe" {
		t.Fatalf("expected manual safe rating preserved, got %v", got.ContentRating)
	}
	if got.IsRatingManuallyOverridden == nil || !*got.IsRatingManuallyOverridden {
		t.Fatalf("expected isRatingManuallyOverridden=true preserved, got %v", got.IsRatingManuallyOverridden)
	}
}

func TestManualFocalPointProtectedAgainstAutoOverwrite(t *testing.T) {
	ts := newTestServer()
	defer ts.Close()

	hash := "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
	manualX, manualY := 0.44, 0.18
	manualFlag := true
	autoX, autoY := 0.50, 0.36

	// 1. 设备 A 推送用户手动微调锁定的视觉焦点
	_ = doPush(t, ts.URL, model.PushRequest{
		DeviceID: "mac-a",
		Items: []model.WallpaperMetadataRecord{
			{
				ContentHash:               hash,
				PixelWidth:                1280,
				PixelHeight:               2560,
				IsAnalyzed:                true,
				FocalPointX:               &manualX,
				FocalPointY:               &manualY,
				IsFocalManuallyOverridden: &manualFlag,
				ClientUpdatedAt:           1000,
			},
		},
	})

	// 2. 设备 B 推送时间戳更新但非手动锁定的自动焦点 -> 手动焦点必须受到防冲刷保护
	_ = doPush(t, ts.URL, model.PushRequest{
		DeviceID: "mac-b",
		Items: []model.WallpaperMetadataRecord{
			{
				ContentHash:     hash,
				PixelWidth:      1280,
				PixelHeight:     2560,
				IsAnalyzed:      true,
				FocalPointX:     &autoX,
				FocalPointY:     &autoY,
				ClientUpdatedAt: 2000,
			},
		},
	})

	pulled := doPull(t, ts.URL, 0, 10)
	if len(pulled.Items) != 1 {
		t.Fatalf("expected 1 record, got %d", len(pulled.Items))
	}
	got := pulled.Items[0]
	if got.IsFocalManuallyOverridden == nil || !*got.IsFocalManuallyOverridden {
		t.Fatalf("expected isFocalPointManuallyOverridden=true preserved, got %v", got.IsFocalManuallyOverridden)
	}
	if got.FocalPointX == nil || *got.FocalPointX != manualX || got.FocalPointY == nil || *got.FocalPointY != manualY {
		t.Fatalf("expected manual focal (0.44, 0.18) preserved, got (%v, %v)", got.FocalPointX, got.FocalPointY)
	}
}

func TestConcurrentPushPullSafety(t *testing.T) {
	ts := newTestServer()
	defer ts.Close()

	var wg sync.WaitGroup
	for g := 0; g < 6; g++ {
		wg.Add(1)
		go func(worker int) {
			defer wg.Done()
			hash := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcde" + string(rune('0'+worker))
			_ = doPush(t, ts.URL, model.PushRequest{
				DeviceID: "worker",
				Items: []model.WallpaperMetadataRecord{
					{
						ContentHash:     hash,
						PixelWidth:      1920,
						PixelHeight:     1080,
						IsAnalyzed:      true,
						ClientUpdatedAt: int64(1000 + worker),
					},
				},
			})
			_ = doPull(t, ts.URL, 0, 50)
		}(g)
	}
	wg.Wait()
}

var strings = struct {
	ToUpperIfNeeded func(string) string
}{
	ToUpperIfNeeded: func(s string) string {
		out := []byte(s)
		for i := range out {
			if out[i] >= 'a' && out[i] <= 'f' {
				out[i] = out[i] - 'a' + 'A'
			}
		}
		return string(out)
	},
}

func doPush(t *testing.T, baseURL string, payload model.PushRequest) model.PushResponse {
	t.Helper()
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatalf("marshal push: %v", err)
	}
	req, _ := http.NewRequest(http.MethodPost, baseURL+"/api/v1/sync/push", bytes.NewReader(raw))
	req.Header.Set("Authorization", "Bearer "+testToken)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("push http error: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("push status=%d", resp.StatusCode)
	}
	var out model.PushResponse
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatalf("decode push resp: %v", err)
	}
	return out
}

func doPull(t *testing.T, baseURL string, since int64, limit int) model.PullResponse {
	t.Helper()
	url := baseURL + "/api/v1/sync/changes?since=" + jsonNumber(since) + "&limit=" + jsonNumber(int64(limit))
	req, _ := http.NewRequest(http.MethodGet, url, nil)
	req.Header.Set("Authorization", "Bearer "+testToken)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("pull http error: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("pull status=%d", resp.StatusCode)
	}
	var out model.PullResponse
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatalf("decode pull resp: %v", err)
	}
	return out
}

func jsonNumber(n int64) string {
	b, _ := json.Marshal(n)
	return string(b)
}
