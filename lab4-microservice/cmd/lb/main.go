// lb — балансировщик нагрузки на реплики воркеров.
//
// Реплики находятся через DNS: имя сервиса (по умолчанию "worker") резолвится
// в набор IP-адресов всех запущенных экземпляров. Балансировка — round-robin
// с повтором на следующей реплике при ошибке.
package main

import (
	"encoding/json"
	"flag"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"sync"
	"sync/atomic"
	"time"
)

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

type targets struct {
	mu  sync.RWMutex
	ips []string
}

func (t *targets) snapshot() []string {
	t.mu.RLock()
	defer t.mu.RUnlock()
	out := make([]string, len(t.ips))
	copy(out, t.ips)
	return out
}

func (t *targets) set(ips []string) {
	t.mu.Lock()
	t.ips = ips
	t.mu.Unlock()
}

func resolve(host string, port string, t *targets, every time.Duration) {
	for {
		var ips []string
		addrs, err := net.LookupHost(host)
		if err != nil {
			log.Printf("lb: DNS %s: %v", host, err)
		}
		for _, a := range addrs {
			ips = append(ips, net.JoinHostPort(a, port))
		}
		if len(ips) > 0 {
			t.set(ips)
		}
		time.Sleep(every)
	}
}

func main() {
	workerHost := flag.String("host", env("WORKER_HOST", "worker"), "DNS-имя реплик")
	workerPort := flag.String("port", env("WORKER_PORT", "8080"), "порт реплик")
	listen := flag.String("listen", env("LB_ADDR", ":8080"), "адрес прослушивания")
	resolveEvery := flag.Duration("resolve", 2*time.Second, "период обновления DNS")
	flag.Parse()

	tg := &targets{}
	go resolve(*workerHost, *workerPort, tg, *resolveEvery)

	var rr atomic.Uint64
	client := &http.Client{Timeout: 30 * time.Second}

	http.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"status": "ok", "targets": tg.snapshot()})
	})

	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		ips := tg.snapshot()
		if len(ips) == 0 {
			http.Error(w, "нет доступных реплик", http.StatusServiceUnavailable)
			return
		}
		start := int(rr.Add(1)-1) % len(ips)
		var lastErr error
		for i := 0; i < len(ips); i++ {
			target := ips[(start+i)%len(ips)]
			url := "http://" + target + r.URL.RequestURI()
			req, err := http.NewRequestWithContext(r.Context(), r.Method, url, r.Body)
			if err != nil {
				lastErr = err
				continue
			}
			req.Header = r.Header.Clone()
			resp, err := client.Do(req)
			if err != nil {
				lastErr = err
				continue
			}
			defer resp.Body.Close()
			for k, vs := range resp.Header {
				for _, v := range vs {
					w.Header().Add(k, v)
				}
			}
			w.WriteHeader(resp.StatusCode)
			_, _ = io.Copy(w, resp.Body)
			return
		}
		http.Error(w, "все реплики недоступны: "+lastErr.Error(), http.StatusBadGateway)
	})

	srv := &http.Server{
		Addr:              *listen,
		ReadHeaderTimeout: 5 * time.Second,
	}
	log.Printf("lb: слушаю %s, реплики %s:%s", *listen, *workerHost, *workerPort)
	log.Fatal(srv.ListenAndServe())
}
