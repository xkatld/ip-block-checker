package main

import (
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"net/netip"
	"os"
	"strings"
	"time"

	"go.yaml.in/yaml/v3"
)

type Config struct {
	Listen         string   `yaml:"listen"`
	APIKey         string   `yaml:"api_key"`
	TimeoutSeconds int      `yaml:"timeout_seconds"`
	AllowedTargets []string `yaml:"allowed_targets"`
}

type CheckRequest struct {
	IP   string `json:"ip"`
	Port uint16 `json:"port"`
	Mode string `json:"mode"`
}

func load_config() (Config, error) {
	var cfg Config
	file, err := os.Open("config.yaml")
	if err != nil {
		return cfg, err
	}
	defer file.Close()
	decoder := yaml.NewDecoder(file)
	decoder.KnownFields(true)
	if err := decoder.Decode(&cfg); err != nil {
		return cfg, errors.New("config.yaml 格式或字段有误")
	}
	if cfg.Listen == "" || cfg.TimeoutSeconds < 1 || cfg.TimeoutSeconds > 60 {
		return cfg, errors.New("请填写监听地址并将超时设为 1 至 60 秒")
	}
	if cfg.APIKey == "" || strings.ContainsAny(cfg.APIKey, " \t\r\n") {
		return cfg, errors.New("请设置不含空白字符的 api_key")
	}
	if len(cfg.AllowedTargets) == 0 {
		return cfg, errors.New("请在 allowed_targets 中登记目标 IP 和端口")
	}
	for _, value := range cfg.AllowedTargets {
		target, err := netip.ParseAddrPort(value)
		if err != nil || !valid_target(target) || target.String() != value {
			return cfg, errors.New("allowed_targets 每项应为公网 IPv4:端口")
		}
	}
	return cfg, nil
}

func valid_target(target netip.AddrPort) bool {
	ip := target.Addr()
	if !ip.Is4() || !ip.IsGlobalUnicast() || ip.IsPrivate() || target.Port() == 0 {
		return false
	}
	for _, block := range []string{"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4"} {
		if netip.MustParsePrefix(block).Contains(ip) {
			return false
		}
	}
	return true
}

func respond(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(body)
}

func check_handler(cfg Config) http.HandlerFunc {
	allowed := make(map[string]bool, len(cfg.AllowedTargets))
	for _, target := range cfg.AllowedTargets {
		allowed[target] = true
	}
	auth := []byte("Bearer " + cfg.APIKey)
	timeout := time.Duration(cfg.TimeoutSeconds) * time.Second
	return func(w http.ResponseWriter, r *http.Request) {
		if subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), auth) != 1 {
			w.Header().Set("WWW-Authenticate", "Bearer")
			respond(w, http.StatusUnauthorized, map[string]string{"error": "密钥无效"})
			return
		}
		var req CheckRequest
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096))
		decoder.DisallowUnknownFields()
		if decoder.Decode(&req) != nil || decoder.Decode(new(any)) != io.EOF {
			respond(w, http.StatusBadRequest, map[string]string{"error": "请求体应为单个 JSON 对象"})
			return
		}
		ip, err := netip.ParseAddr(req.IP)
		target := netip.AddrPortFrom(ip, req.Port)
		if err != nil || !valid_target(target) || !(req.Mode == "tcp" || req.Mode == "ssh" && req.Port == 22) {
			respond(w, http.StatusBadRequest, map[string]string{"error": "请检查公网 IPv4、端口和协议，SSH 仅支持 22 端口"})
			return
		}
		if !allowed[target.String()] {
			respond(w, http.StatusForbidden, map[string]string{"error": "目标未登记"})
			return
		}
		result, err := probe(r.Context(), target, req.Mode, timeout)
		if err != nil {
			respond(w, http.StatusServiceUnavailable, map[string]string{"error": "探针异常"})
			return
		}
		respond(w, http.StatusOK, result)
	}
}

func main() {
	cfg, err := load_config()
	if err != nil {
		log.Fatal(err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /check", check_handler(cfg))
	server := http.Server{
		Addr:         cfg.Listen,
		Handler:      mux,
		ReadTimeout:  5 * time.Second,
		WriteTimeout: time.Duration(cfg.TimeoutSeconds+6) * time.Second,
		IdleTimeout:  30 * time.Second,
	}
	log.Fatal(server.ListenAndServe())
}
