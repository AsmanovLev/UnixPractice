// worker — исполнитель задач: тянет задачи из брокера (pull-модель,
// она же распределяет нагрузку по всем запущенным репликам) и дополнительно
// отдаёт синхронный эндпоинт /compute, чтобы балансировщик мог проверить,
// что запросы действительно расходятся по репликам.
package main

import (
	"bytes"
	"encoding/json"
	"flag"
	"log"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync/atomic"
	"time"

	"lab4/internal/wire"
	"lab4/internal/work"
)

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func main() {
	brokerURL := flag.String("broker", env("BROKER_URL", "http://broker:9000"), "адрес брокера")
	listen := flag.String("listen", env("WORKER_ADDR", ":8080"), "адрес прослушивания")
	id := flag.String("id", env("WORKER_ID", ""), "идентификатор реплики")
	flag.Parse()

	host, _ := os.Hostname()
	if *id == "" {
		*id = host
	}

	var done, failed atomic.Int64
	client := &http.Client{Timeout: 30 * time.Second}

	// цикл выборки задач: пока брокер отвечает, воркер не простаивает
	go func() {
		for {
			req, err := http.NewRequest(http.MethodGet, *brokerURL+"/task?timeout=5&worker="+url.QueryEscape(*id), nil)
			if err != nil {
				time.Sleep(500 * time.Millisecond)
				continue
			}
			resp, err := client.Do(req)
			if err != nil {
				log.Printf("worker %s: брокер недоступен: %v", *id, err)
				time.Sleep(500 * time.Millisecond)
				continue
			}
			if resp.StatusCode == http.StatusNoContent {
				resp.Body.Close()
				continue
			}
			if resp.StatusCode != http.StatusOK {
				resp.Body.Close()
				time.Sleep(200 * time.Millisecond)
				continue
			}
			var t wire.Task
			err = json.NewDecoder(resp.Body).Decode(&t)
			resp.Body.Close()
			if err != nil || t.ID == "" {
				time.Sleep(200 * time.Millisecond)
				continue
			}

			var res string
			// тестовый хук: «slow:<payload>» — длинная задача, нужна, чтобы
			// убить воркер именно в момент выполнения и проверить возврат
			// задачи в очередь по истечении аренды
			if strings.HasPrefix(t.Payload, "slow:") {
				time.Sleep(10 * time.Second)
			}
			res = work.Compute(t.Payload)
			body, _ := json.Marshal(map[string]string{
				"id": t.ID, "worker": *id, "result": res,
			})
			rresp, err := client.Post(*brokerURL+"/result", "application/json", bytes.NewReader(body))
			if err != nil || rresp.StatusCode != http.StatusOK {
				failed.Add(1)
				if rresp != nil {
					rresp.Body.Close()
				}
				log.Printf("worker %s: не удалось отдать результат задачи %s: %v", *id, t.ID, err)
				continue
			}
			rresp.Body.Close()
			done.Add(1)
		}
	}()

	mux := http.NewServeMux()

	// синхронная работа: используется балансировщиком lb для проверки
	// распределения запросов по репликам
	mux.HandleFunc("/compute", func(w http.ResponseWriter, r *http.Request) {
		payload := r.URL.Query().Get("payload")
		if payload == "" {
			var in struct {
				Payload string `json:"payload"`
			}
			_ = json.NewDecoder(r.Body).Decode(&in)
			payload = in.Payload
		}
		if payload == "" {
			payload = "default"
		}
		t0 := time.Now()
		res := work.Compute(payload)
		out := wire.ComputeReply{Worker: *id, Result: res, MS: time.Since(t0).Milliseconds()}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(out)
	})

	mux.HandleFunc("/stats", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"worker": *id, "done": done.Load(), "failed": failed.Load(),
		})
	})

	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]string{"status": "ok", "worker": *id})
	})

	srv := &http.Server{Addr: *listen, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	log.Printf("worker %s: слушаю %s, брокер %s", *id, *listen, *brokerURL)
	log.Fatal(srv.ListenAndServe())
}
