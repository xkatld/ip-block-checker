package main

import (
	"bufio"
	"context"
	"errors"
	"io"
	"net"
	"net/netip"
	"strings"
	"syscall"
	"time"
)

type CheckResult struct {
	OK        bool   `json:"ok"`
	LatencyMS int64  `json:"latency_ms"`
	Detail    string `json:"detail"`
}

func probe(parent context.Context, target netip.AddrPort, mode string, timeout time.Duration) (CheckResult, error) {
	start := time.Now()
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	result := func(ok bool, detail string) CheckResult {
		return CheckResult{OK: ok, LatencyMS: time.Since(start).Milliseconds(), Detail: detail}
	}
	var dialer net.Dialer
	conn, err := dialer.DialContext(ctx, "tcp4", target.String())
	if err != nil {
		var net_err net.Error
		switch {
		case errors.As(err, &net_err) && net_err.Timeout():
			return result(false, "TCP 连接超时"), nil
		case errors.Is(err, syscall.ECONNREFUSED):
			return result(false, "目标端口未接受连接"), nil
		case errors.Is(err, syscall.ECONNRESET):
			return result(false, "TCP 连接重置"), nil
		default:
			return CheckResult{}, err
		}
	}
	defer conn.Close()
	if mode == "tcp" {
		return result(true, "TCP可达"), nil
	}
	deadline, _ := ctx.Deadline()
	if err := conn.SetReadDeadline(deadline); err != nil {
		return CheckResult{}, err
	}
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	if read_ssh_id(conn) {
		return result(true, "SSH可达"), nil
	}
	return result(false, "TCP 已连通，未读到有效 SSH 标识"), nil
}

func read_ssh_id(conn io.Reader) bool {
	reader := bufio.NewReader(io.LimitReader(conn, 4096))
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			return false
		}
		if !strings.HasPrefix(line, "SSH-") {
			continue
		}
		parts := strings.SplitN(strings.TrimRight(line, "\r\n"), "-", 3)
		return len(line) <= 255 && len(parts) == 3 && (parts[1] == "2.0" || parts[1] == "1.99") && parts[2] != "" && parts[2][0] != ' '
	}
}
