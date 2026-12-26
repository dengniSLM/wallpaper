package api

import (
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"aurawall-server/internal/config"
	"aurawall-server/internal/model"
	"aurawall-server/internal/repo"
)

const maxRequestBodyBytes = 16 * 1024 * 1024 // 16 MB

// Server 封装 AuraWall 自部署元数据中心的 HTTP 路由与鉴权控制器。
type Server struct {
	cfg  config.Config
	repo repo.Repository
	mux  *http.ServeMux
}

// NewServer 构造并初始化服务端 HTTP 路由器。
func NewServer(cfg config.Config, repository repo.Repository) *Server {
	s := &Server{
		cfg:  cfg,
		repo: repository,
		mux:  http.NewServeMux(),
	}
	s.registerRoutes()
	return s
}

// Handler 返回供 http.Server 挂载的顶层 Handler。
func (s *Server) Handler() http.Handler {
	return s.mux
}

func (s *Server) registerRoutes() {
	s.mux.HandleFunc("GET /healthz", s.handleHealthz)
	s.mux.HandleFunc("GET /api/v1/status", s.requireToken(s.handleStatus))
	s.mux.HandleFunc("POST /api/v1/sync/push", s.requireToken(s.handlePush))
	s.mux.HandleFunc("GET /api/v1/sync/changes", s.requireToken(s.handlePullChanges))
}

func (s *Server) requireToken(next http.HandlerFunc) http.HandlerFunc {
	expected := []byte(s.cfg.APIToken)
	return func(w http.ResponseWriter, r *http.Request) {
		token := extractBearerToken(r)
		if len(token) == 0 || subtle.ConstantTimeCompare([]byte(token), expected) != 1 {
			writeError(w, http.StatusUnauthorized, model.ErrCodeUnauthorized, "API Token 无效或未提供")
			return
		}
		next(w, r)
	}
}

func extractBearerToken(r *http.Request) string {
	auth := strings.TrimSpace(r.Header.Get("Authorization"))
	if len(auth) > 7 && strings.EqualFold(auth[:7], "Bearer ") {
		return strings.TrimSpace(auth[7:])
	}
	if custom := strings.TrimSpace(r.Header.Get("X-AuraWall-Token")); custom != "" {
		return custom
	}
	return ""
}

func (s *Server) handleHealthz(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{
		"status":  "ok",
		"service": "aurawall-metadata-center",
	})
}

func (s *Server) handleStatus(w http.ResponseWriter, r *http.Request) {
	total, highSeq, err := s.repo.Stats(r.Context())
	if err != nil {
		writeError(w, http.StatusInternalServerError, model.ErrCodeInternal, "查询元数据统计失败")
		return
	}
	writeJSON(w, http.StatusOK, model.StatusResponse{
		Status:       "ok",
		Service:      "aurawall-metadata-center",
		Version:      model.ServerVersion,
		TotalRecords: total,
		HighSeq:      highSeq,
		ServerTimeMs: time.Now().UnixMilli(),
	})
}

func (s *Server) handlePush(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxRequestBodyBytes)
	defer func() { _ = r.Body.Close() }()

	var req model.PushRequest
	dec := json.NewDecoder(r.Body)
	if err := dec.Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, model.ErrCodeBadRequest, "请求 JSON 格式无效: "+err.Error())
		return
	}

	if len(req.Items) > s.cfg.MaxPushBatch {
		writeError(w, http.StatusBadRequest, model.ErrCodeBadRequest,
			fmt.Sprintf("单批推送条数 (%d) 超过上限 (%d)", len(req.Items), s.cfg.MaxPushBatch))
		return
	}

	validated := make([]model.WallpaperMetadataRecord, 0, len(req.Items))
	for i := range req.Items {
		rec := req.Items[i]
		if !rec.NormalizeAndValidate() {
			writeError(w, http.StatusBadRequest, model.ErrCodeBadRequest,
				fmt.Sprintf("第 %d 条记录的 contentHash 非法（需为十六进制内容哈希）", i))
			return
		}
		validated = append(validated, rec)
	}

	res, err := s.repo.PushBatch(r.Context(), strings.TrimSpace(req.DeviceID), validated)
	if err != nil {
		writeError(w, http.StatusInternalServerError, model.ErrCodeInternal, "写入数据库失败")
		return
	}

	writeJSON(w, http.StatusOK, model.PushResponse{
		Accepted:     res.Accepted,
		MaxSeq:       res.MaxSeq,
		TotalRecords: res.TotalRecords,
		Conflicts:    res.Conflicts,
	})
}

func (s *Server) handlePullChanges(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	var sinceSeq int64
	if rawSince := strings.TrimSpace(q.Get("since")); rawSince != "" {
		parsed, err := strconv.ParseInt(rawSince, 10, 64)
		if err != nil || parsed < 0 {
			writeError(w, http.StatusBadRequest, model.ErrCodeBadRequest, "since 参数必须为非负整数")
			return
		}
		sinceSeq = parsed
	}

	limit := 200
	if rawLimit := strings.TrimSpace(q.Get("limit")); rawLimit != "" {
		parsed, err := strconv.Atoi(rawLimit)
		if err != nil || parsed < 1 || parsed > 500 {
			writeError(w, http.StatusBadRequest, model.ErrCodeBadRequest, "limit 参数必须在 1..500 之间")
			return
		}
		limit = parsed
	}

	res, err := s.repo.PullChanges(r.Context(), sinceSeq, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, model.ErrCodeInternal, "拉取增量变更失败")
		return
	}

	writeJSON(w, http.StatusOK, model.PullResponse{
		Items:        res.Items,
		NextSeq:      res.NextSeq,
		HasMore:      res.HasMore,
		HighSeq:      res.HighSeq,
		TotalRecords: res.TotalRecords,
	})
}

func writeJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(payload)
}

func writeError(w http.ResponseWriter, status int, code, msg string) {
	writeJSON(w, status, model.ErrorResponse{
		Code:    code,
		Message: msg,
	})
}
